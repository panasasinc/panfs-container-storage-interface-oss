# PanFS CSI Driver Helm Chart

A Helm chart for deploying the VDURA PanFS CSI driver, the PanFS Tenant operator and the KMM module

![Version: 2.0.0](https://img.shields.io/badge/Version-2.0.0-informational?style=flat-square) ![AppVersion: 2.0.0](https://img.shields.io/badge/AppVersion-2.0.0-informational?style=flat-square)

## In short

This chart installs the PanFS CSI driver: the controller that creates volumes through PanAPI, the node plugin that
mounts them, and the KMM `Module` that loads the PanFS kernel module on the nodes.
It also installs the PanFS Tenant operator and the resource definitions (CRDs) `PanfsNetwork` and `PanfsStorageClass`.
Set `tenantOperator.enabled=false` to leave the operator out.
Install the chart once per cluster, in the namespace `csi-panfs`.
[Installation](../../docs/Installation.md) shows the full install, from an empty cluster to a pod with a PanFS volume.

## What the chart creates

| Object                                         | Name                                                               | Purpose                                                              |
|------------------------------------------------|--------------------------------------------------------------------|----------------------------------------------------------------------|
| Deployment                                     | `csi-panfs-controller`                                             | Creates, expands and deletes volumes through PanAPI                  |
| PodDisruptionBudget                            | `csi-panfs-controller-pdb`                                         | Keeps one controller during node drains                              |
| DaemonSet                                      | `csi-panfs-node`                                                   | Mounts volumes on each node with the DFC (PanFS kernel client)       |
| CSIDriver                                      | `com.vdura.csi.panfs`                                              | Registers the driver with Kubernetes                                 |
| Module (KMM), when `kmm.enabled`               | `panfs`                                                            | Loads the PanFS kernel module, see [KMM](../../docs/KMM.md)          |
| ServiceAccounts, ClusterRoles, Roles, bindings | `csi-panfs-...`                                                    | Permissions of the controller and the node plugin                    |
| Deployment, when `tenantOperator.enabled`      | `panfs-tenant-operator`                                            | PanFS Tenant operator: serves `PanfsNetwork` and `PanfsStorageClass` |
| CRDs, from `crds/`                             | `panfsnetworks`, `panfsstorageclasses`                             | Resource definitions of the operator, group `panfs.vdura.com`        |
| ServiceAccount, ClusterRoles, bindings         | `panfs-tenant-operator`, `<namespace>-tenant-operator`, `...-node` | Permissions of the operator and its node pods                        |

The chart creates no StorageClass and no Secret with realm credentials. The PanFS Tenant operator makes the
StorageClasses, and the tenant chart makes the Secret.
See the [Tenant Guide](../../docs/Tenant.md) and the [StorageClass Guide](../../docs/StorageClass.md).

## Prerequisites

- Kubernetes 1.30.1 or later, Helm 4.
- cert-manager and KMM in the cluster, when `kmm.enabled` is `true` (the default). See [KMM](../../docs/KMM.md).
- Access to the registry with the DFC images, and a pull Secret for it in the namespace.
- The node pods are privileged. If the cluster enforces Pod Security Standards, the namespace must allow
  privileged pods.

## Install

Create the namespace and the pull Secret of the DFC images first,
as in [Installation 2.1](../../docs/Installation.md#21-create-the-namespace-and-the-pull-secret).
Then, from the root of the repository:

```bash
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set dfc.version=<DFC_VERSION> \
  --set dfc.privateRegistry=<DFC_REGISTRY> \
  --set "imagePullSecrets[0]=<PULL_SECRET_NAME>"
```

`dfc.version` and `dfc.privateRegistry` have no usable default: set them. To see the manifests before the install,
run `helm template` with the same options.

### Without KMM

With `kmm.enabled=false`, the chart creates no KMM `Module`, and the cluster needs neither cert-manager nor KMM.
You then load the PanFS kernel module yourself: it must be loaded on every node that runs a node pod before the
pod starts. Without it, the node pod still starts, but mounts on that node fail. Check a node with
`lsmod | grep panfs`.

The node pods then run on the nodes of `nodeServer.selector`, by default the nodes with the label
`node-role.kubernetes.io/worker`. They still run in the `panfs-dfc` image, so keep the DFC values and the pull Secret.

```bash
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set kmm.enabled=false \
  --set dfc.version=<DFC_VERSION> \
  --set dfc.privateRegistry=<DFC_REGISTRY> \
  --set "imagePullSecrets[0]=<PULL_SECRET_NAME>"
```

To run the node pods on other nodes, replace the selector in a values file. Set the default key to `null`,
or Helm keeps it next to yours:

```yaml
# values-without-kmm.yaml
kmm:
  enabled: false
nodeServer:
  selector:
    node-role.kubernetes.io/worker: null
    <LABEL_KEY>: "<LABEL_VALUE>"
```

Without Helm, use the manifest
[`template-csi-panfs-without-kmm.yaml`](../../deploy/k8s/csi-driver/template-csi-panfs-without-kmm.yaml).

## Check

```bash
kubectl -n csi-panfs get module panfs                 # with KMM
kubectl -n csi-panfs get pods -l product=com.vdura.csi.panfs -o wide
kubectl get csidriver com.vdura.csi.panfs
helm test csi-panfs --namespace csi-panfs --logs      # health check of the operator
```

There must be one `csi-panfs-node` pod on every node that mounts PanFS volumes.
If one is missing, see [Troubleshooting](../../docs/Troubleshooting.md).

## Upgrade

Run the install command again with the new chart and the same values. Upgrade the three charts together:
they have the same version as the driver.

Helm installs the CRDs in `crds/` once. It never upgrades or deletes them. After an upgrade, apply them again:
`kubectl apply --server-side -f charts/panfs-csi-driver/crds/`.

## Uninstall

Delete the workloads, the StorageClasses and the tenant networks first,
in the order of [Installation](../../docs/Installation.md#uninstall). Then:

```bash
helm uninstall csi-panfs --namespace csi-panfs --wait
kubectl label nodes --all node.kubernetes.io/csi-driver.panfs.ready-
```

Delete every `PanfsStorageClass` and `PanfsNetwork` object before `helm uninstall`, while the operator still runs.
The operator removes the StorageClasses and the tenant networks of these objects. Helm keeps the two CRDs,
so delete them at the end:

```bash
kubectl delete crd panfsstorageclasses.panfs.vdura.com panfsnetworks.panfs.vdura.com
```

## Values

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| controllerServer.affinity | object | `{...}` | Affinity rules of the controller pods. The default spreads the pods over different nodes when possible. |
| controllerServer.attacher.image | string | `"registry.k8s.io/sig-storage/csi-attacher:v4.13.0"` | Image of the csi-attacher sidecar. |
| controllerServer.attacher.logLevel | int | `2` | Log verbosity (`--v`) of the csi-attacher sidecar. 2 logs each operation; 5 also logs each gRPC call and lease renewal. |
| controllerServer.attacher.pullPolicy | string | `"IfNotPresent"` | Image pull policy of the csi-attacher sidecar. |
| controllerServer.attacher.resources | object | `{...}` | Resource requests and limits of the csi-attacher sidecar. |
| controllerServer.attacher.timeout | string | `"60s"` | Timeout of one csi-attacher call to the driver. |
| controllerServer.podDisruptionBudget | object | `{"minAvailable":1}` | PodDisruptionBudget of the controller pods. |
| controllerServer.podDisruptionBudget.minAvailable | int | `1` | Number of controller pods that must stay available during a voluntary disruption. Keep it lower than `replicaCount`, or node drains are blocked. |
| controllerServer.priorityClassName | string | `"system-cluster-critical"` | Priority class of the controller pods. |
| controllerServer.provisioner.image | string | `"registry.k8s.io/sig-storage/csi-provisioner:v5.3.0"` | Image of the csi-provisioner sidecar. |
| controllerServer.provisioner.logLevel | int | `2` | Log verbosity (`--v`) of the csi-provisioner sidecar. 2 logs each operation; 5 also logs each gRPC call and lease renewal. |
| controllerServer.provisioner.pullPolicy | string | `"IfNotPresent"` | Image pull policy of the csi-provisioner sidecar. |
| controllerServer.provisioner.resources | object | `{...}` | Resource requests and limits of the csi-provisioner sidecar. |
| controllerServer.provisioner.retryIntervalStart | string | `"5s"` | First wait time before the csi-provisioner sidecar retries a failed operation. The wait grows after each failure. |
| controllerServer.provisioner.timeout | string | `"60s"` | Timeout of one csi-provisioner call to the driver. |
| controllerServer.provisioner.workerThreads | int | `5` | Number of volumes the csi-provisioner sidecar handles in parallel. |
| controllerServer.replicaCount | int | `3` | Number of controller pods. With more than one, the sidecars use leader election. |
| controllerServer.resizer.image | string | `"registry.k8s.io/sig-storage/csi-resizer:v1.14.0"` | Image of the csi-resizer sidecar. |
| controllerServer.resizer.logLevel | int | `2` | Log verbosity (`--v`) of the csi-resizer sidecar. 2 logs each operation; 5 also logs each gRPC call and lease renewal. |
| controllerServer.resizer.pullPolicy | string | `"IfNotPresent"` | Image pull policy of the csi-resizer sidecar. |
| controllerServer.resizer.resources | object | `{...}` | Resource requests and limits of the csi-resizer sidecar. |
| controllerServer.resizer.timeout | string | `"60s"` | Timeout of one csi-resizer call to the driver. |
| controllerServer.strategy | object | `{...}` | Update strategy of the controller Deployment: `RollingUpdate` or `Recreate`. The chart writes `rollingUpdate` only for `RollingUpdate`. |
| controllerServer.tolerations | list | `[]` | Tolerations of the controller pods. Empty by default. |
| csi.image | string | `...` | Image of the PanFS CSI plugin. The controller pods run it; the node pods copy the plugin binary from it and run the binary in the DFC image. |
| csi.logLevel | int | `2` | Log verbosity (`--v`) of the PanFS CSI plugin, in the controller pods and the node pods. 2 logs each volume operation and its result; 4 also logs the capability and probe calls; 5 also logs each PanAPI request and the mount command, for debugging. |
| csi.pullPolicy | string | `"Always"` | Image pull policy of the PanFS CSI plugin image, in the controller pods and the node pods. |
| csi.requiresRepublish | bool | `false` | Set `requiresRepublish` on the CSIDriver object: the kubelet then calls NodePublishVolume periodically for published volumes. |
| csi.resources | object | `{...}` | Resource requests and limits of the PanFS CSI plugin container, in the controller pods and the node pods. |
| csi.seLinuxMount | bool | `true` | Set `seLinuxMount` on the CSIDriver object: the kubelet mounts volumes with the SELinux label of the pod. |
| dfc.privateRegistry | string | `"<PANFS_DFC_KMM_PRIVATE_REGISTRY>"` | Registry that holds the DFC images (`panfs-dfc` and `panfs-kmm`). It must be set. |
| dfc.pullPolicy | string | `"Always"` | Image pull policy of the `panfs-dfc` image, which runs the node plugin. |
| dfc.version | string | `"<DFC_RELEASE_VERSION>"` | DFC (PanFS client) release that matches the realm. It is the tag of `panfs-dfc` and the tag suffix of `panfs-kmm`. It must be set: the placeholder default gives an image that cannot be pulled. |
| imagePullSecrets | list | `[]` | Names of image pull secrets in the release namespace, for the controller, the node pods and the operator. The KMM Module takes one Secret: it uses the first name. The tenant node pods do not use them: see `tenantOperator.nodeImagePullSecrets`. |
| kmm.enabled | bool | `true` | Create the KMM Module that loads the PanFS kernel module. When `true`, the node pods run only on nodes with `kmm.nodeReadyLabel`, and `nodeServer.selector` is not used. |
| kmm.encryptionSupport | bool | `false` | Also load the `libwolfssl` kernel module with the PanFS module. It does not make new volumes encrypted: the driver has no encryption setting. |
| kmm.kernelMappings | list | `[...]` | DFC images per kernel version. KMM picks the entry whose `regexp` matches the node kernel. |
| kmm.nodeReadyLabel | object | `{name: kmm.node.kubernetes.io/<release namespace>.panfs.ready, value: ""}` | Node label (`name`, `value`) that KMM sets after it loads the PanFS kernel module. When `kmm.enabled` is `true`, the node pods run only on nodes with this label. |
| kmm.pullPolicy | string | `"Always"` | Image pull policy of the KMM module image. |
| kmm.selector | object | `{"node-role.kubernetes.io/worker":""}` | Node selector of the KMM module: the nodes on which KMM loads the PanFS kernel module. |
| labels | object | `{}` | Extra labels for the resources of the chart: the CSI driver and the PanFS Tenant operator. |
| nodeServer.driverRegistrar.image | string | `"registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.18.0"` | Image of the node-driver-registrar sidecar. |
| nodeServer.driverRegistrar.logLevel | int | `2` | Log verbosity (`--v`) of the node-driver-registrar sidecar. 2 logs the registration; 5 also logs each gRPC call. |
| nodeServer.driverRegistrar.pullPolicy | string | `"IfNotPresent"` | Image pull policy of the node-driver-registrar sidecar. |
| nodeServer.driverRegistrar.resources | object | `{...}` | Resource requests and limits of the node-driver-registrar sidecar. |
| nodeServer.driverRegistrar.timeout | string | `"60s"` | Timeout of one node-driver-registrar call to the driver. |
| nodeServer.priorityClassName | string | `"system-cluster-critical"` | Priority class of the node pods. |
| nodeServer.selector | object | `{"node-role.kubernetes.io/worker":""}` | Node selector of the node pods. Used only when `kmm.enabled` is `false`; otherwise `kmm.nodeReadyLabel` selects the nodes. |
| nodeServer.tolerations | list | `[...]` | Tolerations of the node pods. The default tolerates every taint. |
| nodeServer.updateStrategy | object | `{...}` | Update strategy of the node DaemonSet. |
| nodeServer.updateStrategy.rollingUpdate.maxUnavailable | string | `"100%"` | Node pods that may be unavailable during an update. |
| nodeServer.updateStrategy.type | string | `"RollingUpdate"` | Update strategy type of the node DaemonSet: `RollingUpdate` or `OnDelete`. |
| seLinux | bool | `true` | Mount `/sys/fs/selinux` and `/etc/selinux` of the host into the node plugin container, for nodes with SELinux. Both directories must exist on every node. Set it to `false` on nodes without SELinux. |
| tenantOperator.detachOnRemoval | bool | `true` | Default for what a node pod does when its node leaves the tenant: the node no longer matches the PanfsNetwork `nodeSelector`, or the node or the PanfsNetwork is deleted. With `true`, the pod removes the tenant interface and detaches the node from the subnet; with `false`, both stay. A restart or an upgrade never detaches a node. |
| tenantOperator.enabled | bool | `true` | Install the PanFS Tenant operator. With `false`, nothing makes a StorageClass from a PanfsStorageClass. |
| tenantOperator.firewalldZone | string | `"trusted"` | Default firewalld zone that the tenant interface is moved to on nodes that run firewalld. The realm opens connections to the PanFS client, and the default zone usually drops them. Set it to an empty string to leave firewalld alone. |
| tenantOperator.image | string | `...` | Image of the PanFS Tenant operator. The node pods it creates and the test pod use the same image. |
| tenantOperator.interval | string | `"30s"` | Default time between two checks of the tenant network on a node. At least `1s`. |
| tenantOperator.logLevel | int | `2` | Log verbosity (klog level) of the operator and of the node pods |
| tenantOperator.nodeImagePullSecrets | list | `[]` | Names of image pull secrets for the node pods that the operator creates, only when `tenantOperator.image` is in a private registry. The node pods run in the namespace of each PanfsNetwork, so each Secret must exist there. |
| tenantOperator.nodePriorityClassName | string | `""` | Priority class of the node pods |
| tenantOperator.pullPolicy | string | `"IfNotPresent"` | Image pull policy of the operator, of the node pods it creates, and of the test pod. |
| tenantOperator.resources | object | `{}` | Resource requests and limits of the operator container |
| tenantOperator.resync | string | `"15s"` | Time between two passes of the operator over the PanfsNetwork and the PanfsStorageClass resources. At least `1s`. |
| tenantOperator.test.enabled | bool | `true` | Create the ServiceAccount and the read-only permissions of the test pod with the release. The pod runs the operator image with `--check`. With `false`, `helm test` has no test. |
| tenantOperator.test.timeout | string | `"120s"` | How long the check waits for the operator to be available and to process every resource |
| tenantOperator.vlanParentInterface | string | `""` | Only for a realm that places subnets on VLAN segments: default name of the interface of the nodes that carries the VLAN. An empty value means the interface with the underlay address of the node. |

## Sidecar images

| Compatible with CSI Version                                                                  | Container Image                                                                                                          | [Min K8s Version](https://kubernetes-csi.github.io/docs/kubernetes-compatibility.html#minimum-version) | [Recommended K8s Version](https://kubernetes-csi.github.io/docs/kubernetes-compatibility.html#recommended-version) |
|----------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------|
| [CSI Spec v1.9.0](https://github.com/container-storage-interface/spec/releases/tag/v1.9.0)   | [registry.k8s.io/sig-storage/csi-provisioner:v5.3.0](https://github.com/kubernetes-csi/external-provisioner)             | 1.20                                                                                                   | 1.31                                                                                                               |
| [CSI Spec v1.10.0](https://github.com/container-storage-interface/spec/releases/tag/v1.10.0) | [registry.k8s.io/sig-storage/csi-resizer:v1.14.0](https://github.com/kubernetes-csi/external-resizer)                    | 1.16                                                                                                   | 1.32                                                                                                               |
| [CSI Spec v1.5.0](https://github.com/container-storage-interface/spec/releases/tag/v1.5.0)   | [registry.k8s.io/sig-storage/csi-attacher:v4.13.0](https://github.com/kubernetes-csi/external-attacher)                  | 1.17                                                                                                   | 1.36                                                                                                               |
| [CSI Spec v1.5.0](https://github.com/container-storage-interface/spec/releases/tag/v1.5.0)   | [registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.18.0](https://github.com/kubernetes-csi/node-driver-registrar) | 1.13                                                                                                   | 1.23.10                                                                                                            |

The version data comes from the upstream [Kubernetes CSI documentation](https://kubernetes-csi.github.io/docs/kubernetes-compatibility.html).
