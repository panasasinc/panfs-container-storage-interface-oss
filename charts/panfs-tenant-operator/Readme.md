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
This page is the reference: what the chart creates, security, and the fields of both resources.

How to install and use it:

- [Tenant Guide](../../docs/Tenant.md): install the operator, deploy a tenant network, troubleshoot.
- [StorageClass Guide](../../docs/StorageClass.md): create a StorageClass with a `PanfsStorageClass`.

```bash
helm upgrade --install panfs-tenant-operator ./ --namespace csi-panfs --wait
helm test panfs-tenant-operator --namespace csi-panfs --logs
```

The charts of this repository fit together like this:

| Chart                                                   | Installed       | What it creates                                     |
|:--------------------------------------------------------|:----------------|:----------------------------------------------------|
| [`panfs-csi-driver`](../panfs-csi-driver/Readme.md)     | once            | The PanFS CSI driver                                |
| `panfs-tenant-operator` (this chart)                    | once            | The operator and the two resource definitions       |
| [`panfs-tenant`](../panfs-tenant/Readme.md)             | once per tenant | The realm Secret and the `PanfsNetwork` of a tenant |
| [`panfs-storageclass`](../panfs-storageclass/Readme.md) | once per class  | One `PanfsStorageClass`                             |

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

## Segment types

The realm places the subnets of its tenants on one kind of network segment. PanAPI tells every node which kind
and which segment id when the node is attached. You do not configure the kind.

| Segment type | Tenant interface of a node                                 | What the node needs                                      |
|:-------------|:-----------------------------------------------------------|:---------------------------------------------------------|
| `vxlan`      | `vxlan<VNI>`, a tunnel over the underlay network           | UDP to the realm nodes on the tunnel port                |
| `vlan`       | `vlan<VLAN id>`, an 802.1Q interface on a parent interface | the switch ports of the node must carry that VLAN        |
| `none`       | none                                                       | not supported; the node stays `NotReady` with the reason |

On a VLAN segment the parent interface is the interface of the node that has its underlay address.
To use another one, set the value `vlanParentInterface` for all tenants, or `spec.vlanParentInterface` for one.
The operator cannot configure or check the switches.

The node pod marks the interface it creates with the alias `panfs-tenant-network`. It does not change or remove an
interface with the same name and without that alias; the node then stays `NotReady` with the reason.

> **Note:** VLAN segments are covered by unit tests and by a check of the interface commands on a node.
> They are not yet validated against a realm that uses VLAN segments.

## PanfsNetwork

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsNetwork
metadata:
  name: <TENANT_NAMESPACE>
  namespace: <TENANT_NAMESPACE>
spec:
  realmSecretName: <TENANT_NAMESPACE>
  nodeSelector:
    panfs.vdura.com/tenant: <TENANT_NAMESPACE>
```

### Fields

| Field                      | Required | Default of the operator           | Meaning                                                                   |
|:---------------------------|:---------|:----------------------------------|:--------------------------------------------------------------------------|
| `spec.realmSecretName`     | yes      |                                   | Secret in the same namespace with the keys `api`, `token`, opt. `ca_cert` |
| `spec.nodeSelector`        | no       | all nodes                         | labels that select the nodes of the tenant                                |
| `spec.vlanParentInterface` | no       | value `vlanParentInterface`       | interface that carries the VLAN on a VLAN segment (up to 15 characters)   |
| `spec.interval`            | no       | value `interval` (`30s`)          | time between two checks on a node                                         |
| `spec.firewalldZone`       | no       | value `firewalldZone` (`trusted`) | firewalld zone of the tenant interface; `""` leaves firewalld alone       |
| `spec.detachOnRemoval`     | no       | value `detachOnRemoval` (`true`)  | remove the interface and detach the node when it leaves the tenant        |

The tenant is the one the token belongs to; you do not write the tenant name anywhere.
A namespace holds one `PanfsNetwork`, a tenant is served by one `PanfsNetwork`, and a node may match the selector
of one `PanfsNetwork` only. For a conflict, the one that runs its node pods keeps the tenant; without a running one,
the oldest gets it. The check does not see a node whose labels change later, so keep the labels of tenants apart.

### Status

| Field                    | Meaning                                                                                    |
|:-------------------------|:-------------------------------------------------------------------------------------------|
| `phase`                  | `Pending`, `Ready`, `Error` or `Removing`                                                  |
| `message`                | why the phase is not `Ready`                                                               |
| `tenant`                 | the tenant the token belongs to                                                            |
| `managedTopology`        | the ready label: key `panfs.vdura.com/tenant-network`, value the namespace of the resource |
| `daemonSet`              | the DaemonSet of the node pods                                                             |
| `desiredNodes`           | number of nodes that the selector matches                                                  |
| `readyNodes`             | number of nodes where the tenant network works                                             |
| `interface`              | the tenant interface on the nodes: `vxlan<id>` or `vlan<id>`                               |
| `nodes.<node>.state`     | `Ready` or `NotReady`                                                                      |
| `nodes.<node>.overlayIP` | address of the node on the tenant network                                                  |
| `nodes.<node>.message`   | why the node is not ready, or that a ready node has no PanFS CSI node plugin               |
| `conditions`             | `CSIDriverReady`: `False` names the ready nodes that have no PanFS CSI node plugin         |

| Phase      | Meaning                                                                         |
|:-----------|:--------------------------------------------------------------------------------|
| `Pending`  | no node matches the selector, or some nodes are not ready yet                   |
| `Ready`    | the tenant network works on every selected node                                 |
| `Error`    | the operator cannot serve the resource; the message says why                    |
| `Removing` | the resource is being deleted; the operator waits for the node pods to clean up |

The node pods also write annotations on their node: `panfs.vdura.com/tenant-network-overlay-ip`,
`panfs.vdura.com/tenant-network-interface` and `panfs.vdura.com/tenant-network-message`.

### Events

An event is written when something changes, not on every check. A failure is an event of the type `Error`,
which Kubernetes does not know as a standard type: select it with `--field-selector type=Error`, not `--types`.
`CSIDriverMissing` is a `Warning`: the tenant network works, but the PanFS CSI driver is missing on some of its nodes.

| Event reason                                   | Meaning                                                               |
|:-----------------------------------------------|:----------------------------------------------------------------------|
| `SecretFound`                                  | the operator read the Secret and the tenant of its token              |
| `DaemonSetCreated`, `DaemonSetUpdated`         | the operator created or changed the DaemonSet of the node pods        |
| `Ready`, `Pending`, `Removing`                 | the phase changed                                                     |
| `NodeAttached`                                 | a node was attached to the subnet of the tenant                       |
| `InterfaceConfigured`, `FirewallZoneSet`       | a pod created or corrected the tenant interface of its node           |
| `NodeReady`, `NodeNotReady`                    | the check of a node passed or failed                                  |
| `NodeStopped`                                  | a pod stopped for a restart; interface and attachment stay            |
| `NodeDetached`                                 | a node left the tenant and was detached                               |
| `NodeLabelRemoved`                             | the operator removed a ready label that the pods left behind          |
| `CSIDriverMissing`                             | warning: a ready node has no PanFS CSI node plugin; mounts fail there |
| `CSIDriverFound`                               | every ready node has the PanFS CSI node plugin again                  |
| `InvalidSpec`, `SecretNotFound`, `PanAPIError` | error: the operator cannot serve the resource                         |
| `TenantAlreadyServed`, `NodeSelectorOverlap`   | error: another `PanfsNetwork` has the tenant, the namespace or a node |
| `ReconcileFailed`                              | error: any other failure of the operator                              |

What each error means and how to fix it is in the [Tenant Guide](../../docs/Tenant.md).

## PanfsStorageClass

How to create and change one is in the [StorageClass Guide](../../docs/StorageClass.md).

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsStorageClass
metadata:
  name: <TENANT_NAMESPACE>-storage
  namespace: <TENANT_NAMESPACE>
```

### Fields

Every field is optional in a namespace with a `PanfsNetwork`, and `spec` itself can be left out.

| Field                       | Default   | Changeable | Meaning                                                                   |
|:----------------------------|:----------|:-----------|:--------------------------------------------------------------------------|
| `spec.realmSecretName`      |           | no         | Secret in the same namespace, for a realm without a tenant network        |
| `spec.parameters`           | none      | no         | PanFS parameters of new volumes, for example `panfs.csi.vdura.com/layout` |
| `spec.reclaimPolicy`        | `Delete`  | no         | `Delete` or `Retain`                                                      |
| `spec.volumeBindingMode`    | see below | no         | `Immediate` or `WaitForFirstConsumer`                                     |
| `spec.allowVolumeExpansion` | `true`    | yes        | whether a volume can be expanded                                          |
| `spec.mountOptions`         | none      | yes        | mount options of the volumes                                              |
| `spec.default`              | `false`   | yes        | whether the StorageClass is the default one of the cluster                |

The parameters are listed in the [StorageClass chart](../panfs-storageclass/Readme.md). They reach the StorageClass
unchanged. Parameters that start with `csi.storage.k8s.io/` are set by the operator and refused in the resource.
A change of a field that is not changeable, or of the Secret that the `PanfsNetwork` names, gives the phase `Error`
and leaves the StorageClass as it is.

The namespace of the resource decides where the Secret and the nodes come from:

| The namespace has | `spec.realmSecretName` | Result                                                             |
|:------------------|:-----------------------|:-------------------------------------------------------------------|
| a `PanfsNetwork`  | not set                | the Secret and the nodes of the `PanfsNetwork`                     |
| a `PanfsNetwork`  | set                    | refused: the volumes would not be bound to the nodes of the tenant |
| no `PanfsNetwork` | set                    | that Secret; the volumes are not bound to nodes                    |
| no `PanfsNetwork` | not set                | `Error` until a `PanfsNetwork` exists or the field is set          |

What the operator fills in:

| In the StorageClass                                        | Comes from                                                     |
|:-----------------------------------------------------------|:---------------------------------------------------------------|
| `provisioner`                                              | always `com.vdura.csi.panfs`                                   |
| `csi.storage.k8s.io/*-secret-name` and `-secret-namespace` | the Secret of the `PanfsNetwork`, or `spec.realmSecretName`    |
| `allowedTopologies`                                        | `status.managedTopology` of the `PanfsNetwork`                 |
| `volumeBindingMode`                                        | `Immediate` with a `PanfsNetwork`, else `WaitForFirstConsumer` |

**Volume binding mode.** With a tenant network the mode is always `Immediate`, and `WaitForFirstConsumer` is
refused: the provisioner compares `allowedTopologies` with the labels that the CSI node plugin reported, and the
ready label is not one of them, so no volume would be created. A StorageClass that you write yourself with
`allowedTopologies` on the ready label needs `Immediate` too; with `WaitForFirstConsumer` the claim shows the event
`error generating accessibility requirements`.

**The name is unique in the cluster.** A StorageClass has no namespace. When two resources in two namespaces have one
name, the one whose StorageClass is created first keeps it. The operator never takes over a StorageClass that it
did not create.

**The ServiceAccount of the CSI controller.** The `RoleBinding` names `<namespace of the driver>-controller`, the name
that the driver chart gives it. For a driver installed in another way, set `csiDriverNamespace` and
`csiControllerServiceAccount`.

**Deleting.** The operator deletes the StorageClass. While a volume of it exists, the `Role` and the `RoleBinding`
`panfs-storage-class-<NAME>` stay, because the CSI controller reads the Secret to expand and to delete a volume.

### Status

| Phase     | Meaning                                                                                                  |
|:----------|:---------------------------------------------------------------------------------------------------------|
| `Ready`   | the StorageClass is in place                                                                             |
| `Pending` | the `PanfsNetwork` is not ready yet; the StorageClass is created when it is                              |
| `Error`   | the message says what is wrong: a missing `PanfsNetwork` or Secret, a name that is taken, a refused edit |

`status.storageClass` names the StorageClass, and `status.panfsNetwork` the `PanfsNetwork` that the operator found.
A StorageClass that exists stays when its `PanfsNetwork` is not ready for a while.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| checkDriver | bool | `true` | Stop the install when the PanFS CSI driver is not installed: the CSIDriver object `com.vdura.csi.panfs` is missing. Set it to `false` to install the operator before the driver. |
| csiControllerServiceAccount | string | `""` | ServiceAccount of the CSI controller in that namespace. Leave it empty to use the name that the driver chart gives it: `<namespace of the driver>-controller`, for example `csi-panfs-controller`. |
| csiDriverNamespace | string | `""` | Namespace of the PanFS CSI driver: the CSI controller in that namespace gets the permission to read the realm Secret of a StorageClass. Leave it empty to read the namespace from the CSIDriver object `com.vdura.csi.panfs`, where the driver chart writes it. |
| detachOnRemoval | bool | `true` | Default for what a node pod does when its node leaves the tenant: the label `panfs.vdura.com/tenant` is removed from the node, or the PanfsNetwork is deleted. With `true`, the pod removes the tenant interface and detaches the node from the subnet in the realm. With `false`, both stay. A restart or an upgrade of the pods never detaches a node. |
| firewalldZone | string | `"trusted"` | Default firewalld zone that the tenant interface is moved to on nodes that run firewalld. The realm opens connections to the PanFS client, and the default zone usually drops them. Set it to an empty string to leave firewalld alone. |
| image | string | `...` | Image of the PanFS Tenant operator. The operator and the pods it creates on the nodes of a tenant network use the same image. |
| imagePullSecrets | list | `[]` | List of image pull secrets for private registries. Each Secret must exist in the namespace of the operator and in the namespace of every PanfsNetwork, because the operator creates the node pods there. |
| interval | string | `"30s"` | Default time between two checks of the tenant network on a node |
| labels | object | `{}` | Labels for the operator Deployment and its pod |
| logLevel | int | `2` | Log verbosity (klog level) of the operator and of the node pods |
| nodePriorityClassName | string | `""` | Priority class of the node pods |
| pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| resources | object | `{}` | Resource requests and limits of the operator container |
| resync | string | `"15s"` | Time between two passes of the operator over the PanfsNetwork and the PanfsStorageClass resources |
| test.enabled | bool | `true` | Create the ServiceAccount and the read-only permissions of the test pod with the release. The pod runs the operator image with `--check`. With `false`, `helm test` has no test. |
| test.timeout | string | `"120s"` | How long the check waits for the operator to be available and to process every resource |
| vlanParentInterface | string | `""` | Only for a realm that places subnets on VLAN segments: default name of the interface of the nodes that carries the VLAN. An empty value means the interface with the underlay address of the node. |
