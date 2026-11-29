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
# This script validates the health and deployment status of the PanFS CSI Driver components
# (Controller, Node, Kernel Module, and the PanFS Tenant Operator) in a Kubernetes cluster. It checks for resource presence,
# readiness, image versions, and provides a summary of any detected issues.

# Create a safe temporary directory
TMPDIR=$(mktemp -d)
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

export GREEN="\033[32m"
export RESET="\033[0m"
export YELLOW="\033[33m"
export RED="\033[31m"
export CYAN="\033[36m"
export GRAY="\033[90m"
export BOLD="\033[1m"

# Output formatted message
print() {
    printf "%b\n" "$1"
}

# Function to print names and images in a formatted list
print_list() {
    if [ -z "${1}${2}" ]; then
        print "      No resources found in ${NS} namespace."
        return
    fi

    printf "%s\n" "$1" | tr ',' '\n' > "$TMPDIR/names"
    printf "%s\n" "$2" | tr ',' '\n' > "$TMPDIR/images"
    paste "$TMPDIR/names" "$TMPDIR/images" | awk '{ printf "      %-30s %s\n", $1":", $2 }'
    rm -f "$TMPDIR/names" "$TMPDIR/images"
}

errors=0
NS="csi-panfs"
CSI_DRIVER_NAME="com.vdura.csi.panfs"

print "${BOLD}\nCSI Driver Health Validation${RESET}\n"

## Controller
print "${BOLD}CSI/Controller health...${RESET}"
print "\n  Checks:\n"

if ! kubectl get deploy -n "${NS}" csi-panfs-controller >/dev/null 2>&1; then
    print "    ${YELLOW}⚠ Controller deployment not found. Skipping controller checks.${RESET}"
else
    csi_controller_deployed="true"
    controller_ready=$(kubectl get deploy -n "${NS}" csi-panfs-controller -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
    [ -z "$controller_ready" ] && controller_ready="0"

    controller_expected=$(kubectl get deploy -n "${NS}" csi-panfs-controller -o jsonpath='{.status.replicas}' 2>/dev/null)
    [ -z "$controller_expected" ] && controller_expected="0"

    if [ "$controller_ready" = "$controller_expected" ] && [ "$controller_ready" != "0" ]; then
        print "    ${GREEN}✔ Controller deployment is healthy ($controller_ready/$controller_expected Ready)${RESET}"
    else
        print "    ${RED}✘ Controller deployment is NOT healthy ($controller_ready/$controller_expected Ready)${RESET}"
        errors=$((errors+1))
    fi

    bad_controller_pods=$(kubectl get pods -n "${NS}" -l app=csi-panfs-controller --no-headers 2>/dev/null | awk '{split($2, a, "/");if (a[1] != a[2] || $3 != "Running")print}')
    if [ -z "$bad_controller_pods" ] && [ "$controller_ready" != "0" ]; then
        print "    ${GREEN}✔ All controller pods Running & Ready${RESET}"
    else
        if [ "$controller_ready" == "0" ]; then
            print "    ${RED}✘ No controller pods are running${RESET}"
        else
            print "    ${RED}✘ Some controller pods are not ready:${RESET}"
        fi
        errors=$((errors+1))
    fi

    if [ -n "${CSI_IMAGE}" ] && [ "$controller_ready" != "0" ] ; then
        csi_image=$(kubectl get deploy -n "${NS}" csi-panfs-controller -o jsonpath='{.spec.template.spec.containers[?(@.name=="csi-panfs-plugin")].image}' 2>/dev/null)
        if [ "${csi_image}" != "${CSI_IMAGE}" ]; then
            print "    ${RED}✘ CSI image mismatch. Expected: ${CSI_IMAGE}, Found: ${csi_image}${RESET}"
            errors=$((errors+1))
        else
            print "    ${GREEN}✔ CSI image matches expected: ${BOLD}${CSI_IMAGE}${RESET}"
        fi
    else 
        if [ "$controller_ready" != "0" ]; then
            print "    ${CYAN}⚠ Please set CSI_IMAGE environment variable to validate the CSI image.${RESET}"
        fi
    fi

    print "\n  Details:"
    print "\n    Deployment status:"
    kubectl get deploy -n "${NS}" 2>&1 | sed 's/^/      /'

    print "\n    Pods status:"
    kubectl get pods -n "${NS}" -l app=csi-panfs-controller 2>&1 | sed 's/^/      /'

    print "\n    Containers and Images:"
    names="$(kubectl get deploy -n "${NS}" -o wide --no-headers | awk '{print $6}')"
    images="$(kubectl get deploy -n "${NS}" -o wide --no-headers | awk '{print $7}')"
    print_list "$names" "$images"
fi


## Node
dfc_image=""
if [ -n "${DFC_REGISTRY}" ] && [ -n "${DFC_VERSION}" ]; then
    dfc_image="${DFC_REGISTRY}/panfs-dfc:${DFC_VERSION}"
fi

print "\n${BOLD}CSI/Node health...${RESET}"
print "\n  Checks:\n"
if ! kubectl get ds -n "${NS}" csi-panfs-node >/dev/null 2>&1; then
    print "    ${YELLOW}⚠ Node daemonset not found. Skipping node checks.${RESET}"
else
    csi_node_deployed="true"
    ds_ready=$(kubectl get ds -n "${NS}" csi-panfs-node -o jsonpath='{.status.numberReady}' 2>/dev/null || echo "0")
    [ -z "$ds_ready" ] && ds_ready="0"

    ds_expected=$(kubectl get ds -n "${NS}" csi-panfs-node -o jsonpath='{.status.desiredNumberScheduled}' 2>/dev/null || echo "0")
    [ -z "$ds_expected" ] && ds_expected="0"

    if [ "$ds_ready" = "$ds_expected" ] && [ "$ds_ready" != "0" ]; then
        print "    ${GREEN}✔ Node DaemonSet is healthy ($ds_ready/$ds_expected Ready)${RESET}"
    else
        print "    ${RED}✘ Node DaemonSet is NOT healthy ($ds_ready/$ds_expected Ready)${RESET}"
        errors=$((errors+1))
    fi

    bad_node_pods=$(kubectl get pods -n "${NS}" -l app=csi-panfs-node --no-headers 2>/dev/null | awk '{split($2, a, "/");if (a[1] != a[2] || $3 != "Running")print}')
    if [ -z "$bad_node_pods" ] && [ "$ds_ready" != "0" ]; then
        print "    ${GREEN}✔ All node pods Running & Ready${RESET}"
    else
        if [ "$ds_ready" = "0" ]; then
            print "    ${RED}✘ No node pods are running${RESET}"
        else
            print "    ${RED}✘ Some node pods are not ready:${RESET}"
        fi
        errors=$((errors+1))
    fi

    if [ -n "${dfc_image}" ] && [ "$ds_ready" != "0" ]; then
        node_image=$(kubectl get ds -n "${NS}" csi-panfs-node -o jsonpath='{.spec.template.spec.containers[?(@.name=="csi-panfs-plugin")].image}' 2>/dev/null || print "")
        if [ "${node_image}" != "${dfc_image}" ]; then
            print "    ${RED}✘ DFC image mismatch. Expected: ${dfc_image}, Found: ${node_image}${RESET}"
            errors=$((errors+1))
        else
            print "    ${GREEN}✔ DFC image matches expected: ${BOLD}${dfc_image}${RESET}"
        fi
    else
        if [ "$ds_ready" != "0" ]; then
            print "    ${CYAN}⚠ Please set DFC_REGISTRY and DFC_VERSION environment variables to validate the DFC image.${RESET}"
        fi
    fi

    print "\n  Details:"
    print "\n    DaemonSet status:"
    kubectl get ds -n "${NS}" 2>&1 | sed 's/^/      /'

    print "\n    Pods status:"
    kubectl get pods -n "${NS}" -l app=csi-panfs-node 2>&1 | sed 's/^/      /'

    print "\n    Containers and Images:"
    names=$(kubectl get ds -n "${NS}" -o wide --no-headers | awk '{print $9}')
    images=$(kubectl get ds -n "${NS}" -o wide --no-headers | awk '{print $10}')
    print_list "$names" "$images"
fi

## Kernel Module Status
print "\n${BOLD}Kernel Module status...${RESET}"
print "\n  Checks:"
if ! kubectl get module -n "${NS}" panfs >/dev/null 2>&1; then
    print "    ${YELLOW}⚠ Kernel module CR not found — continuing (only needed if kernel module mode is enabled)${RESET}"
else
    module_ready=$(kubectl get module -n "${NS}" panfs -o jsonpath='{.status.moduleLoader.availableNumber}' 2>/dev/null)
    [ -z "$module_ready" ] && module_ready="0"
    module_desired=$(kubectl get module -n "${NS}" panfs -o jsonpath='{.status.moduleLoader.desiredNumber}' 2>/dev/null)
    [ -z "$module_desired" ] && module_desired="0"

    if [ "$module_ready" = "$module_desired" ] && [ "$module_ready" != "0" ]; then
        print "    ${GREEN}✔ Kernel module is healthy ($module_ready/$module_desired Loaded)${RESET}"
    else
        print "    ${RED}✘ Kernel module is NOT healthy ($module_ready/$module_desired Loaded)${RESET}"
        errors=$((errors+1))
    fi

    print "\n  Details:"
    kubectl describe module -n "${NS}" panfs | sed -n '/^Status/,/^$/p' | sed 's/^Status/Module Status/' | sed 's/^/    /'
    kubectl get nodes -l node-role.kubernetes.io/worker= -o name | while read -r node; do
        print "\n    Node ${node}:"
        kubectl describe "${node}" | sed -n '/^Events/,/^$/p' | sed 's/^/      /'
    done
fi

## Tenant Operator
# The operator is optional for the driver: a CI job verifies the driver before it deploys the operator, so a missing
# operator is a warning. When it is deployed, it must be healthy and its two resource definitions must exist.
print "\n${BOLD}Tenant Operator health...${RESET}"
print "\n  Checks:\n"
if ! kubectl get deploy -n "${NS}" panfs-tenant-operator >/dev/null 2>&1; then
    print "    ${YELLOW}⚠ Tenant Operator deployment not found. Skipping operator checks (it is needed for PanfsNetwork and PanfsStorageClass).${RESET}"
else
    operator_deployed="true"
    operator_ready=$(kubectl get deploy -n "${NS}" panfs-tenant-operator -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
    [ -z "$operator_ready" ] && operator_ready="0"
    operator_expected=$(kubectl get deploy -n "${NS}" panfs-tenant-operator -o jsonpath='{.status.replicas}' 2>/dev/null)
    [ -z "$operator_expected" ] && operator_expected="0"

    if [ "$operator_ready" = "$operator_expected" ] && [ "$operator_ready" != "0" ]; then
        print "    ${GREEN}✔ Tenant Operator deployment is healthy ($operator_ready/$operator_expected Ready)${RESET}"
    else
        print "    ${RED}✘ Tenant Operator deployment is NOT healthy ($operator_ready/$operator_expected Ready)${RESET}"
        errors=$((errors+1))
    fi

    bad_operator_pods=$(kubectl get pods -n "${NS}" -l app=panfs-tenant-operator --no-headers 2>/dev/null | awk '{split($2, a, "/");if (a[1] != a[2] || $3 != "Running")print}')
    if [ -z "$bad_operator_pods" ] && [ "$operator_ready" != "0" ]; then
        print "    ${GREEN}✔ All Tenant Operator pods Running & Ready${RESET}"
    else
        print "    ${RED}✘ Some Tenant Operator pods are not ready${RESET}"
        errors=$((errors+1))
    fi

    for crd in panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com; do
        if kubectl get crd "${crd}" >/dev/null 2>&1; then
            print "    ${GREEN}✔ Resource definition ${crd} is installed${RESET}"
        else
            print "    ${RED}✘ Resource definition ${crd} is missing${RESET}"
            errors=$((errors+1))
        fi
    done

    if [ -n "${TENANT_OPERATOR_IMAGE}" ] && [ "$operator_ready" != "0" ]; then
        operator_image=$(kubectl get deploy -n "${NS}" panfs-tenant-operator -o jsonpath='{.spec.template.spec.containers[?(@.name=="operator")].image}' 2>/dev/null)
        if [ "${operator_image}" != "${TENANT_OPERATOR_IMAGE}" ]; then
            print "    ${RED}✘ Tenant Operator image mismatch. Expected: ${TENANT_OPERATOR_IMAGE}, Found: ${operator_image}${RESET}"
            errors=$((errors+1))
        else
            print "    ${GREEN}✔ Tenant Operator image matches expected: ${BOLD}${TENANT_OPERATOR_IMAGE}${RESET}"
        fi
    elif [ "$operator_ready" != "0" ]; then
        print "    ${CYAN}⚠ Please set TENANT_OPERATOR_IMAGE environment variable to validate the Tenant Operator image.${RESET}"
    fi

    print "\n  Details:"
    print "\n    Pods status:"
    kubectl get pods -n "${NS}" -l app=panfs-tenant-operator 2>&1 | sed 's/^/      /'
    if [ -n "$bad_operator_pods" ] || [ "$operator_ready" = "0" ]; then
        print "\n    Last log lines:"
        kubectl logs -n "${NS}" deployment/panfs-tenant-operator --tail=20 2>&1 | sed 's/^/      /'
    fi
fi

## PanfsNetworks
# Every tenant network must be Ready on all the nodes that it selects. The description shows the overlay address and
# the state of each node, and the events of the operator and of the node pods.
if [ -n "${operator_deployed}" ] && kubectl get crd panfsnetworks.panfs.vdura.com >/dev/null 2>&1; then
    print "\n${BOLD}PanfsNetworks...${RESET}"
    print "\n  Checks:\n"
    networks=$(kubectl get panfsnetworks --all-namespaces -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name} {.status.phase} {.status.readyNodes} {.status.desiredNodes}{"\n"}{end}' 2>/dev/null)
    if [ -z "${networks}" ]; then
        print "    ${YELLOW}⚠ No PanfsNetwork found. Deploy one with make deploy-tenant when the realm has tenant networks.${RESET}"
    else
        while read -r network_ns network_name phase ready_nodes desired_nodes; do
            if [ "${phase}" = "Ready" ] && [ "${ready_nodes:-0}" = "${desired_nodes:-0}" ]; then
                print "    ${GREEN}✔ PanfsNetwork ${network_ns}/${network_name} is Ready on ${ready_nodes}/${desired_nodes} nodes${RESET}"
            else
                print "    ${RED}✘ PanfsNetwork ${network_ns}/${network_name} is ${phase:-not ready} on ${ready_nodes:-0}/${desired_nodes:-0} nodes${RESET}"
                errors=$((errors+1))
            fi
        done <<<"${networks}"

        print "\n  Details:"
        while read -r network_ns network_name _; do
            print "\n    PanfsNetwork ${network_ns}/${network_name}:"
            kubectl describe panfsnetwork -n "${network_ns}" "${network_name}" 2>&1 | sed 's/^/      /'
        done <<<"${networks}"
    fi
fi

## PanfsStorageClasses
# Every PanfsStorageClass must be Ready, which means that the operator created its StorageClass. The description shows
# the parameters, the PanfsNetwork it uses and the events of the operator.
if [ -n "${operator_deployed}" ] && kubectl get crd panfsstorageclasses.panfs.vdura.com >/dev/null 2>&1; then
    print "\n${BOLD}PanfsStorageClasses...${RESET}"
    print "\n  Checks:\n"
    # Fields separated by "|", because the phase and the StorageClass are empty until the operator has handled it.
    psc_list=$(kubectl get panfsstorageclasses --all-namespaces -o jsonpath='{range .items[*]}{.metadata.namespace}|{.metadata.name}|{.status.phase}|{.status.storageClass}{"\n"}{end}' 2>/dev/null)
    if [ -z "${psc_list}" ]; then
        print "    ${YELLOW}⚠ No PanfsStorageClass found. Deploy one with make deploy-storageclass.${RESET}"
    else
        while IFS='|' read -r psc_ns psc_name phase sc_name; do
            if [ "${phase}" != "Ready" ]; then
                print "    ${RED}✘ PanfsStorageClass ${psc_ns}/${psc_name} is ${phase:-not ready}${RESET}"
                errors=$((errors+1))
                continue
            fi
            provisioner=$(kubectl get storageclass "${sc_name}" -o jsonpath='{.provisioner}' 2>/dev/null)
            if [ "${provisioner}" = "${CSI_DRIVER_NAME}" ]; then
                default_sc=$(kubectl get storageclass "${sc_name}" -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' 2>/dev/null)
                [ "${default_sc}" = "true" ] && default_sc=" (default)" || default_sc=""
                print "    ${GREEN}✔ PanfsStorageClass ${psc_ns}/${psc_name} is Ready: StorageClass ${sc_name}${default_sc} uses ${CSI_DRIVER_NAME}${RESET}"
            elif [ -z "${provisioner}" ]; then
                print "    ${RED}✘ PanfsStorageClass ${psc_ns}/${psc_name} is Ready, but its StorageClass '${sc_name}' is missing${RESET}"
                errors=$((errors+1))
            else
                print "    ${RED}✘ StorageClass ${sc_name} of PanfsStorageClass ${psc_ns}/${psc_name} uses ${provisioner}, not ${CSI_DRIVER_NAME}${RESET}"
                errors=$((errors+1))
            fi
        done <<<"${psc_list}"

        print "\n  Details:"
        print "\n    StorageClasses of the driver:"
        kubectl get storageclass 2>/dev/null | awk -v driver="${CSI_DRIVER_NAME}" 'NR == 1 || $0 ~ " " driver " "' | sed 's/^/      /'
        while IFS='|' read -r psc_ns psc_name _; do
            print "\n    PanfsStorageClass ${psc_ns}/${psc_name}:"
            kubectl describe panfsstorageclass -n "${psc_ns}" "${psc_name}" 2>&1 | sed 's/^/      /'
        done <<<"${psc_list}"
    fi
fi

## Final verdict
print "\n${BOLD}Validation Status:${RESET}"
if [ "$errors" -eq 0 ]; then
    if [ -n "${csi_controller_deployed}" ] && [ -n "${csi_node_deployed}" ]; then
        if [ -n "${operator_deployed}" ]; then
            if [ -n "${psc_list}" ]; then
                print "  ${GREEN}✔ All checks passed.${RESET}"
            else
                print "  ${GREEN}✔ All checks passed. Safe to deploy the StorageClass.${RESET}"
            fi
        else
            print "  ${GREEN}✔ All checks passed.${RESET} Deploy the Tenant Operator before the StorageClass."
        fi
        exit 0
    else
        if [ -n "${csi_controller_deployed}" ] || [ -n "${csi_node_deployed}" ]; then
            print "  ${YELLOW}⚠ Partial CSI components detected in the cluster. Please ensure that both the PanFS CSI Controller and Node components are deployed in the ${NS} namespace.${RESET}"
            exit 1
        else
            print "  ${YELLOW}⚠ No CSI components detected in the cluster.${RESET}"
            exit 0
        fi
    fi
else
    print "${RED}✘ $errors issue(s) detected.${RESET}"
    exit 1
fi