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
# Deploy and remove a PanfsStorageClass; the PanFS Tenant Operator creates the StorageClass from it.
# With TENANT_NAMESPACE, it goes into the namespace of that tenant and uses the Secret of its PanfsNetwork.
# Without it, for a realm that needs no tenant network, it gets a namespace and a realm Secret of its own,
# both named STORAGE_CLASS_NAME.
#
# Usage:
#   storageclass.sh info        print the settings and check them
#   storageclass.sh check       check the settings only
#   storageclass.sh deploy      deploy with Helm (USE_HELM=true) or the template, and wait until it is Ready
#   storageclass.sh uninstall   delete it (with Helm when it has a Helm release), and its own namespace
#
# Settings: USE_HELM, STORAGE_CLASS_NAME, SET_STORAGECLASS_DEFAULT, STORAGESET, TENANT_NAMESPACE, and without a
# tenant REALM_API, REALM_TOKEN, REALM_CA_CERT, REALM_INSECURE_SKIP_TLS_VERIFY.

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly CHART="charts/panfs-storageclass"
readonly TEMPLATE="deploy/k8s/storage-class/template-panfsstorageclass.yaml"
readonly NAME="${STORAGE_CLASS_NAME:-}"
readonly TENANT="${TENANT_NAMESPACE:-}"
readonly NAMESPACE="${TENANT:-${NAME}}"
readonly DEFAULT="${SET_STORAGECLASS_DEFAULT:-false}"

cmd_check() {
    require STORAGE_CLASS_NAME
    if [[ -z "${TENANT}" ]]; then
        require REALM_API REALM_TOKEN
    fi
}

cmd_info() {
    heading "Storage Class settings:"
    setting "USE_HELM" "${USE_HELM:-false}"
    show_variable STORAGE_CLASS_NAME
    setting "SET_STORAGECLASS_DEFAULT" "${DEFAULT}"
    setting "Namespace" "${NAMESPACE}"
    setting "STORAGESET" "${STORAGESET:-(the first storageset of the tenant)}"
    if [[ -n "${TENANT}" ]]; then
        setting "Realm Secret" "the Secret of the PanfsNetwork in '${TENANT}'"
    else
        show_variable REALM_API
        show_secret REALM_TOKEN
    fi
    printf '\n'
    cmd_check
}

deploy_with_helm() {
    local args=(--namespace "${NAMESPACE}" --set default="${DEFAULT}" --wait)
    heading "Deploying PanfsStorageClass '${NAME}' with Helm..."
    if [[ -z "${TENANT}" ]]; then
        args+=(--set realmSecretName="${NAME}")
    fi
    if [[ -n "${STORAGESET:-}" ]]; then
        args+=(--set-string "parameters.panfs\.csi\.vdura\.com/storageset=${STORAGESET}")
    fi
    helm upgrade --install "${NAME}" "${CHART}" "${args[@]}" || exit 1
}

deploy_with_template() {
    local edits=(
        -e "s|<STORAGE_CLASS_NAME>|${NAME}|g"
        -e "s|<NAMESPACE>|${NAMESPACE}|g"
        -e "s|default: false|default: ${DEFAULT}|"
    )
    heading "Deploying PanfsStorageClass '${NAME}' with the template ${TEMPLATE}..."
    if [[ -z "${TENANT}" ]]; then
        edits+=(-e "s|# realmSecretName: <SECRET_NAME>|realmSecretName: ${NAME}|")
    fi
    if [[ -n "${STORAGESET:-}" ]]; then
        edits+=(-e "s|# \(panfs.csi.vdura.com/storageset: \)\"<STORAGESET>\"|\1\"${STORAGESET}\"|")
    fi
    sed "${edits[@]}" "${TEMPLATE}" | kubectl apply -f - || exit 1
}

cmd_deploy() {
    cmd_info
    if [[ -z "${TENANT}" ]]; then
        realm_secret "${NAME}" "${NAME}"
    fi
    if use_helm; then
        deploy_with_helm
    else
        deploy_with_template
    fi
    wait_ready PanfsStorageClass "${NAME}" "${NAMESPACE}" 2m
    kubectl get storageclass "${NAME}"
    success "PanFS CSI Storage Class '${NAME}' is deployed"
}

cmd_uninstall() {
    require STORAGE_CLASS_NAME
    heading "Uninstalling PanfsStorageClass '${NAME}' from namespace '${NAMESPACE}'..."
    if helm_release_exists "${NAME}" "${NAMESPACE}"; then
        helm uninstall "${NAME}" --namespace "${NAMESPACE}" --wait --cascade foreground --timeout "${UNINSTALL_TIMEOUT}" || exit 1
    elif crd_exists panfsstorageclasses.panfs.vdura.com; then
        kubectl -n "${NAMESPACE}" delete panfsstorageclass "${NAME}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    fi
    # Without a tenant, the namespace and its realm Secret belong to this StorageClass alone.
    if [[ -z "${TENANT}" ]]; then
        kubectl delete namespace "${NAME}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    fi
    success "PanFS CSI Storage Class '${NAME}' is uninstalled"
}

run_command "$@"
