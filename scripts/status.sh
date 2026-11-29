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
# Print a summary of what is deployed in the current cluster: the prerequisites, the driver, the DFC kernel module,
# the PanFS Tenant Operator, every PanfsNetwork and PanfsStorageClass, and the StorageClasses and volumes of the driver.
# It only reads the cluster; it changes nothing and does not need the settings of `make help`.
#
# Usage:
#   status.sh

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly DRIVER_NAME="com.vdura.csi.panfs"
readonly ROW_FORMAT="  %-18s %b %-34s %s\n"

k() {
    kubectl --request-timeout=20s "$@"
}

# row PART STATE DEPLOYED_WITH DETAILS - print one line of the table; STATE is ready, not-ready or absent
row() {
    local state
    # Pad the word before it is colored, so that the color codes do not count in the width of the column.
    case "$2" in
    ready) state="${GREEN}$(printf '%-10s' ready)${RESET}" ;;
    not-ready) state="${RED}$(printf '%-10s' 'not ready')${RESET}" ;;
    *) state="${YELLOW}$(printf '%-10s' absent)${RESET}" ;;
    esac
    # shellcheck disable=SC2059 # the format is a constant
    printf "${ROW_FORMAT}" "$1" "${state}" "$3" "$4"
}

# helm_chart RELEASE NAMESPACE - print the chart and version of a Helm release, or nothing when there is none
helm_chart() {
    command -v helm >/dev/null 2>&1 || return 0
    helm list --namespace "$2" --filter "^$1\$" --no-headers 2>/dev/null | awk -F '\t' '{ gsub(/ /, "", $6); print $6 }'
}

# deployed_with RELEASE NAMESPACE - "Helm <chart>" when the part has a Helm release, "manifest" otherwise
deployed_with() {
    local chart
    chart="$(helm_chart "$1" "$2")"
    if [[ -n "${chart}" ]]; then
        printf 'Helm %s' "${chart}"
    else
        printf 'manifest'
    fi
}

# deployments_row PART NAMESPACE DEPLOYED_WITH - one row for a part that is every Deployment of a namespace
deployments_row() {
    local counts total available
    counts="$(k -n "$2" get deployments -o jsonpath='{range .items[*]}{.status.availableReplicas}/{.spec.replicas}{"\n"}{end}' 2>/dev/null)"
    total="$(grep -c . <<<"${counts}")"
    if ((total == 0)); then
        row "$1" absent "-" "no Deployment in namespace $2"
        return
    fi
    available="$(awk -F / '$1 != "" && $1 == $2' <<<"${counts}" | grep -c .)"
    if ((available == total)); then
        row "$1" ready "$3" "${available}/${total} Deployments available in $2"
    else
        row "$1" not-ready "$3" "${available}/${total} Deployments available in $2"
    fi
}

# ready_count KIND NAME - print "ready/desired" for a Deployment or a DaemonSet in the driver namespace
ready_count() {
    if [[ "$1" == "deployment" ]]; then
        k -n "${DRIVER_NAMESPACE}" get deployment "$2" -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null
    else
        k -n "${DRIVER_NAMESPACE}" get daemonset "$2" -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}' 2>/dev/null
    fi
}

# all_ready COUNT... - true when every "ready/desired" count is complete and not 0/0
all_ready() {
    local count
    for count in "$@"; do
        [[ "${count}" =~ ^([0-9]+)/([0-9]+)$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "${BASH_REMATCH[2]}" != 0 ]] ||
            return 1
    done
}

driver_row() {
    local controller node image state
    if ! k -n "${DRIVER_NAMESPACE}" get deployment csi-panfs-controller >/dev/null 2>&1; then
        row "CSI Driver" absent "-" "no controller in namespace ${DRIVER_NAMESPACE}"
        return
    fi
    controller="$(ready_count deployment csi-panfs-controller)"
    node="$(ready_count daemonset csi-panfs-node)"
    image="$(k -n "${DRIVER_NAMESPACE}" get deployment csi-panfs-controller \
        -o jsonpath='{.spec.template.spec.containers[?(@.name=="csi-panfs-plugin")].image}' 2>/dev/null)"
    state=not-ready
    all_ready "${controller}" "${node}" && state=ready
    row "CSI Driver" "${state}" "$(deployed_with csi-panfs "${DRIVER_NAMESPACE}")" \
        "controller ${controller:-0/0}, node ${node:-0/0}, ${image}"
}

module_row() {
    local loaded state
    if ! k -n "${DRIVER_NAMESPACE}" get module panfs >/dev/null 2>&1; then
        row "DFC kernel module" absent "-" "no KMM Module (none, or the driver runs without KMM)"
        return
    fi
    loaded="$(k -n "${DRIVER_NAMESPACE}" get module panfs \
        -o jsonpath='{.status.moduleLoader.availableNumber}/{.status.moduleLoader.desiredNumber}' 2>/dev/null)"
    state=not-ready
    all_ready "${loaded}" && state=ready
    row "DFC kernel module" "${state}" "KMM Module panfs" "loaded on ${loaded:-0/0} nodes"
}

operator_row() {
    local count image state
    if ! k -n "${DRIVER_NAMESPACE}" get deployment panfs-tenant-operator >/dev/null 2>&1; then
        row "Tenant Operator" absent "-" "no operator in namespace ${DRIVER_NAMESPACE}"
        return
    fi
    count="$(ready_count deployment panfs-tenant-operator)"
    image="$(k -n "${DRIVER_NAMESPACE}" get deployment panfs-tenant-operator \
        -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)"
    state=not-ready
    all_ready "${count}" && state=ready
    row "Tenant Operator" "${state}" "$(deployed_with panfs-tenant-operator "${DRIVER_NAMESPACE}")" "${count}, ${image}"
}

# resources TITLE KIND CRD - list every resource of a custom kind, or say why there is none
resources() {
    local output
    heading "$1:"
    if ! crd_exists "$3"; then
        printf '  none: the resource definition %s is not installed\n\n' "$3"
        return
    fi
    output="$(k get "$2" --all-namespaces 2>&1)"
    if [[ -z "${output}" || "${output}" == "No resources found"* ]]; then
        printf '  none\n\n'
    else
        printf '%s\n' "${output}" | sed 's/^/  /'
        printf '\n'
    fi
}

storage_classes() {
    local output
    heading "StorageClasses of the driver:"
    # The header, and the lines whose PROVISIONER column is the driver
    output="$(k get storageclass 2>/dev/null | awk -v driver="${DRIVER_NAME}" 'NR == 1 || $0 ~ " " driver " "')"
    if [[ "$(grep -c . <<<"${output}")" -lt 2 ]]; then
        printf '  none\n\n'
    else
        printf '%s\n' "${output}" | sed 's/^/  /'
        printf '\n'
    fi
}

volumes() {
    local count
    count="$(k get persistentvolumes -o jsonpath='{range .items[*]}{.spec.csi.driver}{"\n"}{end}' 2>/dev/null |
        grep -c -x "${DRIVER_NAME}")"
    heading "PersistentVolumes of the driver:"
    printf '  %s\n\n' "${count}"
}

cmd_show() {
    local context
    context="$(kubectl config current-context 2>/dev/null)"
    # A real API call: without a kubeconfig, kubectl asks localhost, where another web server can answer /readyz.
    if ! k get namespace default >/dev/null 2>&1; then
        die "cannot reach the cluster of the context '${context:-none}'"
    fi
    heading "Status of the PanFS CSI stack in the context '${context}':"
    printf '\n'
    # shellcheck disable=SC2059 # the format is a constant
    printf "${ROW_FORMAT}" "Part" "$(printf '%-10s' State)" "Deployed with" "Details"
    deployments_row "cert-manager" cert-manager "$(deployed_with cert-manager cert-manager)"
    deployments_row "KMM engine" kmm-operator-system "manifest"
    driver_row
    module_row
    operator_row
    printf '\n'
    resources "PanfsNetworks (tenants)" panfsnetworks panfsnetworks.panfs.vdura.com
    resources "PanfsStorageClasses" panfsstorageclasses panfsstorageclasses.panfs.vdura.com
    storage_classes
    volumes
}

run_command "${1:-show}"
