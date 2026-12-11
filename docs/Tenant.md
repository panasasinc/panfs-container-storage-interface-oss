<!--
  Copyright 2025 VDURA Inc.

  Licensed under the Apache License, Version 2.0 (the "License");
  you may not use this file except in compliance with the License.
  You may obtain a copy of the License at

      http://www.apache.org/licenses/LICENSE-2.0

  Unless required by applicable law or agreed to in writing, software
  distributed under the License is distributed on an "AS IS" BASIS,
  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
  See the License for the specific language governing permissions and
  limitations under the License.
-->

# PanFS Tenant Guide

## In short

A volume of a PanFS tenant is reachable only from the network of that tenant.
With a tenant network, the PanFS Tenant operator puts Kubernetes nodes on that network and marks the nodes where it
works. Without one, the nodes reach the realm over their own network (single-tenant mode), and the operator starts
no pods. In both cases the tenant is described by one `PanfsTenant` resource.
The driver chart installs the operator once per cluster, with the driver.
You then install one `panfs-tenant` Helm release per tenant.
This guide is for cluster administrators: it covers install, check, change, remove, and troubleshooting.
The parts about node pods and the network apply only with `network.enabled=true`.
After the tenant is ready, create its StorageClass with the [StorageClass Guide](StorageClass.md).

The fields, the status and the events of a `PanfsTenant` are in the [PanfsTenant reference](#panfstenant-reference).
All chart values are in the [driver chart readme](../charts/panfs-csi-driver/Readme.md) (`tenantOperator.*`)
and the [tenant chart readme](../charts/panfs-tenant/Readme.md).

## Table of Contents

- [How the pieces fit](#how-the-pieces-fit)
- [What happens on a node](#what-happens-on-a-node)
- [Topology](#topology)
- [Requirements](#requirements)
- [Install the operator](#install-the-operator)
- [Deploy a tenant](#deploy-a-tenant)
- [Check the tenant](#check-the-tenant)
- [Change or remove a tenant](#change-or-remove-a-tenant)
- [Uninstall the operator](#uninstall-the-operator)
- [PanfsTenant reference](#panfstenant-reference)
- [Troubleshooting](#troubleshooting)

## How the pieces fit

The **operator** is one pod per cluster, next to the PanFS CSI driver. It serves the resource `PanfsTenant`
(and `PanfsStorageClass`, see the StorageClass Guide). A **tenant** lives in a namespace of its own and needs
two objects there: a Secret with the PanAPI address and the token of the tenant, and a `PanfsTenant` that names
the Secret, selects the nodes and says whether the tenant has a network. The chart `panfs-tenant` always creates both.

With `network.enabled=true`, the operator creates a DaemonSet for the `PanfsTenant`. Its **node pods** attach their
node to the tenant subnet in the realm, build the tenant interface, and mark the node as ready.
Without `network.enabled` (the default), the operator starts no pods: the nodes reach the realm over their own
network, as in [single-tenant mode](./Overview.md#single-tenant-mode), and the `PanfsTenant` only reports the tenant and its
topology. The rest of this section describes the tenant network.

```mermaid
flowchart TD
    OP["PanFS Tenant operator<br/>(namespace csi-panfs)"]
    API[("PanFS realm<br/>PanAPI")]
    subgraph ns ["Namespace #lt;TENANT_NAMESPACE#gt;"]
        SEC["Secret #lt;RELEASE#gt;<br/>api, token"]
        PN["PanfsTenant #lt;TENANT_NAMESPACE#gt;"]
        DS["DaemonSet<br/>panfs-tenant-network-#lt;TENANT_NAMESPACE#gt;"]
    end
    W1["worker-1<br/>tenant=#lt;TENANT_NAMESPACE#gt;"]
    W2["worker-2<br/>tenant=#lt;TENANT_NAMESPACE#gt;"]
    W3["worker-3<br/>no label: not touched"]

    PN -->|names| SEC
    OP -->|reads| PN
    OP -->|"check the token: tenant, subnet"| API
    OP -->|creates| DS
    DS -->|node pod| W1
    DS -->|node pod| W2
    W1 -->|"attach worker-1 to the tenant subnet"| API
    W2 -->|"attach worker-2 to the tenant subnet"| API
```

Two node labels are involved. The cluster administrator puts a label of choice on the nodes meant for the tenant,
for example `panfs.vdura.com/tenant=<TENANT>`; the chart value `tenant=<TENANT>` selects it.
The node pod sets the *ready label* `panfs.vdura.com/tenant-network=<TENANT_NAMESPACE>` while the network of the
tenant works on its node. The value of the ready label is the namespace of the `PanfsTenant`.
The status of the resource lists both labels in `topology`, and the StorageClass of the tenant uses them,
so Kubernetes places every pod with a volume of the tenant on a node of the tenant where the network works.
[Node labels](./Troubleshooting.md#node-labels) lists all labels.

## What happens on a node

```mermaid
sequenceDiagram
    autonumber
    participant U as You
    participant OP as Operator
    participant API as PanAPI (realm)
    participant POD as Node pod
    participant N as Node
    participant DIR as Tenant director

    U->>OP: create Secret and PanfsTenant
    OP->>API: check the token: its tenant and the subnet of the tenant
    API-->>OP: tenant #lt;TENANT_NAMESPACE#gt;, subnet found
    Note over OP: refuse a second PanfsTenant for the same tenant
    OP->>POD: create DaemonSet: one pod per selected node
    POD->>API: read the attachment of this node; create it when there is none
    API-->>POD: overlay address, segment (VXLAN or VLAN)
    POD->>N: build the tenant interface (VXLAN or VLAN)
    POD->>N: move the interface to the firewalld zone
    POD->>DIR: ping a director on the tenant interface
    DIR-->>POD: reply
    POD->>N: set label panfs.vdura.com/tenant-network=#lt;TENANT_NAMESPACE#gt; and the node annotations
    Note over POD: the pod becomes Ready
    OP->>N: read the node annotations and the ready pods of the DaemonSet
    OP->>U: status: phase Ready, nodes, events
```

**Why the operator asks PanAPI for the tenant of the token (step 2).** The node pods do not need the tenant name:
they attach with the token alone. The operator asks for three reasons:

1. **One `PanfsTenant` per tenant.** Two `PanfsTenant` resources for the same tenant would run two DaemonSets on
   the same nodes, and removing one would take the nodes off the network that the other one still uses. Two Secrets
   can hold different tokens of the same tenant, so only the tenant name shows the conflict. The operator refuses
   the second resource with phase `Error` and the reason `TenantAlreadyServed`.
2. **An early check.** The same call shows that the token works and that the tenant has a subnet. A wrong Secret
   gets phase `Error` with a clear message before any pod starts on the nodes.
3. **The status.** The `TENANT` column of `kubectl get panfstenant` shows the tenant.

The node pod repeats its checks every 30 seconds (`interval`). Each check reads the attachment of the node and
creates it only when the realm has none, so a node that stays attached causes no writes on the realm.
When a check fails, it removes the ready label, and Kubernetes places no new pod with a tenant volume on that node. The operator itself works in
passes every 15 seconds (`resync`), so a change can take up to 15 seconds to show in the status.

A restart or an upgrade of a node pod is not a removal: the interface and the attachment stay, so mounted volumes
keep working. A node *leaves* the tenant when it no longer matches the node selector, or when the `PanfsTenant` is
deleted. Its pod then removes the ready label and the interface, and detaches the node in the realm.

The phase of a `PanfsTenant`:

```mermaid
flowchart LR
    NEW(("created")) --> P[Pending]
    P -->|every selected node is ready| R[Ready]
    R -->|a node is not ready, or a new node joins| P
    P -->|wrong Secret, PanAPI error, conflict| E[Error]
    R -->|wrong Secret, PanAPI error, conflict| E
    E -->|the cause is fixed| P
    P -->|deleted| X[Removing]
    R -->|deleted| X
    E -->|deleted| X
    X -->|every pod has cleaned up its node| GONE(("gone"))
```

## Topology

The topology of a tenant is the list of node labels that every node of the tenant has. The operator writes it to
`status.topology`, as a list of `key` and `value`:

- the labels of `spec.nodeSelector`, sorted by key, and
- with the tenant network, `panfs.vdura.com/tenant-network=<NAMESPACE>`.

A StorageClass of the namespace has them as one term of `allowedTopologies`, so a node needs all of the labels (AND).
The chart value `tenant=<VALUE>` is the short form of the node selector `panfs.vdura.com/tenant: <VALUE>`.
It is the value of the node label, not the name of the tenant in the realm, which the operator reads from the token.
Set `tenant` or `nodeSelector`, not both: the install stops. Use `nodeSelector` for other labels.
The node selector works with or without the tenant network.

| Tenant network | Node selector                    | `status.topology`                                                                 | Volumes mount on                       |
|:---------------|:---------------------------------|:----------------------------------------------------------------------------------|:---------------------------------------|
| yes            | `panfs.vdura.com/tenant=acmecsi` | `panfs.vdura.com/tenant=acmecsi` and `panfs.vdura.com/tenant-network=<NAMESPACE>` | selected nodes where the network works |
| no             | `panfs.vdura.com/tenant=acmecsi` | `panfs.vdura.com/tenant=acmecsi`                                                  | selected nodes                         |
| no             | none                             | empty: no `allowedTopologies`                                                     | every node with the CSI node plugin    |

The ready label of the KMM module and `node.kubernetes.io/csi-driver.panfs.ready` are not part of the topology on
purpose. The node affinity of a PersistentVolume cannot change, and those labels depend on how the driver is installed.

## Requirements

Without `network.enabled`, only the first two items below apply, together with the PanAPI token and its permissions.

- **The PanFS CSI driver is installed.** The operator reads the namespace of the driver from the CSIDriver object
  `com.vdura.csi.panfs`. The operator chart stops when that object is missing.
- **A namespace other than `default`** for the operator and for every tenant. Both charts refuse `default`.
- **The tenant in the realm** has a subnet on a VXLAN or a VLAN segment, and a storageset.
- **The token** belongs to a service account of the tenant. The operator and the node pods need the permissions in
  [Permissions per operation](./Overview.md#permissions-per-operation).
- **PanAPI is reachable** from the operator pod (pod network) and from the nodes (host network).
- **The tenant namespace allows privileged pods.** The node pods use the host network and a `hostPath` volume.
  On a cluster that enforces Pod Security, label the namespace:

  ```bash
  kubectl label namespace <TENANT_NAMESPACE> pod-security.kubernetes.io/enforce=privileged
  ```

- **On OpenShift, the node pods need a Security Context Constraint (SCC).** The Pod Security label is not enough
  there. Besides the host network and the `hostPath` volume `/run/dbus`, the node pods add the capabilities
  `NET_ADMIN` and `NET_RAW` and run with the SELinux type `spc_t`. Of the default SCCs, only `privileged` allows all
  of this. [OpenShift: allow the node pods](#openshift-allow-the-node-pods) defines a custom SCC that allows
  exactly this, and grants it to the node pods of each tenant.
- **The underlay network carries the tenant network.** The operator builds the tenant interface, sets its MTU and
  moves it to a firewalld zone, but it cannot configure the network outside the node:
  - **MTU.** On a VXLAN segment, every packet on the tenant interface gets 50 more bytes of VXLAN, UDP and IP
    headers. The underlay between the nodes and the realm nodes must carry the MTU of the tenant subnet plus
    50 bytes; otherwise large packets are lost while a ping still works.
  - **Firewalls.** On a VXLAN segment, UDP on the tunnel port of the realm (4789 is the standard VXLAN port)
    must pass in both directions between the nodes and the realm nodes.
    The nodes and the operator pod also need PanAPI over HTTPS.
    The operator handles firewalld on the node only; cloud security groups, `nftables` or `iptables` rules and
    switch ACLs are yours.
  - **VLAN fabric.** On a VLAN segment, the switch ports of the nodes must carry the VLAN of the tenant, tagged, on
    the parent interface (see [Segment types](#segment-types)).
- **The image pull secret**, for an operator image in a private registry, exists in every tenant namespace, with
  the name given in `tenantOperator.nodeImagePullSecrets`. The node pods use the operator image.
- **One namespace, one `PanfsTenant`.** The operator refuses a second `PanfsTenant` in a namespace.
  With the tenant network, it is also one tenant, one `PanfsTenant`, and one node, one tenant: the operator refuses a
  second `PanfsTenant` for the same tenant, and two that select the same node. Without the network, there is no
  such claim, because no pod changes a node.
- **Calico is pinned to the node address.** With its default address detection, Calico can move a node to its new
  tenant address, and the network between the nodes then fails. Do this once per cluster, before the first tenant:

  ```bash
  kubectl -n kube-system set env daemonset/calico-node IP_AUTODETECTION_METHOD=kubernetes-internal-ip
  kubectl -n kube-system rollout status daemonset/calico-node
  ```

  Other network plugins that pick the node address by themselves need the same care.

### OpenShift: allow the node pods

The charts do not create OpenShift objects. Create the SCC and its ClusterRole once per cluster, before the first
tenant. The SCC allows what the node pods use and nothing more: the host network, `hostPath` volumes, the
capabilities `NET_ADMIN` and `NET_RAW`, and the SELinux type `spc_t`. It allows no privileged container.

```bash
kubectl apply -f - <<'EOF'
apiVersion: security.openshift.io/v1
kind: SecurityContextConstraints
metadata:
  name: panfs-tenant-network
allowHostNetwork: true
allowHostDirVolumePlugin: true
allowHostPorts: false
allowHostPID: false
allowHostIPC: false
allowPrivilegedContainer: false
allowPrivilegeEscalation: false
allowedCapabilities: [NET_ADMIN, NET_RAW]
defaultAddCapabilities: []
requiredDropCapabilities: []
readOnlyRootFilesystem: false
runAsUser:
  type: RunAsAny
seLinuxContext:
  type: RunAsAny
fsGroup:
  type: RunAsAny
supplementalGroups:
  type: RunAsAny
volumes: [hostPath, secret, projected]
users: []
groups: []
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: panfs-tenant-network-scc
rules:
  - apiGroups: [security.openshift.io]
    resources: [securitycontextconstraints]
    resourceNames: [panfs-tenant-network]
    verbs: [use]
EOF
```

Then, for every tenant with a network, bind the ClusterRole to the ServiceAccount of its node pods, together with the tenant chart
of [step 2](#2-install-the-tenant-chart). The operator names that ServiceAccount after the DaemonSet of the node pods,
`panfs-tenant-network-<PANFSTENANT_NAME>`, and the tenant chart names the `PanfsTenant` after the Helm release.
With the release named after the namespace, as in step 2:

```bash
kubectl create namespace <TENANT_NAMESPACE>
kubectl -n <TENANT_NAMESPACE> create rolebinding panfs-tenant-network-scc \
    --clusterrole=panfs-tenant-network-scc \
    --serviceaccount=<TENANT_NAMESPACE>:panfs-tenant-network-<TENANT_NAMESPACE>

helm upgrade --install <TENANT_NAMESPACE> charts/panfs-tenant \
    --namespace <TENANT_NAMESPACE> \
    --set realm.api=<REALM_API> \
    --set realm.token="$(cat <TOKEN_FILE>)" \
    --set network.enabled=true \
    --set tenant=<TENANT_NAMESPACE>
```

The RoleBinding can exist before the ServiceAccount: the operator creates the ServiceAccount when it processes the
`PanfsTenant`, and the binding applies from then on. To check the name of the ServiceAccount, read the name of
the DaemonSet:

```bash
kubectl -n <TENANT_NAMESPACE> get panfstenant -o jsonpath='{.items[0].status.daemonSet}'
```

If the node pods do not start, `kubectl -n <TENANT_NAMESPACE> describe daemonset` shows the SCC error, for example
`unable to validate against any security context constraint`.

## Install the operator

The operator is part of the PanFS CSI driver chart. It is installed once per cluster, in the namespace of the
driver (`csi-panfs` in these examples), together with the driver and the two resource definitions
(`PanfsTenant` and `PanfsStorageClass`). No separate install step is needed;
see [Installation, section 4](Installation.md#4-install-the-csi-driver-and-the-panfs-tenant-operator).

```bash
helm upgrade --install csi-panfs charts/panfs-csi-driver \
    --namespace csi-panfs \
    --wait
```

The operator values are `tenantOperator.*`.
For an image in a private registry, add `--set tenantOperator.image=<REGISTRY>/panfs-tenant-operator:<TAG>`.
The `imagePullSecrets` of the driver chart apply to the operator pod;
the node pods in the tenant namespaces take `tenantOperator.nodeImagePullSecrets`.
To leave the operator out, set `tenantOperator.enabled=false`.
All values are in the [driver chart readme](../charts/panfs-csi-driver/Readme.md).

Without Helm, every manifest in `deploy/k8s/csi-driver/` installs the operator with the driver; see
[deploy/k8s](../deploy/k8s/Readme.md).

### Check the operator

The health check of the chart runs a pod with the operator image and prints a report. It changes nothing, so you
can run it at any time:

```bash
helm test csi-panfs --namespace csi-panfs --logs
```

```text
PanFS Tenant operator health check (Deployment csi-panfs/panfs-tenant-operator)
OK: the operator is available, both resource definitions are established, and it has processed all 3 resource(s).
Resources that are not ready (their status says why; this does not fail the check):
  - PanfsStorageClass default/sc-2: phase Error: namespace "default" has no PanfsTenant; ...
```

The check fails when the Deployment is not available, when a resource definition is missing or not established,
or when the operator has not processed a resource within `test.timeout` (120 seconds). A resource that the operator
processed and found wrong does not fail the check: it is listed, because the cause is in the resource.

The same checks by hand:

```bash
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator
kubectl get crd panfstenants.panfs.vdura.com panfsstorageclasses.panfs.vdura.com
kubectl -n csi-panfs logs deployment/panfs-tenant-operator | head -20
```

A healthy start logs `"starting panfs-tenant-operator" ... operator=true` and then `"running as the operator"`.

### Upgrade the operator

Helm installs resource definitions (CRDs) only on the first install and never upgrades them. After an upgrade of
the driver chart, apply them yourself:

```bash
kubectl apply --server-side -f charts/panfs-csi-driver/crds/
```

When the image changes, the operator also updates the DaemonSet of every `PanfsTenant`. The node pods restart
one node at a time, and mounted volumes keep working.

## Deploy a tenant

Replace `<TENANT_NAMESPACE>` with the name of your tenant. The examples use the same name for the namespace.
The chart creates the Secret and the `PanfsTenant` in every case; `network.enabled=true` adds the tenant network.
For single-tenant mode, which has no network, see [Single-tenant mode](./Overview.md#single-tenant-mode).

### 1. Label the nodes of the tenant

```bash
kubectl label node <NODE_NAME> panfs.vdura.com/tenant=<TENANT_NAMESPACE>
```

Any label works. Without a node selector in the next step, **all** nodes of the cluster are used, the control plane
nodes included. Label only nodes on which KMM loads the PanFS module (`kmm.selector` of the driver chart): on any
other node, pods of tenant volumes are scheduled, but no CSI node pod mounts their volumes.
See [Node labels](./Troubleshooting.md#node-labels).

### 2. Install the tenant chart

```bash
helm install <TENANT_NAMESPACE> charts/panfs-tenant \
    --namespace <TENANT_NAMESPACE> --create-namespace \
    --set realm.api=<REALM_API> \
    --set realm.token="$(cat <TOKEN_FILE>)" \
    --set network.enabled=true \
    --set tenant=<TENANT_NAMESPACE>
```

`network.enabled=true` makes the operator put the selected nodes on the tenant network; the default is `false`.
`tenant=<VALUE>` is the short form of the node selector `panfs.vdura.com/tenant: <VALUE>`; see [Topology](#topology).
For other labels, use `nodeSelector` instead. A label key with dots needs a backslash before each dot on the
command line (`--set 'nodeSelector.example\.com/role=storage'`); a values file needs none.
The chart names the Secret after the release.

Before it creates anything, the chart checks that the operator is installed; the
[tenant chart readme](../charts/panfs-tenant/Readme.md#requirements) lists all checks.

Options for the realm connection:

| Situation                                     | Values                                        |
|:----------------------------------------------|:----------------------------------------------|
| keep the token out of the Helm values         | your own Secret, then `existingSecret=<NAME>` |
| a private CA signed the realm certificate     | `--set-file realm.caCert=ca.pem`              |
| the certificate cannot be verified, test only | `--set realm.insecureSkipTLSVerify=true`      |

With `existingSecret`, create the Secret first:

```bash
kubectl create namespace <TENANT_NAMESPACE>
kubectl -n <TENANT_NAMESPACE> create secret generic <TENANT_NAMESPACE>-realm \
    --from-literal=api=<PANAPI_ADDRESS> \
    --from-literal=token=<TOKEN>

helm install <TENANT_NAMESPACE> charts/panfs-tenant --namespace <TENANT_NAMESPACE> \
    --set existingSecret=<TENANT_NAMESPACE>-realm \
    --set network.enabled=true \
    --set tenant=<TENANT_NAMESPACE>
```

`realm.insecureSkipTLSVerify=true` is for a test realm only. [TLS to PanAPI](./Overview.md#tls-to-panapi) explains
the risk and what the realm certificate needs.

Without Helm, apply a Secret and the template `deploy/k8s/tenant/template-panfstenant.yaml`; see the
[manifests readme](../deploy/k8s/Readme.md).

With the Makefile of the repository, `make deploy-tenant` does steps 2 and 3. It reads the namespace from
`TENANT_NAMESPACE`, the realm connection from `REALM_API` and `REALM_TOKEN` (and `REALM_CA_CERT` or
`REALM_INSECURE_SKIP_TLS_VERIFY`), and an optional node label from `TENANT_NODE_SELECTOR`, for example
`panfs.vdura.com/tenant=<TENANT_NAMESPACE>`. It creates the namespace with the Pod Security level `privileged`,
the Secret `<TENANT_NAMESPACE>-realm` and a `PanfsTenant` named after the namespace, with the tenant network on,
and it waits until the tenant is `Ready`.
It uses the tenant chart when `USE_HELM=true`, and the template otherwise.

### 3. Wait until the tenant is ready

```bash
helm test <TENANT_NAMESPACE> --namespace <TENANT_NAMESPACE>
```

The test passes when the `PanfsTenant` reaches the phase `Ready`. It fails after 300 seconds (`test.timeout`).
Without the tenant network, the phase is `Ready` as soon as the operator has read the tenant of the token.

## Check the tenant

```bash
kubectl get panfstenants --all-namespaces
kubectl -n <TENANT_NAMESPACE> describe panfstenant <TENANT_NAMESPACE>
kubectl get nodes --label-columns panfs.vdura.com/tenant,panfs.vdura.com/tenant-network
```

A healthy tenant looks like this:

```text
NAMESPACE            NAME                 TENANT               NODES   READY   PHASE   NETWORK   AGE
<TENANT_NAMESPACE>   <TENANT_NAMESPACE>   <TENANT_NAMESPACE>   3       3       Ready   true      5m
```

`-o wide` adds the message. `kubectl describe` shows every node with its state and its address
on the tenant network, and the recent events. The condition `CSIDriverReady` is `True` when every ready node also
runs the PanFS CSI node plugin; see [mounts fail on some nodes](#phase-ready-but-mounts-fail-on-some-nodes).
The [PanfsTenant reference](#panfstenant-reference) lists the status fields and the events.

## Change or remove a tenant

- **Add a node:** give it the label of the node selector. With a tenant network, a pod starts on it within a minute.
- **Remove a node:** move the pods with tenant volumes away from the node first, then remove the label. Before its
  pod stops, it removes the ready label and the interface, and detaches the node in the realm.
- **Change a setting:** run `helm upgrade` with the new values. The operator updates the DaemonSet.
- **Turn the tenant network off:** run `helm upgrade` with `network.enabled=false`. The operator deletes the
  DaemonSet, the pods clean up their nodes, the operator removes the ready labels that are left, and then it serves
  the tenant without a network. The topology then loses the label `panfs.vdura.com/tenant-network`.
  A volume that exists keeps its node affinity, which still names that label, so its pods cannot be scheduled
  once the label is gone. Turn the network off only for a tenant without volumes, or recreate the volumes.
- **Remove the tenant:** delete its StorageClasses and the workloads with its volumes first. Then delete the tenant
  release, while the operator runs:

  ```bash
  helm uninstall <TENANT_NAMESPACE> --namespace <TENANT_NAMESPACE> --wait
  ```

  The delete waits until every pod has cleaned up its node. Do not delete the whole namespace at once: the pods can
  lose their permissions before they have cleaned up, and the interfaces and the attachments in the realm stay.

  With the Makefile, `make uninstall-storageclass uninstall-tenant TENANT_NAMESPACE=<TENANT_NAMESPACE>` does this in
  the right order: it deletes the `PanfsTenant` (with `helm uninstall` when it has a Helm release), waits until it is
  gone, and only then deletes the namespace.

To keep the interfaces and the attachments when you remove a tenant, set `detachOnRemoval=false` first, and wait
until the DaemonSet has rolled out:
`kubectl -n <TENANT_NAMESPACE> rollout status daemonset/panfs-tenant-network-<TENANT_NAMESPACE>`.

## Uninstall the operator

Remove the resources first, **while the operator runs**: every `PanfsStorageClass`, then every `PanfsTenant`.
Both carry a finalizer, and only the operator can release it.

```bash
kubectl delete panfsstorageclasses --all --all-namespaces
kubectl delete panfstenants --all --all-namespaces --timeout=10m

helm uninstall csi-panfs --namespace csi-panfs --wait
kubectl delete crd panfstenants.panfs.vdura.com panfsstorageclasses.panfs.vdura.com
```

Helm does not remove resource definitions, so the last command is yours. If you uninstall the operator while a
`PanfsTenant` exists, the node pods lose the permission to change node labels, and the resources cannot be
deleted; see [A resource waits for its finalizer](#a-resource-waits-for-its-finalizer).

The operator is part of the driver release, so `helm uninstall` removes the driver too; see
[Remove the driver and the operator](Installation.md#remove-the-driver-and-the-operator).
`make uninstall-csi-driver` does the same. It deletes every `PanfsStorageClass` and `PanfsTenant` that is left,
and stops with a message when some are left but the operator does not run. It removes the driver and the operator with
`helm uninstall` when it has a Helm release, and with the static manifest otherwise, and then deletes both
resource definitions.

## PanfsTenant reference

### Segment types

The realm places the subnets of its tenants on one kind of network segment. PanAPI tells every node which kind
and which segment id when the node is attached. The kind is not configured in the cluster.

| Segment type | Tenant interface of a node                                 | What the node needs                                      |
|:-------------|:-----------------------------------------------------------|:---------------------------------------------------------|
| `vxlan`      | `vxlan<VNI>`, a tunnel over the underlay network           | UDP to the realm nodes on the tunnel port                |
| `vlan`       | `vlan<VLAN id>`, an 802.1Q interface on a parent interface | the switch ports of the node must carry that VLAN        |
| `none`       | none                                                       | not supported; the node stays `NotReady` with the reason |

On a VLAN segment the parent interface is the interface of the node that has its underlay address.
To use another one, set the operator value `vlanParentInterface` for all tenants, or `spec.vlanParentInterface` for one.
The operator cannot configure or check the switches.

The node pod marks the interface it creates with the alias `panfs-tenant-network`. It does not change or remove an
interface with the same name and without that alias; the node then stays `NotReady` with the reason.

> **Note:** VLAN segments are covered by unit tests and by a check of the interface commands on a node.
> They are not yet validated against a realm that uses VLAN segments.

### Fields

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsTenant
metadata:
  name: <TENANT_NAMESPACE>
  namespace: <TENANT_NAMESPACE>
spec:
  realmSecretName: <TENANT_NAMESPACE>-realm
  network:
    enabled: true
  nodeSelector:
    panfs.vdura.com/tenant: <TENANT_NAMESPACE>
```

| Field                      | Required | Default of the operator           | Meaning                                                                   |
|:---------------------------|:---------|:----------------------------------|:--------------------------------------------------------------------------|
| `spec.realmSecretName`     | yes      |                                   | Secret in the same namespace with the keys `api`, `token`, opt. `ca_cert` |
| `spec.network.enabled`     | no       | `false`                           | put the nodes of the tenant on the tenant network; `false`: no pods       |
| `spec.nodeSelector`        | no       | all nodes                         | labels that select the nodes of the tenant, with or without the network   |
| `spec.vlanParentInterface` | no       | value `vlanParentInterface`       | interface that carries the VLAN on a VLAN segment (up to 15 characters)   |
| `spec.interval`            | no       | value `interval` (`30s`)          | time between two checks on a node                                         |
| `spec.firewalldZone`       | no       | value `firewalldZone` (`trusted`) | firewalld zone of the tenant interface; `""` leaves firewalld alone       |
| `spec.detachOnRemoval`     | no       | value `detachOnRemoval` (`true`)  | remove the interface and detach the node when it leaves the tenant        |

The last four fields matter only with `spec.network.enabled`. The label `panfs.vdura.com/tenant-network` cannot be
in `spec.nodeSelector`: the node pods set it.

The tenant is the one the token belongs to; the tenant name is not written anywhere.
A namespace holds one `PanfsTenant`. With the tenant network, a tenant is also served by one `PanfsTenant`, and a node
may match the selector of one `PanfsTenant` only. For a conflict, the one that runs its node pods keeps the tenant;
without a running one, the oldest gets it. The check does not see a node whose labels change later, so keep the
labels of tenants apart.

### Status

| Field                    | Meaning                                                                                  |
|:-------------------------|:-----------------------------------------------------------------------------------------|
| `phase`                  | `Pending`, `Ready`, `Error` or `Removing`                                                |
| `message`                | why the phase is not `Ready`                                                             |
| `tenant`                 | the tenant the token belongs to                                                          |
| `topology`               | list of `key` and `value`: the node labels of the tenant; see [Topology](#topology)      |
| `daemonSet`              | the DaemonSet of the node pods; only with the tenant network                             |
| `desiredNodes`           | number of nodes that the selector matches                                                |
| `readyNodes`             | number of nodes where the tenant network works; without it, the number of selected nodes |
| `interface`              | the tenant interface on the nodes: `vxlan<id>` or `vlan<id>`                             |
| `nodes.<node>.state`     | `Ready` or `NotReady`                                                                    |
| `nodes.<node>.overlayIP` | address of the node on the tenant network                                                |
| `nodes.<node>.message`   | why the node is not ready, or that a ready node has no PanFS CSI node plugin             |
| `conditions`             | `CSIDriverReady`: `False` names the ready nodes that have no PanFS CSI node plugin       |

| Phase      | Meaning                                                                         |
|:-----------|:--------------------------------------------------------------------------------|
| `Pending`  | no node matches the selector, or some nodes are not ready yet                   |
| `Ready`    | the tenant network works on every selected node; without a network, see below   |
| `Error`    | the operator cannot serve the resource; the message says why                    |
| `Removing` | the resource is being deleted; the operator waits for the node pods to clean up |

Without the tenant network, the status lists the selected nodes in `nodes`, and the phase is `Ready` when at least one
node has the labels of the selector. With no matching node, the phase is `Pending` with the message
`no node has the label ...`. A selected node that lacks the CSI node plugin is reported by the condition
`CSIDriverReady`. Without a network and without a selector, the phase is `Ready` and there is no node list.

The node pods also write annotations on their node: `panfs.vdura.com/tenant-network-overlay-ip`,
`panfs.vdura.com/tenant-network-interface` and `panfs.vdura.com/tenant-network-message`.

### Events

An event is written when something changes, not on every check. Failures are events of the type `Error`;
[Troubleshooting](#troubleshooting) shows how to list them. `CSIDriverMissing` is a `Warning`.

| Event reason                                                    | Meaning                                                                     |
|:----------------------------------------------------------------|:----------------------------------------------------------------------------|
| `SecretFound`                                                   | the operator read the Secret and the tenant of its token                    |
| `DaemonSetCreated`, `DaemonSetUpdated`                          | the operator created or changed the DaemonSet of the node pods              |
| `Ready`, `Pending`, `Removing`                                  | the phase changed                                                           |
| `NodeAttached`                                                  | a node was attached to the subnet of the tenant                             |
| `InterfaceConfigured`, `FirewallZoneSet`                        | a pod created or corrected the tenant interface of its node                 |
| `NodeReady`, `NodeNotReady`                                     | the check of a node passed or failed                                        |
| `NodeStopped`                                                   | a pod stopped for a restart; interface and attachment stay                  |
| `NodeDetached`                                                  | a node left the tenant and was detached                                     |
| `NodeLabelRemoved`                                              | the operator removed a ready label that the pods left behind                |
| `NetworkStopped`                                                | `network.enabled` was turned off; the pods are gone and the nodes are clean |
| `CSIDriverMissing`, `CSIDriverFound`                            | see [mounts fail on some nodes](#phase-ready-but-mounts-fail-on-some-nodes) |
| `InvalidSpec`, `SecretNotFound`, `PanAPIError`                  | error: see [Phase `Error`](#phase-error)                                    |
| `TenantAlreadyServed`, `NodeSelectorOverlap`, `ReconcileFailed` | error: see [Phase `Error`](#phase-error)                                    |

## Troubleshooting

From a checkout of this repository, `make status` shows in one table which parts of the stack are deployed and
whether each is ready, followed by every `PanfsTenant` and `PanfsStorageClass`. It only reads the cluster.

Start with these commands. They answer most questions.

```bash
helm test csi-panfs --namespace csi-panfs --logs
kubectl -n csi-panfs logs deployment/panfs-tenant-operator --tail=50
kubectl get panfstenants,panfsstorageclasses --all-namespaces -o wide
kubectl -n <TENANT_NAMESPACE> describe panfstenant <NAME>
kubectl -n <TENANT_NAMESPACE> get pods -o wide
kubectl -n <TENANT_NAMESPACE> logs -l app=panfs-tenant-network-<NAME> --prefix --tail=30
kubectl -n <TENANT_NAMESPACE> get events --field-selector involvedObject.kind=PanfsTenant --sort-by=.lastTimestamp
kubectl -n <TENANT_NAMESPACE> get events --sort-by=.lastTimestamp
```

The node pods have the label `app=panfs-tenant-network-<NAME>`, the name of their DaemonSet.

Failures are events of the type `Error`, not `Warning`. To list them, use
`kubectl get events -A --field-selector type=Error`; the option `--types` does not accept `Error`.
The one `Warning` is `CSIDriverMissing`: the tenant network works, but the PanFS CSI driver is missing on some nodes.
Kubernetes keeps events for about one hour; the status always shows the current state.

```mermaid
flowchart TD
    A{"Phase of the<br/>PanfsTenant?"} -->|no status| B["The operator does not run:<br/>see the operator cases"]
    A -->|Error| C["Read the message and the Error events:<br/>Secret, PanAPI, conflict"]
    A -->|Pending| D{"Do the node pods run?"}
    D -->|no| E["Image pull, Pod Security,<br/>node selector matches no node"]
    D -->|"yes, not Ready"| F["Read the NodeNotReady events:<br/>director, interface, VLAN parent"]
    A -->|Removing| G["A node pod cannot finish:<br/>node down or unreachable"]
    A -->|Ready| I{"Condition<br/>CSIDriverReady?"}
    I -->|False| J["Selected nodes without the CSI node plugin:<br/>kmm.selector, node selector"]
    I -->|True| H["The network works. Volume problems:<br/>see the StorageClass Guide"]
```

### The install stops

| Message of the chart                                                        | Fix                                                          |
|:----------------------------------------------------------------------------|:-------------------------------------------------------------|
| `The PanFS Tenant operator is not installed in this cluster`                | install the driver chart, with `tenantOperator.enabled=true` |
| `Installation into the 'default' namespace is not permitted`                | pass `--namespace`                                           |
| `Namespace "<ns>" has the PanfsTenant "<name>" already`                     | use another namespace, or upgrade the release that owns it   |
| `The Secret "<name>", which the value existingSecret names, does not exist` | create the Secret with the keys `api` and `token`            |
| `The Secret "<name>" ... has no key "api"`                                  | add the keys `api` and `token` to the Secret                 |

### The operator pod does not start

```bash
kubectl -n csi-panfs describe pod -l app=panfs-tenant-operator
```

| Symptom in the pod events            | Cause                               | Fix                                               |
|:-------------------------------------|:------------------------------------|:--------------------------------------------------|
| `ErrImagePull` or `ImagePullBackOff` | wrong image name, or no pull secret | set `tenantOperator.image` and `imagePullSecrets` |
| `FailedCreate` with `forbidden`      | a cluster policy refuses the pod    | check the policies (no special level is needed)   |
| `CrashLoopBackOff`                   | the operator exits at start         | read the log with `--previous`                    |

### The operator does not process a resource

| Symptom                                                       | Cause                                    | Fix                                |
|:--------------------------------------------------------------|:-----------------------------------------|:-----------------------------------|
| health check: `the operator has not processed generation N`   | slow pass, missing permission, crash     | read the operator log, retry       |
| a resource has no status after 30 seconds                     | the operator does not run or cannot read | check the pod, then the log        |
| log: `cannot list the PanfsTenants` with `forbidden`          | the ClusterRole of the operator is gone  | install the driver chart again     |
| log: `cannot write an event ... unable to create new content` | the namespace is being deleted           | none: the operator still cleans up |

### Phase `Error`

The message in the status and the `Error` events name the cause:

| Event reason          | Cause                                                 | Fix                                                |
|:----------------------|:------------------------------------------------------|:---------------------------------------------------|
| `SecretNotFound`      | the Secret is missing, or has no key `api` or `token` | create or fix the Secret of `spec.realmSecretName` |
| `PanAPIError`         | PanAPI refused the token, or cannot be reached        | check address and token; see the certificate below |
| `TenantAlreadyServed` | another `PanfsTenant` has the tenant or namespace     | keep one per tenant and per namespace              |
| `NodeSelectorOverlap` | a selected node belongs to another `PanfsTenant`      | give each tenant its own nodes                     |
| `InvalidSpec`         | interval, interface name, zone or selector not valid  | fix the field the message names                    |
| `ReconcileFailed`     | any other error of the operator                       | read the message and the operator log              |

**The realm certificate cannot be verified.** The message ends with `Hint: the certificate of the realm cannot be
verified`. [Auth and TLS to PanAPI](./Troubleshooting.md#auth-and-tls-to-panapi) lists the causes and the fixes.
With the tenant chart, the value `realm.caCert` sets the Secret key `ca_cert`.

### Phase `Pending`: the node pods do not start

The message reads `waiting for the pods to start on N nodes`.

```bash
kubectl -n <TENANT_NAMESPACE> describe pod -l app=panfs-tenant-network-<NAME> | grep -A5 Events
```

| Symptom                                             | Cause                                  | Fix                   |
|:----------------------------------------------------|:---------------------------------------|:----------------------|
| `ErrImagePull`, `FailedToRetrieveImagePullSecret`   | no pull secret in the tenant namespace | copy it there         |
| `violates PodSecurity "baseline"` or `"restricted"` | the namespace refuses privileged pods  | label it `privileged` |
| `NODES` shows `0`                                   | no node has the label of the selector  | label the nodes       |

Without the tenant network the phase `Pending` has the message `no node has the label ...` for the same reason.

### Phase `Pending`: a node does not become ready

The `NodeNotReady` event names the node and the reason:

| Message (shortened)                                  | Cause                                     | Fix                                   |
|:-----------------------------------------------------|:------------------------------------------|:--------------------------------------|
| `no tenant director answers on vxlan<VNI>`           | no path to a director over the tenant net | check the underlay network, firewall  |
| `an interface <name> already exists on the node ...` | another tool owns that interface name     | remove it, or use another segment     |
| `VLAN parent interface "<name>" does not exist ...`  | wrong `spec.vlanParentInterface`          | fix it, or leave it empty             |
| `no interface of the node has the underlay address`  | the VLAN parent cannot be found           | set `spec.vlanParentInterface`        |
| `move <interface> to the firewalld zone <zone>`      | firewalld refused the zone                | fix `spec.firewalldZone`, or set `""` |
| `segment type "none" is not supported`               | the subnet has no VXLAN or VLAN segment   | move the subnet in the realm          |

On a VLAN segment the node pod cannot check the switches: when the VLAN does not reach a node, the interface is
built, but no director answers.

To look at the node itself:

```bash
ip -d link show vxlan<VNI>                 # or vlan<ID>: the tenant interface and its settings
ip addr show vxlan<VNI>                    # the overlay address of the node
firewall-cmd --get-zone-of-interface=vxlan<VNI>
ping -I vxlan<VNI> -c 3 <DIRECTOR_ADDRESS> # the mount address that the StorageClass uses
```

### Phase `Ready`, but mounts fail on some nodes

The condition `CSIDriverReady` is `False`, and a `CSIDriverMissing` warning names the nodes. They have the labels of
the tenant topology (the selector, and with the tenant network the ready label `panfs.vdura.com/tenant-network`),
so the pods of tenant volumes are scheduled there, but no PanFS CSI node plugin runs on them: the node has no label `node.kubernetes.io/csi-driver.panfs.ready=true`. Their mounts fail.
The phase stays `Ready`, because the tenant network itself works. `status.nodes` marks each such node.

```bash
kubectl -n <TENANT_NAMESPACE> get panfstenant <NAME> \
    -o jsonpath='{.status.conditions[?(@.type=="CSIDriverReady")].message}{"\n"}'
kubectl get nodes -L panfs.vdura.com/tenant-network,node.kubernetes.io/csi-driver.panfs.ready
```

The usual cause is a node with the tenant label outside `kmm.selector` of the driver chart, so KMM loads no PanFS
module there and no CSI node pod starts. Add the node to `kmm.selector`, or remove the tenant label from it.
See [Node labels](Troubleshooting.md#node-labels). If the node is in `kmm.selector`, look at the CSI node pod
of that node. Once the node plugin runs, the condition turns `True` and a `CSIDriverFound` event follows.

The check reads the label of the node plugin, so a node plugin that was killed without a shutdown can leave the label
in place: the check then misses that node.

### The nodes become `NotReady` after the tenant network was built

Calico moved the nodes to their tenant addresses, and the network between the nodes fails. Pin Calico to the node
address, as described in the [requirements](#requirements), and wait until `calico-node` is ready again.

### Phase `Removing` does not end

A node pod cannot confirm that it has cleaned up, usually because its node is powered off or unreachable. Bring the
node back, or delete its Node object when it is gone for good:

```bash
kubectl delete node <NODE_NAME>
```

### A resource waits for its finalizer

The operator removes the finalizer after it has cleaned up. If the operator does not run, start it again. If it is
gone for good, clean up by hand:

```bash
kubectl -n <NAMESPACE> delete daemonset panfs-tenant-network-<NAME> --cascade=foreground
kubectl -n <NAMESPACE> patch panfstenant <NAME> --type merge -p '{"metadata":{"finalizers":null}}'
kubectl delete clusterrolebinding <NAMESPACE>-panfs-tenant-network-<NAME>

kubectl delete storageclass <STORAGE_CLASS_NAME>
kubectl -n <NAMESPACE> patch panfsstorageclass <STORAGE_CLASS_NAME> --type merge -p '{"metadata":{"finalizers":null}}'
```

### The ready label stays on a node after the tenant is gone

The operator removes ready labels whose namespace has no `PanfsTenant` any more, in its next pass. If the operator
is not installed any more, remove the label by hand:

```bash
kubectl label node <NODE_NAME> panfs.vdura.com/tenant-network-
```

The tenant interface and the attachment in the realm stay in that case: remove the interface with
`ip link delete <INTERFACE>` on the node, and the attachment in the realm.

### More detail in the logs

```bash
helm upgrade csi-panfs charts/panfs-csi-driver --namespace csi-panfs \
    --reset-then-reuse-values --set tenantOperator.logLevel=5
```

The same value also sets the log level of the node pods of every tenant. The node pods also report on their node
as annotations; see [Status](#status).
