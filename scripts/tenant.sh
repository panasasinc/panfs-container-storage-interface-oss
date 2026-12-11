#!/bin/bash
# Copyright 2025 VDURA Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Purpose:
# Deploy and remove one tenant: a namespace, a realm Secret and a PanfsNetwork. The namespace, the PanfsNetwork and
# the Helm release all have the name TENANT_NAMESPACE; the Secret is named TENANT_NAMESPACE-realm. Without
# TENANT_NAMESPACE every command does nothing: the realm is reachable without a tenant network.
#
# Usage:
#   tenant.sh info        print the settings and check them
#   tenant.sh check       check the settings only
#   tenant.sh deploy      deploy with Helm (USE_HELM=true) or the template, and wait until the network is Ready
#   tenant.sh uninstall   delete the PanfsNetwork (with Helm when it has a Helm release), wait, then the namespace
#
# Settings: USE_HELM, TENANT_NAMESPACE, TENANT_NODE_SELECTOR (one label key=value), REALM_API, REALM_TOKEN,
# REALM_CA_CERT, REALM_INSECURE_SKIP_TLS_VERIFY.

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly CHART="charts/panfs-tenant"
readonly TEMPLATE="deploy/k8s/tenant/template-panfsnetwork.yaml"
readonly NAME="${TENANT_NAMESPACE:-}"
# The Secret does not take the release name, so that it never collides with a Secret of an earlier chart release.
readonly SECRET_NAME="${NAME}-realm"
readonly NODE_SELECTOR="${TENANT_NODE_SELECTOR:-}"
readonly LABEL_KEY="${NODE_SELECTOR%%=*}"
readonly LABEL_VALUE="${NODE_SELECTOR#*=}"

cmd_check() {
    [[ -n "${NAME}" ]] || return 0
    require REALM_API REALM_TOKEN
    if [[ -n "${NODE_SELECTOR}" && ! "${NODE_SELECTOR}" =~ ^[^=]+=[^=]*$ ]]; then
        die "TENANT_NODE_SELECTOR must have the form key=value"
    fi
}

cmd_info() {
    heading "Tenant settings:"
    if [[ -z "${NAME}" ]]; then
        setting "TENANT_NAMESPACE" "(not set: no tenant network)"
        printf '\n'
        return 0
    fi
    setting "USE_HELM" "${USE_HELM:-false}"
    setting "TENANT_NAMESPACE" "${NAME}"
    setting "TENANT_NODE_SELECTOR" "${NODE_SELECTOR:-(not set: all nodes)}"
    show_variable REALM_API
    show_secret REALM_TOKEN
    printf '\n'
    cmd_check
}

deploy_with_helm() {
    local args=(--namespace "${NAME}" --set existingSecret="${SECRET_NAME}" --set network.enabled=true --wait)
    heading "Deploying PanfsNetwork '${NAME}' with Helm..."
    if [[ -n "${NODE_SELECTOR}" ]]; then
        args+=(--set-string "nodeSelector.${LABEL_KEY//./\\.}=${LABEL_VALUE}")
    fi
    helm upgrade --install "${NAME}" "${CHART}" "${args[@]}" || exit 1
}

deploy_with_template() {
    local selector
    heading "Deploying PanfsNetwork '${NAME}' with the template ${TEMPLATE}..."
    if [[ -n "${NODE_SELECTOR}" ]]; then
        selector=(-e "s|<LABEL_KEY>: <LABEL_VALUE>|${LABEL_KEY}: \"${LABEL_VALUE}\"|")
    else
        selector=(-e '/^  nodeSelector:$/d' -e '/<LABEL_KEY>/d')
    fi
    sed -e "s|<NAME>|${NAME}|g" \
        -e "s|<TENANT_NAMESPACE>|${NAME}|g" \
        -e "s|<SECRET_NAME>|${SECRET_NAME}|g" \
        "${selector[@]}" \
        "${TEMPLATE}" |
        kubectl apply -f - || exit 1
}

cmd_deploy() {
    cmd_info
    if [[ -z "${NAME}" ]]; then
        notice "TENANT_NAMESPACE is not set: no tenant to deploy"
        return 0
    fi
    realm_secret "${NAME}" "${SECRET_NAME}"
    # The node pods use the host network and a hostPath volume.
    kubectl label namespace "${NAME}" pod-security.kubernetes.io/enforce=privileged --overwrite || exit 1
    if use_helm; then
        deploy_with_helm
    else
        deploy_with_template
    fi
    wait_ready PanfsNetwork "${NAME}" "${NAME}" 5m
    kubectl -n "${NAME}" get panfsnetwork "${NAME}"
    success "PanfsNetwork '${NAME}' is deployed"
}

cmd_uninstall() {
    if [[ -z "${NAME}" ]]; then
        notice "TENANT_NAMESPACE is not set: no tenant to uninstall"
        return 0
    fi
    heading "Uninstalling PanfsNetwork '${NAME}'..."
    # Delete the PanfsNetwork and wait before the namespace goes: in a namespace that is being deleted, the node pods
    # can lose their permissions before they have cleaned up their nodes.
    if helm_release_exists "${NAME}" "${NAME}"; then
        helm uninstall "${NAME}" --namespace "${NAME}" --wait --cascade foreground --timeout "${UNINSTALL_TIMEOUT}" || exit 1
    elif crd_exists panfsnetworks.panfs.vdura.com; then
        kubectl -n "${NAME}" delete panfsnetwork "${NAME}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    fi
    kubectl delete namespace "${NAME}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    success "PanfsNetwork '${NAME}' is uninstalled"
}

run_command "$@"
