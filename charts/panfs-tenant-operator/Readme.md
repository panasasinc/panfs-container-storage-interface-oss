<!--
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
-->

# panfs-tenant-operator

PanFS Tenant Operator Chart

![Version: 2.0.0](https://img.shields.io/badge/Version-2.0.0-informational?style=flat-square) ![AppVersion: 2.0.0](https://img.shields.io/badge/AppVersion-2.0.0-informational?style=flat-square)

## In short

This chart installs the PanFS Tenant operator: one pod per cluster, next to the PanFS CSI driver.
The operator serves two resources of the API group `panfs.vdura.com/v1alpha1`:
`PanfsNetwork` puts nodes on the network of a PanFS tenant, and `PanfsStorageClass` creates a StorageClass.
This page is the reference of the chart: what it creates, how to install, upgrade and remove it, security,
and its values.

How to install and use it:

- [Tenant Guide](../../docs/Tenant.md): install the operator, deploy a tenant network, troubleshoot.
  The fields, the status and the events of `PanfsNetwork` are in the
  [PanfsNetwork reference](../../docs/Tenant.md#panfsnetwork-reference).
- [StorageClass Guide](../../docs/StorageClass.md): create a StorageClass with a `PanfsStorageClass`.
  The fields and the status of `PanfsStorageClass` are in the
  [PanfsStorageClass reference](../../docs/StorageClass.md#panfsstorageclass-reference).
- [Helm charts](../Readme.md): what each of the four charts installs, and in which order.

A cluster whose nodes reach the realm without a tenant network uses only `PanfsStorageClass` with
`spec.realmSecretName`. It installs the whole operator; the tenant network part then has nothing to do.

> **Note:** Installation into the `default` namespace is not permitted. Pass `--namespace <namespace>`.

## Resources created by the chart

| Object                                 | Name                                  | Purpose                                                     |
|:---------------------------------------|:--------------------------------------|:------------------------------------------------------------|
| `CustomResourceDefinition`             | `panfsnetworks.panfs.vdura.com`       | the `PanfsNetwork` resource (short name `pnet`)             |
| `CustomResourceDefinition`             | `panfsstorageclasses.panfs.vdura.com` | the `PanfsStorageClass` resource (short name `psc`)         |
| `Deployment`                           | `<release>`                           | the operator, one pod                                       |
| `ServiceAccount`                       | `<release>`                           | the identity of the operator                                |
| `ClusterRole` and `ClusterRoleBinding` | `<namespace>-<release>`               | the permissions of the operator                             |
| `ClusterRole`                          | `<namespace>-<release>-node`          | the permissions of the node pods: read and label a node     |
| test `Pod`, ServiceAccount and roles   | `<release>-test`                      | the `helm test` health check; off with `test.enabled=false` |

Helm installs a `CustomResourceDefinition` only on the first install. It never upgrades or removes one:
after an upgrade of the chart, run `kubectl apply --server-side -f crds/`.

## Resources created by the operator

For every `PanfsNetwork`, in the namespace of the resource:

- A `DaemonSet` named `panfs-tenant-network-<NAME>` that runs the node pods. It rolls out one node at a time.
- A `ServiceAccount`, a `Role` and a `RoleBinding` for these pods. The pods read their own DaemonSet when they stop,
  to tell a removal from a restart.
- A `ClusterRoleBinding` named `<NAMESPACE>-panfs-tenant-network-<NAME>` that binds the node `ClusterRole` to
  that ServiceAccount.

The operator does not create the Secret.

For every `PanfsStorageClass`:

- A `StorageClass` with the name of the resource.
- A `Role` and a `RoleBinding` named `panfs-storage-class-<NAME>` in the namespace of the resource:
  the CSI controller may read the one Secret that the StorageClass names.

## Install

Install the chart in the namespace of the driver, after the driver. From the root of the repository:

```bash
helm upgrade --install panfs-tenant-operator charts/panfs-tenant-operator \
  --namespace csi-panfs --wait
```

Check that the operator runs and that the resource definitions exist:

```bash
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator
kubectl get crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com
```

## Upgrade

Run the install command again with the new chart. Helm does not upgrade the resource definitions, so apply them:

```bash
kubectl apply --server-side -f charts/panfs-tenant-operator/crds/
```

When the image changes, the operator also updates the DaemonSet of every `PanfsNetwork`; the node pods restart
one node at a time.

## Uninstall

Delete every `PanfsStorageClass` and `PanfsNetwork` first, **while the operator runs**: only the operator can
release their finalizers. Helm does not delete the resource definitions, so delete them yourself:

```bash
kubectl delete panfsstorageclasses --all --all-namespaces
kubectl delete panfsnetworks --all --all-namespaces --timeout=10m

helm uninstall panfs-tenant-operator --namespace csi-panfs --wait
kubectl delete crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com
```

## Security

Treat the operator and the node pods as trusted, cluster-wide components. Who may create a `PanfsNetwork`
in a namespace gets its effect on the selected nodes. One ServiceAccount holds the permissions for both resources.

- **The node pods are equal to root on their node.** The container is not marked privileged, and it drops all
  capabilities except `NET_ADMIN` and `NET_RAW`. But it uses the host network, it runs as root, and it reaches
  the system D-Bus of the node to set the firewalld zone; root on that bus can ask systemd to run commands.
  This is why the namespace of a `PanfsNetwork` needs the Pod Security level `privileged`.
- **The node pods can change any node.** Their ServiceAccount may read and patch every node of the cluster,
  because Kubernetes cannot limit this permission to one node or to one label. Who may create pods in the
  namespace of a `PanfsNetwork` can run a pod with that ServiceAccount, so give that right only to node admins.
- **The operator reads Secrets in every namespace.** Its `ClusterRole` allows `get` on Secrets in the whole
  cluster, because a resource can be in any namespace. It cannot list Secrets, and it reads only the Secrets that
  the resources name. For a `PanfsStorageClass` it only checks that the Secret exists; it needs the permission
  because Kubernetes lets it grant the CSI controller only a permission that it holds itself.
- **A `PanfsStorageClass` opens one Secret to the CSI controller** and creates a StorageClass for the whole
  cluster. Give the right to create one like the right to create a StorageClass.
- **The operator can change any node.** Its `ClusterRole` allows `list` and `patch` on nodes. It uses the patch
  only to remove the ready label and the annotations of the node pods that a deleted `PanfsNetwork` left behind.
- **The operator creates workloads in every namespace.** It may create DaemonSets, ServiceAccounts, Roles and
  RoleBindings wherever a `PanfsNetwork` is, and create and delete ClusterRoleBindings and StorageClasses.
- **The firewalld zone `trusted` opens the node to the tenant network.** Every port of the node is then reachable
  from the tenant subnet. Use another zone with `firewalldZone` to narrow this.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| checkDriver | bool | `true` | Stop the install when the PanFS CSI driver is not installed: the CSIDriver object `com.vdura.csi.panfs` is missing. Set it to `false` to install the operator before the driver. |
| csiControllerServiceAccount | string | `""` | ServiceAccount of the CSI controller in that namespace. Leave it empty to use the name that the driver chart gives it: `<namespace of the driver>-controller`, for example `csi-panfs-controller`. |
| csiDriverNamespace | string | `""` | Namespace of the PanFS CSI driver. Empty means the namespace written on the CSIDriver object `com.vdura.csi.panfs`. |
| detachOnRemoval | bool | `true` | Default for what a node pod does when its node leaves the tenant: the node no longer matches the PanfsNetwork `nodeSelector`, or the node or the PanfsNetwork is deleted. With `true`, the pod removes the tenant interface and detaches the node from the subnet; with `false`, both stay. A restart or an upgrade never detaches a node. |
| firewalldZone | string | `"trusted"` | Default firewalld zone that the tenant interface is moved to on nodes that run firewalld. The realm opens connections to the PanFS client, and the default zone usually drops them. Set it to an empty string to leave firewalld alone. |
| image | string | `...` | Image of the PanFS Tenant operator. The node pods it creates and the test pod use the same image. |
| imagePullSecrets | list | `[]` | List of image pull secrets for private registries. Each Secret must exist in the namespace of the operator and in the namespace of every PanfsNetwork, because the operator creates the node pods there. |
| interval | string | `"30s"` | Default time between two checks of the tenant network on a node. At least `1s`. |
| labels | object | `{}` | Labels for the operator Deployment and its pod |
| logLevel | int | `2` | Log verbosity (klog level) of the operator and of the node pods |
| nodePriorityClassName | string | `""` | Priority class of the node pods |
| pullPolicy | string | `"IfNotPresent"` | Image pull policy of the operator, of the node pods it creates, and of the test pod. |
| resources | object | `{}` | Resource requests and limits of the operator container |
| resync | string | `"15s"` | Time between two passes of the operator over the PanfsNetwork and the PanfsStorageClass resources. At least `1s`. |
| test.enabled | bool | `true` | Create the ServiceAccount and the read-only permissions of the test pod with the release. The pod runs the operator image with `--check`. With `false`, `helm test` has no test. |
| test.timeout | string | `"120s"` | How long the check waits for the operator to be available and to process every resource |
| vlanParentInterface | string | `""` | Only for a realm that places subnets on VLAN segments: default name of the interface of the nodes that carries the VLAN. An empty value means the interface with the underlay address of the node. |
