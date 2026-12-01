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

# PanFS CSI Driver: Claims and Volumes

## In short

- A workload gets a PanFS volume through a PersistentVolumeClaim (a "claim"). This page says what each field of a
  claim does with PanFS, how to change the size of a volume, and when the volume and its data are deleted.
- The [Usage guide](./Readme.md) has ready examples of claims for each kind of workload.

> **Warning:** with the reclaim policy `Delete`, the default of a PanFS StorageClass, deleting a claim deletes its
> PanFS volume in the realm, with all the data on it. Deleting a namespace does the same for every claim in it.
> To keep the data, use the reclaim policy `Retain`; see [Keep the data of a volume](#keep-the-data-of-a-volume).

## The fields of a claim

| Field                        | What the PanFS driver does with it                                                                 |
|:-----------------------------|:---------------------------------------------------------------------------------------------------|
| `storageClassName`           | The PanFS StorageClass. It sets the tenant, the storage set, the layout and the reclaim policy     |
| `accessModes`                | All modes work; see [Access modes](#access-modes)                                                  |
| `resources.requests.storage` | The soft quota of the volume, and the size that Kubernetes shows                                   |
| `resources.limits.storage`   | The hard quota. Without a limit, the hard quota is the request: the volume holds no more than that |
| `volumeMode`                 | `Filesystem` only, the default. A claim with `Block` stays `Pending`                               |
| `dataSource`                 | Not supported: no clones and no snapshots. A claim with a data source stays `Pending`              |
| `volumeName`                 | Binds the claim to one PersistentVolume; see [Static volume](./Readme.md#static-volume)            |

The PanFS volume in the realm has the name of the PersistentVolume, for example `pvc-1a2b3c4d-...`. That name is
`pvc-` and the UID of the claim; the claim name itself is not in the realm. To find the volume of a claim:

```bash
kubectl -n <APP_NAMESPACE> get pvc <CLAIM_NAME> -o jsonpath='{.spec.volumeName}'
```

## Access modes

| CSI supports | Access mode        | Meaning with PanFS                                                                                          |
|:-------------|:-------------------|:------------------------------------------------------------------------------------------------------------|
| +            | `ReadWriteMany`    | Pods on many nodes read and write                                                                           |
| -            | `ReadWriteOnce`    | With `attachRequired: false` it behaves as `ReadWriteMany`. Setting it to `true` is not currently supported |
| +            | `ReadWriteOncePod` | One pod in the whole cluster reads and writes; Kubernetes enforces it                                       |
| -            | `ReadOnlyMany`     | The volume mounts read-write, so it behaves as `ReadWriteMany`, unless the pod sets `readOnly: true`        |

"CSI supports": `+` means the limit of the mode holds with this driver. `-` means the driver accepts claims with
the mode, but does not hold its limit.

`ReadWriteOnce`: Kubernetes keeps a volume on one node only through the attach step. A disk is attached to one
machine, and Kubernetes refuses to attach it to a second one. The PanFS CSIDriver has `attachRequired: false` and
the driver has no attach step, so that check never runs: a Deployment with 2 replicas and one `ReadWriteOnce` claim
can run its pods on two nodes, and both pods write to the volume. With `attachRequired: true`, Kubernetes would
refuse the second node with `Multi-Attach error`, but a pod would then wait several minutes to move away from a
failed node.

`attachRequired` is not a setting of the driver. The driver chart and the manifests in `deploy/k8s` write
`attachRequired: false` into the CSIDriver object, no chart value changes it, and Kubernetes does not allow changing
it on an existing CSIDriver object. `true` also tells Kubernetes that the driver implements the attach step
(`ControllerPublishVolume`), which this driver does not. So `attachRequired: true` needs new work in the driver,
not only a changed field.

When exactly one pod may write, use `ReadWriteOncePod`.

`ReadOnlyMany`: the node plugin mounts a volume read-only only when the pod asks for it. Set `readOnly: true` on the
volume of each pod that must not write:

```yaml
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: <CLAIM_NAME>
            readOnly: true
```

## Change the size

Raise `resources.requests.storage` of the claim. The volume grows online: mounted pods see the new size, and no pod
restarts. The hard quota grows with it when it was smaller; a volume without a hard quota keeps none.
Kubernetes does not allow a smaller size. The StorageClass must allow expansion, which a PanFS StorageClass does by
default.

```bash
kubectl -n <APP_NAMESPACE> patch pvc <CLAIM_NAME> -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
```

## When the volume is deleted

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

## Keep the data of a volume

For new volumes, create a StorageClass with `reclaimPolicy: Retain`; see the
[StorageClass guide](./StorageClass.md#with-a-tenant-network). The reclaim policy of an existing StorageClass cannot
change.

For an existing volume, change the policy on its PersistentVolume before the claim is deleted:

```bash
kubectl patch pv <PV_NAME> -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

The same for every volume of one StorageClass, for example before a namespace or a release is deleted:

```bash
kubectl get pv -o jsonpath='{range .items[?(@.spec.storageClassName=="<STORAGE_CLASS_NAME>")]}{.metadata.name}{"\n"}{end}' |
  xargs -r -I{} kubectl patch pv {} -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

After the claim is deleted it is too late: with `Delete`, the driver has already deleted the volume in the realm.

A `Released` volume binds to no new claim until its old claim reference is removed. To use it again, remove the
reference, then create a claim with `volumeName: <PV_NAME>` and the same StorageClass:

```bash
kubectl patch pv <PV_NAME> --type json -p '[{"op":"remove","path":"/spec/claimRef"}]'
```

A retained volume still uses the quota of the tenant on its storage set until it is deleted.

## Delete a retained volume

Deleting the PersistentVolume of a retained volume does not delete the volume in the realm. There are two ways to
delete it.

For a volume that the driver created from a claim, switch its PersistentVolume back to `Delete` once the claim is
gone. Kubernetes then reclaims the `Released` volume: the driver deletes the volume in the realm, with the token of
the realm Secret named on the PersistentVolume, and Kubernetes deletes the PersistentVolume. The driver and that
Secret must still exist.

```bash
kubectl -n <APP_NAMESPACE> delete pvc <CLAIM_NAME>   # if the claim still exists
kubectl patch pv <PV_NAME> -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
```

For a static volume, or when the driver or the realm Secret is gone, delete the PersistentVolume, then ask the realm
administrator to delete the volume with `panctl` or in the realm UI. The volume name in the realm is the name of the
PersistentVolume for a volume that the driver created, and the `volumeHandle` for a static volume.

```bash
kubectl delete pv <PV_NAME>
```
