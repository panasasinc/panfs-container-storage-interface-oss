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
# Deploy and remove the PanFS CSI driver (with the DFC kernel module) in the namespace csi-panfs.
#
# Usage:
#   driver.sh info            print the settings and check them
#   driver.sh check           check the settings only
#   driver.sh deploy          deploy with Helm (USE_HELM=true or DFC_VERSION=stub) or the manifest, and wait
#   driver.sh uninstall       remove it with Helm when it has a Helm release, and with the manifest otherwise
#   driver.sh check-volumes   fail while PersistentVolumes of the driver exist
#
# Settings: USE_HELM, CSI_IMAGE, DFC_VERSION, DFC_REGISTRY, IMAGE_PULL_SECRET_NAME.

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly RELEASE="csi-panfs"
readonly CHART="charts/panfs-csi-driver"
readonly MANIFEST="deploy/k8s/csi-driver/template-csi-panfs.yaml"
readonly DRIVER_NAME="com.vdura.csi.panfs"

cmd_check() {
    require CSI_IMAGE DFC_VERSION DFC_REGISTRY
}

cmd_info() {
    heading "PanFS CSI Driver settings:"
    setting "USE_HELM" "${USE_HELM:-false}"
    show_variable IMAGE_PULL_SECRET_NAME
    show_variable CSI_IMAGE
    show_variable DFC_VERSION
    show_variable DFC_REGISTRY
    printf '\n'
    cmd_check
}

deploy_with_helm() {
    local args
    heading "Deploying PanFS CSI Driver with Helm..."
    args=(
        --namespace "${DRIVER_NAMESPACE}"
        --set csi.image="${CSI_IMAGE}"
        --set dfc.version="${DFC_VERSION}"
        --set dfc.privateRegistry="${DFC_REGISTRY}"
        --wait
    )
    if [[ "${DFC_VERSION}" == "stub" ]]; then
        # The stub module of the test clusters: no KMM and no SELinux, and local images
        args+=(
            --set csi.pullPolicy=IfNotPresent
            --set dfc.pullPolicy=IfNotPresent
            --set kmm.enabled=false
            --set seLinux=false
        )
    else
        args+=(--set "imagePullSecrets[0]=${IMAGE_PULL_SECRET_NAME:-}")
    fi
    helm upgrade --install "${RELEASE}" "${CHART}" "${args[@]}" || exit 1
    helm get values "${RELEASE}" --namespace "${DRIVER_NAMESPACE}"
}

deploy_with_manifest() {
    heading "Deploying PanFS CSI Driver with the manifest ${MANIFEST}..."
    sed -e "s@<IMAGE_PULL_SECRET_NAME>@${IMAGE_PULL_SECRET_NAME:-}@" \
        -e "s@<DFC_RELEASE_VERSION>@${DFC_VERSION}@g" \
        -e "s@<PANFS_DFC_KMM_PRIVATE_REGISTRY>@${DFC_REGISTRY}@g" \
        -e "s@[^ ]*panfs-csi-driver:.*@${CSI_IMAGE}@g" \
        "${MANIFEST}" |
        kubectl apply --server-side -f - || exit 1
}

cmd_deploy() {
    cmd_info
    heading "Creating namespace '${DRIVER_NAMESPACE}'..."
    create_namespace "${DRIVER_NAMESPACE}"
    kubectl label namespace "${DRIVER_NAMESPACE}" pod-security.kubernetes.io/enforce=privileged --overwrite || exit 1

    if use_helm || [[ "${DFC_VERSION}" == "stub" ]]; then
        deploy_with_helm
    else
        deploy_with_manifest
    fi

    heading "Waiting for PanFS CSI Driver to be enrolled..."
    timeout 15m bash tests/helper/lib/wait.sh || die "PanFS CSI Driver is not ready"
    success "PanFS CSI Driver is deployed"
}

cmd_uninstall() {
    heading "Uninstalling PanFS CSI Driver..."
    if helm_release_exists "${RELEASE}" "${DRIVER_NAMESPACE}"; then
        helm uninstall "${RELEASE}" --namespace "${DRIVER_NAMESPACE}" --wait --timeout "${UNINSTALL_TIMEOUT}" || exit 1
    else
        kubectl delete -f "${MANIFEST}" --ignore-not-found --timeout="${UNINSTALL_TIMEOUT}" || exit 1
    fi
    kubectl label node -l node-role.kubernetes.io/worker= node.kubernetes.io/csi-driver.panfs.ready- || exit 1
    success "PanFS CSI Driver is uninstalled"
}

cmd_check_volumes() {
    local volumes
    volumes=$(kubectl get pv -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.pv\.kubernetes\.io/provisioned-by}{"\t"}{.spec.storageClassName}{"\n"}{end}') ||
        die "cannot list the PersistentVolumes"
    volumes=$(awk -F '\t' -v driver="${DRIVER_NAME}" '$2 == driver' <<<"${volumes}")
    if [[ -n "${volumes}" ]]; then
        printf '%bError: There are PersistentVolumes provisioned with the %s CSI driver.%b\n' "${RED}" "${DRIVER_NAME}" "${RESET}" >&2
        printf '%b       Please delete them before uninstalling the storage class and driver.%b\n\n' "${RED}" "${RESET}" >&2
        printf 'The following PersistentVolumes are still present:\n%s\n' "${volumes}" >&2
        exit 1
    fi
}

run_command "$@"
