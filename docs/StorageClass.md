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

# PanFS StorageClass Guide

## In short

- A StorageClass tells Kubernetes how to create volumes. Workloads ask for PanFS volumes through it.
- You do not write the StorageClass yourself. You create a small `PanfsStorageClass` resource,
  and the PanFS Tenant operator builds the StorageClass from it.
- You need this guide when you set up storage for a tenant, or when a claim does not get a volume.
- The result: a StorageClass that uses the realm credentials of the tenant and puts every volume on the nodes
  where the tenant network works.

## Table of Contents

- [What the operator builds](#what-the-operator-builds)
- [From a claim to a mounted volume](#from-a-claim-to-a-mounted-volume)
- [Requirements](#requirements)
- [Deploy a StorageClass](#deploy-a-storageclass)
- [Check the StorageClass](#check-the-storageclass)
- [Change or delete a StorageClass](#change-or-delete-a-storageclass)
- [Limits](#limits)
- [PanfsStorageClass reference](#panfsstorageclass-reference)
- [Troubleshooting](#troubleshooting)

## What the operator builds

You give a name and, if you want, PanFS volume parameters. The operator fills in the rest. The example tenant
is `<TENANT_NAMESPACE>`, in the namespace of the same name, and the CSI driver runs in the namespace `csi-panfs`.

```mermaid
flowchart LR
    PSC["PanfsStorageClass #lt;TENANT_NAMESPACE#gt;-storage<br/>(namespace #lt;TENANT_NAMESPACE#gt;)"]
    PSC --> OP(("PanFS Tenant operator"))
    NET["PanfsNetwork #lt;TENANT_NAMESPACE#gt;"] -->|"Secret name, ready label"| OP
    OP -->|creates| SC["StorageClass #lt;TENANT_NAMESPACE#gt;-storage<br/>(cluster-wide)"]
    OP -->|creates| RBAC["Role + RoleBinding<br/>panfs-storage-class-#lt;TENANT_NAMESPACE#gt;-storage"]
    SC -.->|"secret references"| SEC["Secret of the realm<br/>(keys api, token)"]
    SC -.->|"allowedTopologies"| LBL["node label<br/>panfs.vdura.com/tenant-network=#lt;TENANT_NAMESPACE#gt;"]
    RBAC -->|"lets read"| SEC
    CTRL["CSI controller<br/>(namespace csi-panfs)"] -.->|reads| SEC
```

What the StorageClass gets:

| Field of the StorageClass                                                                           | Comes from                                                                                                |
|:----------------------------------------------------------------------------------------------------|:----------------------------------------------------------------------------------------------------------|
| `provisioner`                                                                                       | always `com.vdura.csi.panfs`                                                                              |
| `csi.storage.k8s.io/{provisioner,node-publish,controller-expand}-secret-{name,namespace}`           | the Secret of the `PanfsNetwork`, `spec.realmSecretName`, or `panfs-realm`; the namespace of the resource |
| `allowedTopologies`                                                                                 | the ready label of the tenant network: `panfs.vdura.com/tenant-network=<NAMESPACE>`                       |
| `volumeBindingMode`                                                                                 | `Immediate` with a tenant network, `WaitForFirstConsumer` without one                                     |
| `reclaimPolicy`                                                                                     | `spec.reclaimPolicy`; default `Delete`                                                                    |
| `allowVolumeExpansion`                                                                              | `spec.allowVolumeExpansion`; default `true`                                                               |
| `parameters` (PanFS keys), `mountOptions`, annotation `storageclass.kubernetes.io/is-default-class` | `spec.parameters`, `spec.mountOptions`, `spec.default`                                                    |

The `Role` lets the CSI controller read this one Secret. The controller needs it to create, expand and delete
volumes. The operator finds the controller account from the CSIDriver object `com.vdura.csi.panfs`.

Where the Secret and the node label come from depends on the namespace of the resource:

| The namespace has | `spec.realmSecretName` | Result                                                                         |
|:------------------|:-----------------------|:-------------------------------------------------------------------------------|
| a `PanfsNetwork`  | not set                | Secret and ready label of the `PanfsNetwork`; binding `Immediate`              |
| a `PanfsNetwork`  | set                    | `Error`: the volumes would not be bound to the nodes of the tenant             |
| no `PanfsNetwork` | set                    | that Secret; no `allowedTopologies`; binding `WaitForFirstConsumer` by default |
| no `PanfsNetwork` | not set                | the Secret `panfs-realm`; no `allowedTopologies`; `Error` if it is absent      |

## From a claim to a mounted volume

For a claim of the StorageClass, the CSI controller creates the volume in the tenant and reads its mount address.
The requested size becomes the soft quota. The limit of the claim becomes the hard quota,
or the requested size when the claim has no limit.
Because the PersistentVolume has node affinity, a workload needs no node selector for the tenant:
Kubernetes places every pod of the volume on a node where the tenant network works.
[Volume flows](./Overview.md#volume-flows) shows each step.

## Requirements

- The PanFS CSI driver is installed. See [Installation](Installation.md).
- The PanFS Tenant operator is installed with the driver (`tenantOperator.enabled=true`, the default).
  See the [Tenant Guide](Tenant.md).
- With a tenant network: the `PanfsNetwork` of the tenant exists and is `Ready`. See the [Tenant Guide](Tenant.md).
- Without a tenant network: the Secret `panfs-realm` exists in the namespace of the release, for example from the
  `panfs-tenant` chart without `network.enabled`. Or another Secret with the keys `api` and `token` exists,
  and you name it with `realmSecretName`.

## Deploy a StorageClass

Use the `panfs-storageclass` chart. One release creates one `PanfsStorageClass`.
The name of the release is the name of the StorageClass. The namespace of the release is the namespace of the tenant.

### With a tenant network

No value is needed:

```bash
helm upgrade --install <TENANT_NAMESPACE>-storage charts/panfs-storageclass --namespace <TENANT_NAMESPACE>
```

Common values:

| Value                                         | Example    | Effect                                                  |
|:----------------------------------------------|:-----------|:--------------------------------------------------------|
| `default`                                     | `true`     | makes it the default StorageClass of the cluster        |
| `parameters."panfs.csi.vdura.com/storageset"` | `"1"`      | the storageset of new volumes, by id or by name         |
| `parameters."panfs.csi.vdura.com/layout"`     | `"raid6+"` | the layout of new volumes                               |
| `reclaimPolicy`                               | `Retain`   | keeps the volume in the realm when the claim is deleted |
| `mountOptions`                                | `[...]`    | mount options of the volumes                            |

Pass a parameter on the command line with `--set-string 'parameters.panfs\.csi\.vdura\.com/storageset=1'`.
All PanFS volume parameters and chart values are in the
[StorageClass chart readme](../charts/panfs-storageclass/Readme.md#panfs-specific-volume-parameters).

### Without a tenant network

Use this when the nodes reach the realm directly. The namespace then has no `PanfsNetwork`, and the chart does not
create the Secret. Install the `panfs-tenant` chart without `network.enabled` first: it creates only the Secret
`panfs-realm`. Then install the StorageClass, with no credentials:

```bash
helm upgrade --install <TENANT> charts/panfs-tenant \
    --namespace <NAMESPACE> --create-namespace \
    --set realm.api=<PANAPI_ADDRESS> \
    --set realm.token=<PANAPI_TOKEN>

helm upgrade --install <STORAGE_CLASS_NAME> charts/panfs-storageclass \
    --namespace <NAMESPACE>
```

To use a Secret of your own, create it in the namespace with the keys `api` and `token`, and name it:
`--set realmSecretName=<SECRET_NAME>`.
The Secret can also have the key `ca_cert`, the CA certificate that PanAPI is checked with.
The PanFS Tenant operator is needed in this case too.

### Without Helm

Fill in the placeholders of `deploy/k8s/storage-class/template-panfsstorageclass.yaml` and apply it.
See the [manifests readme](../deploy/k8s/Readme.md).

### With the Makefile

`make deploy-storageclass` creates a `PanfsStorageClass` named `STORAGE_CLASS_NAME` and waits until it is `Ready`.
It uses the chart when `USE_HELM=true`, and the template otherwise.

- With `TENANT_NAMESPACE`, it goes into the namespace of that tenant and uses the Secret of its `PanfsNetwork`.
  Deploy the tenant first (`make deploy-tenant`).
- Without `TENANT_NAMESPACE`, for a realm that needs no tenant network, it creates a namespace and a Secret named
  `STORAGE_CLASS_NAME` from `REALM_API` and `REALM_TOKEN`.

`make uninstall-storageclass`, with the same variables, deletes the `PanfsStorageClass` (with `helm uninstall` when it
has a Helm release) and, without `TENANT_NAMESPACE`, its namespace and Secret.

### What the chart checks before the install

The chart stops and creates nothing when a rule fails, for example when the `PanfsNetwork` is not `Ready`.
The [StorageClass chart readme](../charts/panfs-storageclass/Readme.md#requirements) lists the checks.
Set `checkNamespace=false` to skip them. The operator then reports the problem in the status of the resource.

## Check the StorageClass

```bash
helm test <TENANT_NAMESPACE>-storage --namespace <TENANT_NAMESPACE>
kubectl -n <TENANT_NAMESPACE> get panfsstorageclass <TENANT_NAMESPACE>-storage
kubectl get storageclass <TENANT_NAMESPACE>-storage
```

`helm test` passes when the resource reaches the phase `Ready`. A healthy resource looks like this:

```text
NAME                         STORAGECLASS                 PANFSNETWORK         PHASE   AGE
<TENANT_NAMESPACE>-storage   <TENANT_NAMESPACE>-storage   <TENANT_NAMESPACE>   Ready   1m
```

To check the whole chain, create a claim and a pod. See the [Usage Guide](Readme.md).

The phases of a `PanfsStorageClass`:

| Phase     | Meaning                                                                                        |
|:----------|:-----------------------------------------------------------------------------------------------|
| `Ready`   | the StorageClass is in place                                                                   |
| `Pending` | the `PanfsNetwork` is not ready yet; the operator creates the StorageClass when it is ready    |
| `Error`   | the message says what is wrong; no new StorageClass is created, an existing one stays as it is |

`status.storageClass` names the StorageClass, and `status.panfsNetwork` the `PanfsNetwork` that the operator found.
A StorageClass that exists stays when its `PanfsNetwork` is not ready for a while.

## Change or delete a StorageClass

Kubernetes cannot change the parameters, the reclaim policy or the binding mode of a StorageClass.
So the operator refuses a change of `spec.parameters`, `spec.reclaimPolicy`, `spec.volumeBindingMode`, or of the
Secret. The resource then shows the phase `Error` and the event `ImmutableField`. Undo the change, or delete the
resource and create it again. Existing volumes keep their settings.

The operator applies a change of `spec.allowVolumeExpansion`, `spec.mountOptions` or `spec.default`.

To delete a StorageClass:

```bash
helm uninstall <TENANT_NAMESPACE>-storage --namespace <TENANT_NAMESPACE>
```

The operator deletes the StorageClass. Existing volumes keep working. While volumes of the StorageClass exist,
the `Role` and the `RoleBinding` `panfs-storage-class-<TENANT_NAMESPACE>-storage` stay,
because the CSI controller needs the Secret to expand and delete those volumes. The event `SecretReaderKept` says so.
Delete them when the volumes are gone:

```bash
kubectl -n <TENANT_NAMESPACE> delete role,rolebinding panfs-storage-class-<TENANT_NAMESPACE>-storage
```

## Limits

- **The name is unique in the cluster.** A StorageClass has no namespace. When two `PanfsStorageClass` resources in
  two namespaces have one name, the first one gets the StorageClass and the second one shows `StorageClassConflict`.
- **No `WaitForFirstConsumer` with a tenant network.** With that mode, the provisioner compares `allowedTopologies`
  with the labels that the CSI node plugin reports, and the ready label is not one of them. No volume would be
  created, so the operator refuses this mode in the namespace of a `PanfsNetwork`.
  Generic ephemeral volumes work with the `Immediate` StorageClass of the tenant.
- **A volume keeps its node affinity.** Do not move a tenant with volumes to another namespace:
  the ready label would change, and the pods of the old volumes could not be scheduled.
- **One `PanfsNetwork` per namespace.** With several, the resource shows `PanfsNetworkUnclear`.

## PanfsStorageClass reference

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsStorageClass
metadata:
  name: <TENANT_NAMESPACE>-storage
  namespace: <TENANT_NAMESPACE>
```

Every field is optional, and `spec` itself can be left out.

| Field                       | Default                                                   | Changeable | Meaning                                                                   |
|:----------------------------|:----------------------------------------------------------|:-----------|:--------------------------------------------------------------------------|
| `spec.realmSecretName`      | `panfs-realm`, without a `PanfsNetwork`                   | no         | Secret in the same namespace, for a realm without a tenant network        |
| `spec.parameters`           | none                                                      | no         | PanFS parameters of new volumes, for example `panfs.csi.vdura.com/layout` |
| `spec.reclaimPolicy`        | `Delete`                                                  | no         | `Delete` or `Retain`                                                      |
| `spec.volumeBindingMode`    | see [What the operator builds](#what-the-operator-builds) | no         | `Immediate` or `WaitForFirstConsumer`                                     |
| `spec.allowVolumeExpansion` | `true`                                                    | yes        | whether a volume can be expanded                                          |
| `spec.mountOptions`         | none                                                      | yes        | mount options of the volumes                                              |
| `spec.default`              | `false`                                                   | yes        | whether the StorageClass is the default one of the cluster                |

The parameters are listed in the
[StorageClass chart readme](../charts/panfs-storageclass/Readme.md#panfs-specific-volume-parameters).
They reach the StorageClass unchanged. Parameters that start with `csi.storage.k8s.io/` are set by the operator and
refused in the resource.

**The ServiceAccount of the CSI controller.** The `RoleBinding` names `<namespace of the driver>-controller`, the name
that the driver chart gives it. The operator is part of the same chart, so the namespace is the one of the release.

## Troubleshooting

Start with the object that fails:

| What fails                                     | Look at                                                    | Section                                             |
|:-----------------------------------------------|:-----------------------------------------------------------|:----------------------------------------------------|
| `helm install` stops                           | the message of Helm                                        | [The install stops](#the-install-stops)             |
| the `PanfsStorageClass` is not `Ready`         | `kubectl -n <NAMESPACE> describe panfsstorageclass <NAME>` | [Phase Pending or Error](#phase-pending-or-error)   |
| the claim stays `Pending`                      | `kubectl -n <APP_NAMESPACE> describe pvc <CLAIM>`          | [The claim stays Pending](#the-claim-stays-pending) |
| the pod stays `Pending` or `ContainerCreating` | `kubectl -n <APP_NAMESPACE> describe pod <POD>`            | [The pod does not start](#the-pod-does-not-start)   |

### The install stops

| Message of the chart                                                                 | Cause                                   | Fix                                                          |
|:-------------------------------------------------------------------------------------|:----------------------------------------|:-------------------------------------------------------------|
| `The PanFS Tenant operator is not installed in this cluster`                         | the kind `PanfsStorageClass` is unknown | install the driver chart, with `tenantOperator.enabled=true` |
| `Namespace "<NS>" has no PanfsNetwork and no Secret "panfs-realm"`                   | wrong namespace, or no Secret           | install the chart `panfs-tenant`, or set `realmSecretName`   |
| `Namespace "<NS>" has the PanfsNetwork "<NAME>", so realmSecretName must not be set` | `realmSecretName` in a tenant namespace | remove `realmSecretName`                                     |
| `The PanfsNetwork "<NAME>" in namespace "<NS>" is not ready`                         | the tenant network is still being built | wait until it is `Ready`; see the [Tenant Guide](Tenant.md)  |
| `The Secret "<NAME>" ... does not exist`, or `... has no key "api"`                  | missing or incomplete Secret            | create or fix the Secret                                     |
| `A StorageClass with the name "<NAME>" exists already`                               | the name is taken                       | choose another release name                                  |

### Phase Pending or Error

```bash
kubectl -n <NAMESPACE> describe panfsstorageclass <NAME>
kubectl -n <NAMESPACE> get events --field-selector involvedObject.kind=PanfsStorageClass --sort-by=.lastTimestamp
```

| Event reason           | Phase     | Cause                                                                                  | Fix                                                        |
|:-----------------------|:----------|:---------------------------------------------------------------------------------------|:-----------------------------------------------------------|
| `PanfsNetworkNotReady` | `Pending` | the `PanfsNetwork` of the namespace is not ready yet                                   | wait, or fix the tenant network                            |
| `PanfsNetworkNotFound` | `Error`   | no `PanfsNetwork` in the namespace and no Secret `panfs-realm`                         | install the chart `panfs-tenant`, or set `realmSecretName` |
| `PanfsNetworkUnclear`  | `Error`   | the namespace has several `PanfsNetwork` resources                                     | keep one per namespace                                     |
| `SecretNotFound`       | `Error`   | the Secret is missing                                                                  | create it with the keys `api` and `token`                  |
| `StorageClassConflict` | `Error`   | the name belongs to another resource, or to a StorageClass the operator did not create | choose another name                                        |
| `ImmutableField`       | `Error`   | a field that a StorageClass cannot change was changed                                  | undo the change, or delete and create again                |
| `InvalidSpec`          | `Error`   | a field is not valid, for example a `csi.storage.k8s.io/` parameter                    | fix the field that the message names                       |
| `DriverNotFound`       | `Error`   | the CSIDriver `com.vdura.csi.panfs` is missing, or has no driver namespace             | install the CSI driver with its chart                      |

A resource without any status means that the operator does not run. Look at the operator pod.

### The claim stays Pending

Most causes are in the driver or in PanAPI; [Claim stays Pending](./Troubleshooting.md#claim-stays-pending) lists them.
Two causes come from the StorageClass:

```bash
kubectl -n <APP_NAMESPACE> describe pvc <CLAIM>
```

| Event of the claim                                         | Cause                                                              | Fix                                                             |
|:-----------------------------------------------------------|:-------------------------------------------------------------------|:----------------------------------------------------------------|
| `error generating accessibility requirements`              | a StorageClass with `allowedTopologies` and `WaitForFirstConsumer` | use the StorageClass of the operator, or `Immediate` binding    |
| `secrets "<NAME>" is forbidden`, or `failed to get secret` | the CSI controller cannot read the Secret                          | check the `Role` and `RoleBinding` `panfs-storage-class-<NAME>` |

### The pod does not start

| Symptom                                                | Cause                                     | Fix                                                           |
|:-------------------------------------------------------|:------------------------------------------|:--------------------------------------------------------------|
| `Pending`, `node(s) had volume node affinity conflict` | no node has the ready label of the tenant | check the `PanfsNetwork`; the pod starts when a node is ready |

Mount errors and `Permission denied` are in [Pod mount fails](./Troubleshooting.md#pod-mount-fails).
