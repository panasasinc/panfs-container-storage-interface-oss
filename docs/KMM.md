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

# Kernel Module Management (KMM)

## In short

A node mounts PanFS volumes with the PanFS kernel module, part of the DFC (the PanFS kernel client).
[Kernel Module Management](https://kmm.sigs.k8s.io/) (KMM) is a Kubernetes operator that loads kernel modules on
nodes. The driver chart creates a KMM `Module` named `panfs`. KMM picks the DFC image that matches the kernel of
each node, loads the module and labels the node. The CSI node pod runs only on labelled nodes.
You need KMM on every cluster that uses the chart with `kmm.enabled=true`, the default.

```mermaid
flowchart LR
    M["Module panfs (KMM)"] --> I["DFC image per kernel: panfs-kmm:KERNEL-DFC_VERSION"]
    I --> L["panfs module loaded on the node"]
    L --> N["Node label kmm.node.kubernetes.io/csi-panfs.panfs.ready"]
    N --> P["csi-panfs-node pod starts"]
```

## Install cert-manager and KMM

KMM needs cert-manager. Install both once per cluster, before the driver:

```bash
helm repo add jetstack https://charts.jetstack.io --force-update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace --version v1.18.2 --set crds.enabled=true --wait
kubectl apply -k https://github.com/kubernetes-sigs/kernel-module-management/config/default
```

Then install the driver as [Installation](./Installation.md) shows. Set the DFC values below.

## Chart values

These values of the `panfs-csi-driver` chart control the module. The chart reference lists all values.

| Value                   | Default                                          | Meaning                                                                          |
|-------------------------|--------------------------------------------------|----------------------------------------------------------------------------------|
| `dfc.version`           | `<DFC_RELEASE_VERSION>`                          | DFC release. Set it; it is part of every DFC image tag                           |
| `dfc.privateRegistry`   | `<PANFS_DFC_KMM_PRIVATE_REGISTRY>`               | Registry path of the DFC images. Set it                                          |
| `imagePullSecrets`      | `[]`                                             | Pull Secret for that registry. KMM takes one Secret                              |
| `kmm.enabled`           | `true`                                           | Create the `Module`. With `false`, load the module yourself                      |
| `kmm.selector`          | `node-role.kubernetes.io/worker: ""`             | Nodes that get the module                                                        |
| `kmm.kernelMappings`    | one entry: `regexp: '^.*.x86_64$'`               | Kernel of the node to DFC image `panfs-kmm:${KERNEL_FULL_VERSION}-<dfc.version>` |
| `kmm.nodeReadyLabel`    | `kmm.node.kubernetes.io/<NAMESPACE>.panfs.ready` | Label that KMM sets; the node pods select it                                     |
| `kmm.pullPolicy`        | `Always`                                         | Pull policy of the DFC image of KMM                                              |
| `kmm.encryptionSupport` | `false`                                          | Also load `libwolfssl`. PanAPI does not support volume encryption                |

The DFC registry must hold an image for the exact kernel of every node in `kmm.selector`.
With `kmm.enabled=false`, the node pods run on the nodes of `nodeServer.selector` instead,
and the `panfs` module must already be loaded there.

## Check

```bash
kubectl -n kmm-operator-system get pods
kubectl -n csi-panfs get module panfs -o custom-columns=\
NODES:.status.moduleLoader.nodesMatchingSelectorNumber,\
LOADED:.status.moduleLoader.availableNumber,\
DESIRED:.status.moduleLoader.desiredNumber
kubectl get nodes -l kmm.node.kubernetes.io/csi-panfs.panfs.ready   # nodes with the module loaded
```

`LOADED` must equal `NODES`. Every node of `kmm.selector` must have the label.
The label has an empty value, so filter with `-l`: a column from `-L` stays blank.

## Remove

`helm uninstall` of the driver deletes the `Module`, and KMM unloads the module. To remove KMM and cert-manager,
follow the [KMM documentation](https://kmm.sigs.k8s.io/documentation/install/) and the
[cert-manager documentation](https://cert-manager.io/docs/installation/).

## Troubleshooting

| Symptom                                       | Cause                                                      | Fix                                                                                           |
|-----------------------------------------------|------------------------------------------------------------|-----------------------------------------------------------------------------------------------|
| `no matches for kind "Module"` at install     | KMM is not installed                                       | Install cert-manager and KMM first                                                            |
| The KMM pod of a node has `ImagePullBackOff`  | No DFC image for the kernel of the node, or no pull Secret | Check `dfc.*`, `imagePullSecrets` and the node kernel                                         |
| `LOADED` is lower than `NODES`                | The module does not load on some nodes                     | Read `kubectl -n csi-panfs describe module panfs`                                             |
| A worker has no label and no node pod         | The node is outside `kmm.selector`                         | Label the node, or change `kmm.selector`; see [Node labels](./Troubleshooting.md#node-labels) |
| KMM starts no pod on a node of `kmm.selector` | No `kmm.kernelMappings` entry matches the kernel           | Add a mapping for that kernel                                                                 |

Read the module state and the kernel log of a node:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,KERNEL:.status.nodeInfo.kernelVersion
kubectl debug node/<NODE_NAME> -it --image=busybox -- chroot /host sh -c 'lsmod | grep panfs; dmesg | grep -i panfs | tail -50'
```

More causes are in [Troubleshooting](./Troubleshooting.md) and the
[KMM troubleshooting guide](https://kmm.sigs.k8s.io/documentation/troubleshooting/).
