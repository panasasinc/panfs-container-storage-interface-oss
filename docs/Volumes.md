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
> To keep the data, use the reclaim policy `Retain`; see [Delete or keep a volume](#delete-or-keep-a-volume).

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

## Delete or keep a volume

### How deletion works

Each PersistentVolume has a reclaim policy. It is copied from the StorageClass when the volume is created, and it
decides what happens to the PanFS volume when its claim is deleted:

| Reclaim policy     | When the claim is deleted                                                                      |
|:-------------------|:-----------------------------------------------------------------------------------------------|
| `Delete` (default) | The driver deletes the PanFS volume and its data, then Kubernetes deletes the PersistentVolume |
| `Retain`           | The PanFS volume and its data stay. The PersistentVolume stays with the status `Released`      |

A claim is deleted by any of these actions:

- `kubectl delete pvc`, or `kubectl delete -f` on a file that holds the claim.
- `kubectl delete namespace` of the claim.
- `helm uninstall` of a chart that created the claim.
- A StatefulSet whose `persistentVolumeClaimRetentionPolicy` has `whenDeleted` or `whenScaled` set to `Delete`.
  By default a StatefulSet keeps its claims.

A claim that a pod still uses is deleted only after the pod is gone. Once a claim with the policy `Delete` is
deleted, its data cannot be recovered.

The life of a PersistentVolume, with the number of the scenario behind each step:

```mermaid
stateDiagram-v2
    state "Bound - a claim uses the volume" as Bound
    state "Released - no claim, the data stays" as Released
    state "Available - free for a new claim" as Available
    state "Deleted - the volume and its data are gone" as Deleted
    state "Only in the realm - no PersistentVolume, the data stays" as RealmOnly

    [*] --> Bound: claim created, the policy comes from the StorageClass (4)
    Bound --> Deleted: claim deleted with the policy Delete (1)
    Bound --> Released: claim deleted with the policy Retain (2, 3)
    Released --> Available: claim reference removed (5)
    Available --> Bound: a new claim names the volume (5)
    Released --> Deleted: policy switched to Delete (6)
    Released --> RealmOnly: PersistentVolume deleted (7)
    RealmOnly --> Deleted: the realm administrator deletes the volume (7)
    Deleted --> [*]
```

These two commands find the PersistentVolume of a claim and its reclaim policy; the scenarios below use them:

```bash
PV_NAME=$(kubectl -n <APP_NAMESPACE> get pvc <CLAIM_NAME> -o jsonpath='{.spec.volumeName}')
kubectl get pv "${PV_NAME}" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}{"\n"}'
```

### Choose a scenario

| Situation                                                                         | Scenario                                                         |
|:----------------------------------------------------------------------------------|:-----------------------------------------------------------------|
| The volume and its data are no longer needed, and the policy is `Delete`          | [1](#scenario-1-delete-a-volume-and-its-data)                    |
| The claim must go, but the data must stay                                         | [2](#scenario-2-keep-the-data-of-one-volume)                     |
| A namespace or a release with many claims will be deleted, and the data must stay | [3](#scenario-3-keep-the-data-of-every-volume-of-a-storageclass) |
| New volumes must be kept by default                                               | [4](#scenario-4-create-volumes-that-are-kept-by-default)         |
| A retained volume must be used again                                              | [5](#scenario-5-use-a-retained-volume-again)                     |
| A retained volume and its data are no longer needed                               | [6](#scenario-6-delete-a-retained-volume)                        |
| A static volume, or a volume whose driver or realm Secret is gone, must go        | [7](#scenario-7-delete-a-volume-in-the-realm)                    |

### Scenario 1: Delete a volume and its data

For a volume with the policy `Delete`. The data is lost.

1. Check that the policy is `Delete` (see [How deletion works](#how-deletion-works)).
2. Stop the pods that use the claim, then delete the claim:

   ```bash
   kubectl -n <APP_NAMESPACE> delete pvc <CLAIM_NAME>
   ```

3. Check: the PersistentVolume is gone, and so is the volume in the realm.

   ```bash
   kubectl get pv "${PV_NAME}"   # Error from server (NotFound)
   ```

### Scenario 2: Keep the data of one volume

For a volume with the policy `Delete` whose claim must be deleted, while the data must stay. Do it before the claim
is deleted: afterwards it is too late.

1. Switch the PersistentVolume to `Retain`:

   ```bash
   kubectl patch pv "${PV_NAME}" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
   ```

2. Delete the claim:

   ```bash
   kubectl -n <APP_NAMESPACE> delete pvc <CLAIM_NAME>
   ```

3. Check: the PersistentVolume has the status `Released`, and the volume and its data stay in the realm.

   ```bash
   kubectl get pv "${PV_NAME}"   # STATUS Released
   ```

The volume still uses the quota of the tenant. [Scenario 5](#scenario-5-use-a-retained-volume-again) uses it again;
[scenario 6](#scenario-6-delete-a-retained-volume) deletes it.

### Scenario 3: Keep the data of every volume of a StorageClass

For many claims that will be deleted together, for example by `kubectl delete namespace` or `helm uninstall`.

1. Switch every PersistentVolume of the StorageClass to `Retain`:

   ```bash
   kubectl get pv -o jsonpath='{range .items[?(@.spec.storageClassName=="<STORAGE_CLASS_NAME>")]}{.metadata.name}{"\n"}{end}' |
     xargs -r -I{} kubectl patch pv {} -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
   ```

2. Check: every PersistentVolume of the StorageClass shows `Retain`.

   ```bash
   kubectl get pv -o custom-columns=NAME:.metadata.name,CLASS:.spec.storageClassName,POLICY:.spec.persistentVolumeReclaimPolicy
   ```

3. Delete the namespace or the release.

### Scenario 4: Create volumes that are kept by default

The reclaim policy of a StorageClass cannot change, so create a second StorageClass with `reclaimPolicy: Retain`, and
name it in the new claims. With the `panfs-storageclass` chart:

```bash
helm upgrade --install <STORAGE_CLASS_NAME>-retain charts/panfs-storageclass \
  --namespace <TENANT_NAMESPACE> --set reclaimPolicy=Retain
```

Existing volumes keep their policy; switch them with [scenario 3](#scenario-3-keep-the-data-of-every-volume-of-a-storageclass).
The [StorageClass guide](./StorageClass.md#with-a-tenant-network) lists the other values.

### Scenario 5: Use a retained volume again

For a PersistentVolume with the status `Released`. A released volume binds to no claim until its old claim reference
is removed.

1. Remove the old claim reference:

   ```bash
   kubectl patch pv <PV_NAME> --type json -p '[{"op":"remove","path":"/spec/claimRef"}]'
   ```

2. Check: the status is now `Available`.

   ```bash
   kubectl get pv <PV_NAME>   # STATUS Available
   ```

3. Create a claim that names the volume, with the StorageClass, an access mode and a size not larger than those of
   the PersistentVolume:

   ```yaml
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: <CLAIM_NAME>
     namespace: <APP_NAMESPACE>
   spec:
     storageClassName: <STORAGE_CLASS_NAME>
     volumeName: <PV_NAME>
     accessModes: ["ReadWriteMany"]
     resources:
       requests:
         storage: 5Gi
   ```

4. Check: the claim is `Bound` to the volume.

   ```bash
   kubectl -n <APP_NAMESPACE> get pvc <CLAIM_NAME>   # STATUS Bound, VOLUME <PV_NAME>
   ```

The PersistentVolume keeps the policy `Retain`; switch it back to `Delete` when the driver should delete the volume
with its next claim.

### Scenario 6: Delete a retained volume

For a volume that the driver created from a claim, with the policy `Retain`. The driver deletes it in the realm,
with the token of the realm Secret named on the PersistentVolume, so the driver and that Secret must still exist.
The data is lost.

1. Delete the claim, if it still exists:

   ```bash
   kubectl -n <APP_NAMESPACE> delete pvc <CLAIM_NAME>
   ```

2. Switch the PersistentVolume back to `Delete`. Kubernetes then reclaims it: the driver deletes the volume in the
   realm, and Kubernetes deletes the PersistentVolume.

   ```bash
   kubectl patch pv <PV_NAME> -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
   ```

3. Check: the PersistentVolume is gone.

   ```bash
   kubectl get pv <PV_NAME>   # Error from server (NotFound)
   ```

If the PersistentVolume stays with the status `Failed`, the driver could not delete the volume:
`kubectl describe pv <PV_NAME>` shows why. Then use [scenario 7](#scenario-7-delete-a-volume-in-the-realm).

### Scenario 7: Delete a volume in the realm

For a static volume, which the driver did not create, or for a volume whose driver or realm Secret is gone.
Kubernetes cannot delete these volumes in the realm.

1. Note the name of the volume in the realm. For a volume that the driver created, it is the name of the
   PersistentVolume. For a static volume, it is the `volumeHandle`:

   ```bash
   kubectl get pv <PV_NAME> -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
   ```

2. Delete the claim, if it still exists, then the PersistentVolume. This removes only the Kubernetes objects:

   ```bash
   kubectl -n <APP_NAMESPACE> delete pvc <CLAIM_NAME>
   kubectl delete pv <PV_NAME>
   ```

3. Ask the realm administrator to delete the volume of step 1, with `panctl` or in the realm UI. The data is lost.
