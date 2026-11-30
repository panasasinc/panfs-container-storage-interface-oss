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

# Collects diagnostic data of the PanFS CSI driver, the PanFS Tenant operator and their tenants
# into a directory and a .tar.gz archive for VDURA Technical Support.
#
# Usage: bash collect-csi-diagnostics.sh
#   DRIVER_NAMESPACE  namespace of the driver and the operator (default: csi-panfs)
#   OUTPUT_DIR        directory to write to (default: panfs-csi-diagnostics-<TIMESTAMP>)
#
# Needs kubectl with read access to the whole cluster; helm is optional.
# The script never reads the values of a Secret, only the names of its keys.
# Read the files before you send them: logs can hold addresses of your realm.

set -uo pipefail

DRIVER_NAMESPACE="${DRIVER_NAMESPACE:-csi-panfs}"
DRIVER_NAME="com.vdura.csi.panfs"
TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
OUTPUT_DIR="${OUTPUT_DIR:-panfs-csi-diagnostics-${TIMESTAMP}}"

if ! command -v kubectl >/dev/null 2>&1; then
    echo "Error: kubectl not found" >&2
    exit 1
fi
if ! kubectl get --raw /version >/dev/null 2>&1; then
    echo "Error: kubectl cannot reach the cluster; check the kubeconfig and the context" >&2
    exit 1
fi

mkdir -p "${OUTPUT_DIR}"
echo "Collecting PanFS CSI diagnostics into ${OUTPUT_DIR}"

# run <file> <command>: runs the command and writes the command, its output and its errors to the file.
# The command is a fixed string of this script, so eval only adds pipes and quotes.
run() {
    local file="${OUTPUT_DIR}/$1"
    local cmd="$2"
    echo "  ${file##*/}"
    {
        echo "\$ ${cmd}"
        eval "${cmd}" 2>&1 || echo "(exit code $?)"
        echo
    } >>"${file}"
}

# names <kubectl get arguments>: prints namespace/name of every object, one per line.
names() {
    kubectl get "$@" -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{"\n"}{end}' 2>/dev/null
}

echo "Cluster and nodes"
run 01-cluster.txt "kubectl version"
run 01-cluster.txt "kubectl get nodes -o wide"
run 02-node-labels.txt "kubectl get nodes --show-labels"
if command -v helm >/dev/null 2>&1; then
    run 03-helm-releases.txt "helm list -A"
else
    echo "helm not found" >"${OUTPUT_DIR}/03-helm-releases.txt"
fi

echo "CSI driver"
run 10-driver.txt "kubectl get csidriver ${DRIVER_NAME} -o yaml"
run 10-driver.txt "kubectl get csinode"
run 11-driver-namespace.txt "kubectl get namespace ${DRIVER_NAMESPACE} --show-labels"
run 11-driver-namespace.txt "kubectl -n ${DRIVER_NAMESPACE} get all -o wide"
run 12-driver-pods-describe.txt "kubectl -n ${DRIVER_NAMESPACE} describe pods"
run 13-driver-events.txt "kubectl -n ${DRIVER_NAMESPACE} get events --sort-by=.lastTimestamp"
run 14-controller-logs.txt "kubectl -n ${DRIVER_NAMESPACE} logs -l app=csi-panfs-controller --all-containers --prefix --tail=1000"
run 15-controller-previous-logs.txt "kubectl -n ${DRIVER_NAMESPACE} logs -l app=csi-panfs-controller --all-containers --prefix --previous --tail=1000"
run 16-node-logs.txt "kubectl -n ${DRIVER_NAMESPACE} logs -l app=csi-panfs-node --all-containers --prefix --tail=1000 --max-log-requests=100"
run 17-node-previous-logs.txt "kubectl -n ${DRIVER_NAMESPACE} logs -l app=csi-panfs-node --all-containers --prefix --previous --tail=500 --max-log-requests=100"

echo "KMM (PanFS kernel module)"
if kubectl get crd modules.kmm.sigs.x-k8s.io >/dev/null 2>&1; then
    run 20-kmm-module.yaml "kubectl get modules.kmm.sigs.x-k8s.io -A -o yaml"
    run 21-kmm-nodemodulesconfigs.yaml "kubectl get nodemodulesconfigs -o yaml"
    # The ready label has an empty value: filter with -l, a column from -L stays blank
    run 22-kmm-ready-nodes.txt "kubectl get nodes -l kmm.node.kubernetes.io/${DRIVER_NAMESPACE}.panfs.ready"
    run 23-kmm-pods.txt "kubectl get pods -A -l app.kubernetes.io/component=kmm -o wide"
    for pod in $(names pods -l app.kubernetes.io/component=kmm); do
        run 24-kmm-logs.txt "kubectl -n ${pod%%/*} logs ${pod#*/} --all-containers --prefix --tail=500"
    done
else
    echo "KMM is not installed: the CRD modules.kmm.sigs.x-k8s.io does not exist" >"${OUTPUT_DIR}/20-kmm-module.yaml"
fi

echo "PanFS Tenant operator"
run 30-operator-crds.txt "kubectl get crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com"
# The operator can run under any release name: find its Deployment by its image.
for deployment in $(kubectl get deployments -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.spec.template.spec.containers[*].image}{"\n"}{end}' 2>/dev/null |
    awk '$0 ~ /panfs-tenant-operator/ {print $1}'); do
    ns=${deployment%%/*}
    name=${deployment#*/}
    run 31-operator-describe.txt "kubectl -n ${ns} describe deployment ${name}"
    run 32-operator-logs.txt "kubectl -n ${ns} logs deployment/${name} --tail=3000"
    run 33-operator-previous-logs.txt "kubectl -n ${ns} logs deployment/${name} --previous --tail=1000"
done
[ -e "${OUTPUT_DIR}/31-operator-describe.txt" ] ||
    echo "No Deployment with the image panfs-tenant-operator: the operator is not installed" >"${OUTPUT_DIR}/31-operator-describe.txt"

if kubectl get crd panfsnetworks.panfs.vdura.com >/dev/null 2>&1; then
    echo "Tenant networks"
    run 40-panfsnetworks.txt "kubectl get panfsnetworks -A -o wide"
    run 40-panfsnetworks.txt "kubectl get nodes -L panfs.vdura.com/tenant,panfs.vdura.com/tenant-network"
    run 41-calico-env.txt "kubectl -n kube-system get daemonset calico-node -o jsonpath='{.spec.template.spec.containers[0].env}'"
    for network in $(names panfsnetworks); do
        ns=${network%%/*}
        name=${network#*/}
        prefix="42-${ns}-${name}"
        run "${prefix}-panfsnetwork.txt" "kubectl -n ${ns} describe panfsnetwork ${name}"
        run "${prefix}-panfsnetwork.txt" "kubectl -n ${ns} get panfsnetwork ${name} -o yaml"
        run "${prefix}-panfsnetwork.txt" "kubectl -n ${ns} get events --field-selector involvedObject.kind=PanfsNetwork --sort-by=.lastTimestamp"
        run "${prefix}-pods.txt" "kubectl -n ${ns} get daemonset panfs-tenant-network-${name} -o wide"
        run "${prefix}-pods.txt" "kubectl -n ${ns} describe pods -l app=panfs-tenant-network-${name}"
        run "${prefix}-pod-logs.txt" "kubectl -n ${ns} logs -l app=panfs-tenant-network-${name} --all-containers --prefix --tail=500 --max-log-requests=100"
        # The realm Secret: only the names of its keys, never the values
        secret=$(kubectl -n "${ns}" get panfsnetwork "${name}" -o jsonpath='{.spec.realmSecretName}' 2>/dev/null)
        if [ -n "${secret}" ]; then
            run "${prefix}-realm-secret-keys.txt" "kubectl -n ${ns} get secret ${secret} -o go-template='{{range \$k, \$v := .data}}{{\$k}}{{\"\\n\"}}{{end}}'"
        fi
    done
fi

if kubectl get crd panfsstorageclasses.panfs.vdura.com >/dev/null 2>&1; then
    echo "PanFS StorageClasses"
    run 50-panfsstorageclasses.txt "kubectl get panfsstorageclasses -A -o wide"
    for psc in $(names panfsstorageclasses); do
        ns=${psc%%/*}
        name=${psc#*/}
        prefix="51-${ns}-${name}"
        run "${prefix}-panfsstorageclass.txt" "kubectl -n ${ns} describe panfsstorageclass ${name}"
        run "${prefix}-panfsstorageclass.txt" "kubectl -n ${ns} get panfsstorageclass ${name} -o yaml"
        run "${prefix}-panfsstorageclass.txt" "kubectl -n ${ns} get events --field-selector involvedObject.kind=PanfsStorageClass --sort-by=.lastTimestamp"
        run "${prefix}-secret-reader.txt" "kubectl -n ${ns} get role,rolebinding panfs-storage-class-${name} -o yaml"
    done
fi

echo "StorageClasses, volumes and workloads"
for sc in $(kubectl get storageclass -o jsonpath="{range .items[?(@.provisioner=='${DRIVER_NAME}')]}{.metadata.name}{'\n'}{end}" 2>/dev/null); do
    run 60-storageclasses.yaml "kubectl get storageclass ${sc} -o yaml"
done
run 61-volumes.txt "kubectl get pv -o wide"
run 61-volumes.txt "kubectl get pvc -A -o wide"
# Claims that are not bound, at most 20
for pvc in $(kubectl get pvc -A -o jsonpath='{range .items[?(@.status.phase!="Bound")]}{.metadata.namespace}{"/"}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -20); do
    run 62-unbound-claims.txt "kubectl -n ${pvc%%/*} describe pvc ${pvc#*/}"
done
# Pods that are not running, at most 20
run 63-pods-not-running.txt "kubectl get pods -A -o wide --field-selector=status.phase!=Running,status.phase!=Succeeded"
for pod in $(kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -20); do
    run 64-pods-not-running-describe.txt "kubectl -n ${pod%%/*} describe pod ${pod#*/}"
done

echo "Events and admission"
run 70-events.txt "kubectl get events -A --sort-by=.lastTimestamp | tail -500"
run 71-admission-webhooks.txt "kubectl get validatingwebhookconfigurations,mutatingwebhookconfigurations"
if kubectl api-resources --api-group=security.openshift.io -o name 2>/dev/null | grep -q securitycontextconstraints; then
    run 72-openshift-scc.txt "kubectl get securitycontextconstraints"
fi

cat >"${OUTPUT_DIR}/00-SUMMARY.txt" <<EOF
PanFS CSI diagnostics, collected $(date)
Driver namespace: ${DRIVER_NAMESPACE}

01-03  Cluster, nodes, Helm releases (chart versions)
10-17  CSI driver: CSIDriver, CSINode, pods, events, controller and node logs
20-24  KMM: Module, NodeModulesConfigs, nodes with the module loaded, KMM logs
30-33  PanFS Tenant operator: CRDs, Deployment, logs
40-42  Tenant networks: status, node labels, Calico setting, node pods and logs, events,
       the key names of the realm Secret (it must have api and token)
50-51  PanFS StorageClasses: status, events, the Role that lets the CSI controller read the Secret
60-64  StorageClasses, volumes, claims that are not bound, pods that are not running
70-72  Events of the cluster, admission webhooks, OpenShift SCCs

Start with 03 (versions), then the phase of every PanfsNetwork and PanfsStorageClass (40, 50),
then the events and the logs. See docs/Troubleshooting.md, docs/Tenant-Guide.md and docs/StorageClass-Guide.md.
EOF

ARCHIVE="${OUTPUT_DIR}.tar.gz"
tar -czf "${ARCHIVE}" "${OUTPUT_DIR}"
echo
echo "Done: $(find "${OUTPUT_DIR}" -type f | wc -l | tr -d ' ') files in ${OUTPUT_DIR}"
echo "Archive: ${ARCHIVE}"
echo "Read the files before you send the archive: logs can hold addresses of your realm."
