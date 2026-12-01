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
| [Tenant](./Tenant.md)                   | Set up the PanFS Tenant operator and the network of a tenant, and fix it              |
| [StorageClass](./StorageClass.md)       | Create a StorageClass with `PanfsStorageClass`, and fix it                            |
| [KMM](./KMM.md)                         | Load the PanFS kernel module on the nodes with Kernel Module Management               |
| [SELinux](./SELinux.md)                 | Run the driver on nodes with SELinux                                                  |
| [Troubleshooting](./Troubleshooting.md) | Find the cause of a problem, and collect data for VDURA Technical Support             |

## In short

- This guide shows how workloads use PanFS volumes. It is for anyone who deploys applications on the cluster.
- A workload asks for storage with a PersistentVolumeClaim (a "claim"). The PanFS CSI driver then creates
  a volume in the realm (dynamic provisioning), or uses a volume that already exists (static provisioning).
- [Claims and volumes](#claims-and-volumes) says what each field of a claim does, and when the data of a volume is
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
- With a tenant network, the network of the tenant is `Ready`. See the [Tenant Guide](Tenant.md).

The examples use the StorageClass name `csi-panfs-storage-class`. Install your StorageClass under that name, or
change `storageClassName` in your copy of the example. For example, with the StorageClass `<TENANT_NAMESPACE>-storage`:

```bash
sed 's/storageClassName: csi-panfs-storage-class/storageClassName: <TENANT_NAMESPACE>-storage/' \
    examples/k8s/dynamic-provisioning/single-pod.yaml | kubectl apply -n <APP_NAMESPACE> -f -
```

## Claims and volumes

> **Warning:** with the reclaim policy `Delete`, the default of a PanFS StorageClass, deleting a claim deletes its
> PanFS volume in the realm, with all the data on it. Deleting a namespace does the same for every claim in it.
> To keep the data, use the reclaim policy `Retain`; see [Keep the data of a volume](#keep-the-data-of-a-volume).

### The fields of a claim

| Field                        | What the PanFS driver does with it                                                                 |
|:-----------------------------|:---------------------------------------------------------------------------------------------------|
| `storageClassName`           | The PanFS StorageClass. It sets the tenant, the storage set, the layout and the reclaim policy     |
| `accessModes`                | All modes work; see [Access modes](#access-modes)                                                  |
| `resources.requests.storage` | The soft quota of the volume, and the size that Kubernetes shows                                   |
| `resources.limits.storage`   | The hard quota. Without a limit, the hard quota is the request: the volume holds no more than that |
| `volumeMode`                 | `Filesystem` only, the default. A claim with `Block` stays `Pending`                               |
| `dataSource`                 | Not supported: no clones and no snapshots. A claim with a data source stays `Pending`              |
| `volumeName`                 | Binds the claim to one PersistentVolume; see [Static volume](#static-volume)                       |

The PanFS volume in the realm has the name of the PersistentVolume, for example `pvc-1a2b3c4d-...`. That name is
`pvc-` and the UID of the claim; the claim name itself is not in the realm. To find the volume of a claim:

```bash
kubectl -n <APP_NAMESPACE> get pvc <CLAIM_NAME> -o jsonpath='{.spec.volumeName}'
```

### Access modes

| Access mode        | Meaning with PanFS                                                                      |
|:-------------------|:----------------------------------------------------------------------------------------|
| `ReadWriteMany`    | Pods on many nodes read and write the volume at the same time                           |
| `ReadWriteOnce`    | One node at a time, but any number of pods on that node                                 |
| `ReadWriteOncePod` | One pod in the whole cluster                                                            |
| `ReadOnlyMany`     | Pods on many nodes; set `readOnly: true` on the volume of the pod to mount it read-only |

The PanFS driver has no attach step, so `ReadWriteOnce` does not stop a second node from mounting the volume.
When exactly one pod may write, use `ReadWriteOncePod`.

### Change the size

Raise `resources.requests.storage` of the claim. The volume grows online: mounted pods see the new size, and no pod
restarts. The hard quota grows with it when it was smaller; a volume without a hard quota keeps none.
Kubernetes does not allow a smaller size. The StorageClass must allow expansion, which a PanFS StorageClass does by
default.

```bash
kubectl -n <APP_NAMESPACE> patch pvc <CLAIM_NAME> -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
```

### When the volume is deleted

The reclaim policy of the StorageClass is copied to each PersistentVolume when the volume is created. It decides
what happens when the claim is deleted:

| Reclaim policy     | Claim deleted                                                                                  |
|:-------------------|:-----------------------------------------------------------------------------------------------|
| `Delete` (default) | The driver deletes the PanFS volume and its data, then Kubernetes deletes the PersistentVolume |
| `Retain`           | The PanFS volume and its data stay; the PersistentVolume stays as `Released`                   |

These actions delete claims, and so the volumes of a `Delete` StorageClass:

- `kubectl delete pvc`, or `kubectl delete -f` on a file that holds the claim.
- `kubectl delete namespace` of the claims.
- `helm uninstall` of a chart that created the claims.
- A StatefulSet whose `persistentVolumeClaimRetentionPolicy` has `whenDeleted` or `whenScaled` set to `Delete`.
  By default a StatefulSet keeps its claims.

A claim that a pod still uses is deleted only after the pod is gone.

### Keep the data of a volume

For new volumes, create a StorageClass with `reclaimPolicy: Retain`; see the
[StorageClass guide](./StorageClass.md#with-a-tenant-network). The reclaim policy of an existing StorageClass cannot
change.

For an existing volume, change the policy on its PersistentVolume before the claim is deleted:

```bash
kubectl patch pv <PV_NAME> -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

A `Released` volume binds to no new claim until its old claim reference is removed. To use it again, remove the
reference, then create a claim with `volumeName: <PV_NAME>` and the same StorageClass:

```bash
kubectl patch pv <PV_NAME> --type json -p '[{"op":"remove","path":"/spec/claimRef"}]'
```

A retained volume still uses the quota of the tenant on its storage set. Delete it in the realm when its data is no
longer needed: deleting the PersistentVolume does not delete it.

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

`ReadWriteOnce` means one node, not one pod; see [Access modes](#access-modes).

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
another address.

With a tenant network, the pods must run on the nodes of the tenant. Add node affinity on the ready label of the
tenant to the PersistentVolume:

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
