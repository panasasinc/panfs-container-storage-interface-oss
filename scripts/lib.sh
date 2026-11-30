# shellcheck shell=bash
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
# Functions that the deploy and uninstall scripts in this directory share. Source it; do not run it.
#
# Every script takes its settings from environment variables; the Makefile exports them. `make help` lists them.

set -o pipefail

# Run every script from the repository root, so that the chart and manifest paths work from anywhere.
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

readonly GREEN="\033[32m"
readonly YELLOW="\033[33m"
readonly RED="\033[31m"
readonly BOLD="\033[1m"
readonly RESET="\033[0m"

# The namespace of the driver and of the PanFS Tenant Operator. The scripts that source this file use it.
# shellcheck disable=SC2034
readonly DRIVER_NAMESPACE="csi-panfs"
# How long an uninstall step waits for a resource, for example until the operator has released a finalizer
readonly UNINSTALL_TIMEOUT="${UNINSTALL_TIMEOUT:-10m}"

heading() {
    printf '%b%s%b\n' "${BOLD}" "$*" "${RESET}"
}

success() {
    printf '%b%s%b\n\n' "${GREEN}" "$*" "${RESET}"
}

notice() {
    printf '%b%s%b\n' "${YELLOW}" "$*" "${RESET}"
}

die() {
    printf '%bError: %s%b\n' "${RED}" "$*" "${RESET}" >&2
    exit 1
}

# setting NAME VALUE - print one line of the settings of a part
setting() {
    printf '  %-25s %s\n' "$1:" "$2"
}

# show_variable NAME - print a variable, or "unknown" when it is empty
show_variable() {
    local value="${!1:-}"
    if [[ -z "${value}" ]]; then
        value="$(printf '%bunknown%b' "${RED}" "${RESET}")"
    fi
    setting "$1" "${value}"
}

# show_secret NAME - like show_variable, but never print the value
show_secret() {
    if [[ -n "${!1:-}" ]]; then
        setting "$1" "*****"
    else
        show_variable "$1"
    fi
}

# require NAME... - stop with a message when one of the variables is empty
require() {
    local name missing=()
    for name in "$@"; do
        [[ -n "${!name:-}" ]] || missing+=("${name}")
    done
    if ((${#missing[@]} > 0)); then
        die "please set ${missing[*]}"
    fi
}

use_helm() {
    [[ "${USE_HELM:-false}" == "true" ]]
}

# helm_release_exists RELEASE NAMESPACE - the uninstall steps use Helm exactly when this is true
helm_release_exists() {
    command -v helm >/dev/null 2>&1 && helm status "$1" --namespace "$2" >/dev/null 2>&1
}

crd_exists() {
    kubectl get crd "$1" >/dev/null 2>&1
}

# create_namespace NAMESPACE - create the namespace unless it exists
create_namespace() {
    kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - || exit 1
}

# realm_secret NAMESPACE NAME - create or update a realm Secret from REALM_API, REALM_TOKEN, REALM_CA_CERT and
# REALM_INSECURE_SKIP_TLS_VERIFY. The token is never printed.
realm_secret() {
    local namespace="$1" name="$2" args
    require REALM_API REALM_TOKEN
    heading "Creating namespace '${namespace}' and the realm Secret '${name}'..."
    create_namespace "${namespace}"
    args=(--from-literal=api="${REALM_API}" --from-literal=token="${REALM_TOKEN}")
    if [[ -n "${REALM_CA_CERT:-}" ]]; then
        args+=(--from-literal=ca_cert="${REALM_CA_CERT}")
    fi
    if [[ "${REALM_INSECURE_SKIP_TLS_VERIFY:-}" == "true" ]]; then
        args+=(--from-literal=insecure_skip_tls_verify=true)
    fi
    kubectl -n "${namespace}" create secret generic "${name}" "${args[@]}" --dry-run=client -o yaml |
        kubectl apply -f - || exit 1
}

# wait_ready KIND NAME NAMESPACE TIMEOUT - wait until a PanfsNetwork or a PanfsStorageClass has the phase Ready
wait_ready() {
    local kind="$1" name="$2" namespace="$3" timeout="$4"
    heading "Waiting for ${kind} '${name}' to be Ready..."
    if ! kubectl -n "${namespace}" wait "${kind}/${name}" --for=jsonpath='{.status.phase}'=Ready --timeout="${timeout}"; then
        kubectl -n "${namespace}" describe "${kind}/${name}"
        die "${kind} '${name}' in namespace '${namespace}' is not Ready"
    fi
}

# run_command NAME - run the function cmd_NAME of the calling script, or print its usage
run_command() {
    local command="${1:-}"
    if [[ -z "${command}" ]] || ! declare -F "cmd_${command//-/_}" >/dev/null; then
        printf 'Usage: %s {%s}\n' "$(basename "$0")" "$(declare -F | sed -n 's/^declare -f cmd_//p' | tr '_' '-' | paste -sd '|' -)" >&2
        exit 2
    fi
    shift
    "cmd_${command//-/_}" "$@"
}
