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
# Deploy and remove the PanFS Tenant Operator and its two resource definitions in the namespace csi-panfs.
#
# Usage:
#   tenant-operator.sh info        print the settings and check them
#   tenant-operator.sh check       check the settings only
#   tenant-operator.sh deploy      deploy with Helm (USE_HELM=true) or the manifest, and wait for the rollout
#   tenant-operator.sh uninstall   delete every PanfsStorageClass and PanfsNetwork that is left, while the operator
#                                  runs, then the operator (with Helm when it has a Helm release) and the CRDs
#
# Settings: USE_HELM, TENANT_OPERATOR_IMAGE, IMAGE_PULL_SECRET_NAME.

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly RELEASE="panfs-tenant-operator"
readonly CHART="charts/panfs-tenant-operator"
readonly MANIFEST="deploy/k8s/tenant-operator/panfs-tenant-operator.yaml"
# The order matters: a PanfsStorageClass uses the PanfsNetwork of its namespace, so it goes first.
readonly CRDS=(panfsstorageclasses.panfs.vdura.com panfsnetworks.panfs.vdura.com)

cmd_check() {
    require TENANT_OPERATOR_IMAGE
}

cmd_info() {
    heading "PanFS Tenant Operator settings:"
    setting "USE_HELM" "${USE_HELM:-false}"
    show_variable TENANT_OPERATOR_IMAGE
    printf '\n'
    cmd_check
}

cmd_deploy() {
    local args
    cmd_info
    heading "Deploying PanFS Tenant Operator..."
    if use_helm; then
        args=(--namespace "${DRIVER_NAMESPACE}" --set image="${TENANT_OPERATOR_IMAGE}" --wait)
        if [[ -n "${IMAGE_PULL_SECRET_NAME:-}" ]]; then
            args+=(--set "imagePullSecrets[0]=${IMAGE_PULL_SECRET_NAME}")
        fi
        helm upgrade --install "${RELEASE}" "${CHART}" "${args[@]}" || exit 1
    else
        sed "s@[^ ]*panfs-tenant-operator:.*@${TENANT_OPERATOR_IMAGE}@g" "${MANIFEST}" |
            kubectl apply --server-side -f - || exit 1
    fi
    kubectl -n "${DRIVER_NAMESPACE}" rollout status deployment/panfs-tenant-operator --timeout=5m || exit 1
    success "PanFS Tenant Operator is deployed"
}

# delete_resources_left CRD - delete every resource of the CRD while the operator runs, which removes the finalizers.
# Without the operator nobody removes them, and deleting the CRD would hang.
delete_resources_left() {
    local crd="$1" kind="${1%%.*}" left
    crd_exists "${crd}" || return 0
    left=$(kubectl get "${kind}" --all-namespaces --no-headers 2>/dev/null) || die "cannot list the ${kind}"
    [[ -n "${left}" ]] || return 0
    if ! kubectl -n "${DRIVER_NAMESPACE}" get deployment panfs-tenant-operator >/dev/null 2>&1; then
        printf '%s\n' "${left}" >&2
        die "these ${kind} are left, and the PanFS Tenant Operator that removes their finalizers does not run." \
            "Deploy it again (make deploy-tenant-operator), then uninstall again."
    fi
    heading "Deleting every ${kind} that is left:"
    kubectl delete "${kind}" --all --all-namespaces --timeout="${UNINSTALL_TIMEOUT}" || exit 1
}

cmd_uninstall() {
    local crd
    heading "Uninstalling PanFS Tenant Operator..."
    for crd in "${CRDS[@]}"; do
        delete_resources_left "${crd}"
    done
    if helm_release_exists "${RELEASE}" "${DRIVER_NAMESPACE}"; then
        helm uninstall "${RELEASE}" --namespace "${DRIVER_NAMESPACE}" --wait --timeout "${UNINSTALL_TIMEOUT}" || exit 1
    else
        kubectl delete -f "${MANIFEST}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    fi
    # Helm keeps the CRDs of a chart; the manifest has deleted them already.
    kubectl delete crd "${CRDS[@]}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    success "PanFS Tenant Operator is uninstalled"
}

run_command "$@"
