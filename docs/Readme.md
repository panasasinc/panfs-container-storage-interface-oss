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

# PanFS CSI Driver: Usage Guide

This page shows how workloads use PanFS volumes. The other documents of this folder:

| Document                                | Read it to                                                                            |
|:----------------------------------------|:--------------------------------------------------------------------------------------|
| [Overview](./Overview.md)               | Understand the architecture: components, flows, network, permissions                  |
| [Installation](./Installation.md)       | Install the driver with Helm, the Makefile or kubectl, from an empty cluster to a pod |
| [Claims and volumes](./Volumes.md)      | Know what each field of a claim does, and when a volume and its data are deleted      |
| [Tenant](./Tenant.md)                   | Check the PanFS Tenant operator, set up the network of a tenant, and fix it           |
| [StorageClass](./StorageClass.md)       | Create a StorageClass with `PanfsStorageClass`, and fix it                            |
| [Single tenant](./SingleTenantMode.md)  | Use single-tenant mode: the driver on a realm without multi-tenancy                   |
| [KMM](./KMM.md)                         | Load the PanFS kernel module on the nodes with Kernel Module Management               |
| [SELinux](./SELinux.md)                 | Run the driver on nodes with SELinux                                                  |
| [Troubleshooting](./Troubleshooting.md) | Find the cause of a problem, and collect data for VDURA Technical Support             |

## In short

- This guide shows how workloads use PanFS volumes. It is for anyone who deploys applications on the cluster.
- A workload asks for storage with a PersistentVolumeClaim (a "claim"). The PanFS CSI driver then creates
  a volume in the realm (dynamic provisioning), or uses a volume that already exists (static provisioning).
- [Claims and volumes](./Volumes.md) says what each field of a claim does, and when the data of a volume is
  deleted: with the default reclaim policy, deleting the claim deletes the volume and its data.
- Each scenario below links to a ready example under `examples/k8s/`.

```mermaid
flowchart LR
    W["Pod, Deployment or StatefulSet"] -->|uses| PVC["PersistentVolumeClaim"]
    PVC -->|"dynamic: storageClassName"| SC["PanFS StorageClass"]
    SC -->|"driver creates"| PV["PersistentVolume"]
    PVC -->|"static: volumeName"| PV
    PV -->|"mounted from"| VOL["PanFS volume in the realm"]
```

## Before you start

- The PanFS CSI driver is installed. See [Installation](Installation.md).
- A PanFS StorageClass exists. See the [StorageClass Guide](StorageClass.md).
- The `PanfsTenant` of the tenant is `Ready`, with or without a tenant network. See the [Tenant Guide](Tenant.md).

The examples use the StorageClass name `csi-panfs-storage-class`. Install your StorageClass under that name, or
change `storageClassName` in your copy of the example. For example, with the StorageClass `<TENANT_NAMESPACE>-storage`:

```bash
sed 's/storageClassName: csi-panfs-storage-class/storageClassName: <TENANT_NAMESPACE>-storage/' \
    examples/k8s/dynamic-provisioning/single-pod.yaml | kubectl apply -n <APP_NAMESPACE> -f -
```

## Scenarios

| Scenario              | Example file                                                                                                         | Claim                             | Access mode     |
|:----------------------|:---------------------------------------------------------------------------------------------------------------------|:----------------------------------|:----------------|
| Shared volume (RWX)   | [`dynamic-provisioning/deployment-with-rwx.yaml`](../examples/k8s/dynamic-provisioning/deployment-with-rwx.yaml)     | `csi-pvc-rwx`, 5Gi                | `ReadWriteMany` |
| One-node volume (RWO) | [`dynamic-provisioning/deployment-with-rwo.yaml`](../examples/k8s/dynamic-provisioning/deployment-with-rwo.yaml)     | `csi-pvc-rwo`, 5Gi                | `ReadWriteOnce` |
| Single pod            | [`dynamic-provisioning/single-pod.yaml`](../examples/k8s/dynamic-provisioning/single-pod.yaml)                       | `csi-pvc-single-pod`, 5Gi         | `ReadWriteOnce` |
| StatefulSet           | [`dynamic-provisioning/stateful-set.yaml`](../examples/k8s/dynamic-provisioning/stateful-set.yaml)                   | one per pod, 10Gi                 | `ReadWriteOnce` |
| Static volume         | [`static-provisioning/pod-with-static-volume.yaml`](../examples/k8s/static-provisioning/pod-with-static-volume.yaml) | `panfs-static-volume-claim`, 10Gi | `ReadWriteOnce` |

More examples are in the same folders: several volumes in one pod or one StatefulSet, a directory inside a static
volume, and pod security settings under `examples/k8s/security/`.

Deploy any example and check it the same way:

```bash
kubectl apply -n <APP_NAMESPACE> -f examples/k8s/<EXAMPLE_FILE>
kubectl -n <APP_NAMESPACE> get pvc,pod
```

The claim must be `Bound` and the pods `Running`.

### Shared volume (RWX)

[`deployment-with-rwx.yaml`](../examples/k8s/dynamic-provisioning/deployment-with-rwx.yaml) runs 5 pods of the
Deployment `sample-deployment-with-rwx`, each on another node, so it needs 5 nodes. All pods mount one volume at `/data`.
The part that matters is the claim:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: csi-pvc-rwx
spec:
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 5Gi
  storageClassName: csi-panfs-storage-class
```

Use it for data that many pods read and write at the same time.

### One-node volume (RWO)

[`deployment-with-rwo.yaml`](../examples/k8s/dynamic-provisioning/deployment-with-rwo.yaml) runs 2 pods of the
Deployment `sample-deployment-with-rwo` with the claim `csi-pvc-rwo` in `ReadWriteOnce` mode.

`ReadWriteOnce` means one node, not one pod; see [Access modes](./Volumes.md#access-modes).

### Single pod

[`single-pod.yaml`](../examples/k8s/dynamic-provisioning/single-pod.yaml) runs the pod `single-pod`, which mounts
the claim `csi-pvc-single-pod` at `/data-1`. It is the quickest test of a new StorageClass.

### StatefulSet

[`stateful-set.yaml`](../examples/k8s/dynamic-provisioning/stateful-set.yaml) runs 3 pods of `sample-statefulset`.
Each pod gets its own claim from a template, mounted at `/data`:

```yaml
  volumeClaimTemplates:
    - metadata:
        name: csi-volume-sts-10gb
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 10Gi
        storageClassName: csi-panfs-storage-class
```

Kubernetes names the claims `csi-volume-sts-10gb-sample-statefulset-0`, `-1` and `-2`.
They stay when the StatefulSet is deleted.

### Static volume

Static provisioning uses a PanFS volume that already exists in the realm, in the tenant of the PanAPI token.
You write the PersistentVolume yourself, and the claim names it with `volumeName` and `storageClassName: ""`.
[`pod-with-static-volume.yaml`](../examples/k8s/static-provisioning/pod-with-static-volume.yaml) mounts the volume
`/static-volume` in the pod `app`. Replace the Secret name and namespace in the file with your own Secret.
The PersistentVolume:

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: panfs-static-volume-pv
spec:
  capacity:
    storage: 10Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  csi:
    driver: com.vdura.csi.panfs
    volumeHandle: "/static-volume"
    nodePublishSecretRef:
      name: <SECRET_NAME>
      namespace: <SECRET_NAMESPACE>
    controllerExpandSecretRef:
      name: <SECRET_NAME>
      namespace: <SECRET_NAMESPACE>
```

The fields of the `csi` section:

| Field                                           | Value                                                                                                     |
|:------------------------------------------------|:----------------------------------------------------------------------------------------------------------|
| `driver`                                        | `com.vdura.csi.panfs`                                                                                     |
| `volumeHandle`                                  | the volume name (`/static-volume`) or a path inside it (`/static-volume/dir1`); not the numeric volume id |
| `nodePublishSecretRef`                          | a Secret with the keys `api` and `token`, for example the Secret of the tenant                            |
| `controllerExpandSecretRef`                     | the same Secret; needed only to expand the volume                                                         |
| `volumeAttributes."panfs.csi.vdura.com/rmlist"` | optional mount address, for example `"192.0.2.10"`                                                        |

A static volume gets no mount address from the CSI controller. Without the `rmlist` attribute, the node mounts from
the host of the PanAPI address in the Secret. Set the attribute when the realm serves the tenant's volumes from
another address. It holds one address, or several separated by `;`: the node mounts from the first one.

When the tenant binds its volumes to nodes, the pods must run on the nodes of the tenant. Add node affinity on the
labels of `status.topology` of the `PanfsTenant` to the PersistentVolume, for example, with a tenant network, on the
ready label:

```yaml
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - key: panfs.vdura.com/tenant-network
              operator: In
              values: ["<TENANT_NAMESPACE>"]
```

With `Retain`, deleting the claim and the PersistentVolume does not delete the volume in the realm.

## Troubleshooting

Start with `kubectl -n <APP_NAMESPACE> describe pvc,pod`. The events point to one of these sections:

| Symptom                                                                        | Go to                                                              |
|:-------------------------------------------------------------------------------|:-------------------------------------------------------------------|
| The claim stays `Pending`                                                      | [Claim stays Pending](./Troubleshooting.md#claim-stays-pending)    |
| The pod stays `Pending` with `volume node affinity conflict`                   | [The pod does not start](./StorageClass.md#the-pod-does-not-start) |
| The pod stays `ContainerCreating`, or `Permission denied` inside the container | [Pod mount fails](./Troubleshooting.md#pod-mount-fails)            |

A static volume that does not mount usually has a wrong `volumeHandle` (use the volume name, not its id), or a
Secret reference that the node cannot use.
