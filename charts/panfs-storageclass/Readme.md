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

# panfs-storageclass

PanFS StorageClass Chart

![Version: 2.0.0](https://img.shields.io/badge/Version-2.0.0-informational?style=flat-square) ![AppVersion: 2.0.0](https://img.shields.io/badge/AppVersion-2.0.0-informational?style=flat-square)

This is the reference of the chart. For concepts, a walk-through and troubleshooting, see the
[StorageClass Guide](../../docs/StorageClass.md).

## What the chart creates

The chart creates one `PanfsStorageClass` resource. The [PanFS Tenant operator](../panfs-csi-driver/Readme.md)
then builds the StorageClass of the PanFS CSI driver from it.

- The name of the release is the name of the `PanfsStorageClass` and of the StorageClass.
- The namespace of the release is the namespace of the tenant, or of the realm Secret.

| Object                                                   | Created by   | Purpose                                                                           |
|:---------------------------------------------------------|:-------------|:----------------------------------------------------------------------------------|
| `PanfsStorageClass` `<RELEASE>`                          | the chart    | asks the operator for a StorageClass                                              |
| `ServiceAccount`, `Role`, `RoleBinding` `<RELEASE>-test` | the chart    | let the pod of `helm test` read the `PanfsStorageClass`; only with `test.enabled` |
| `StorageClass` `<RELEASE>`                               | the operator | the StorageClass that workloads use                                               |
| `Role`, `RoleBinding` `panfs-storage-class-<RELEASE>`    | the operator | let the CSI controller read the realm Secret                                      |

## Requirements

- **The PanFS Tenant operator is installed**: the [PanFS CSI driver chart](../panfs-csi-driver/Readme.md) is installed
  with `tenantOperator.enabled=true` (the default). The chart checks that the kind `PanfsStorageClass` exists.
  This proves that the CRDs are installed, not that the operator pod runs.
- **The namespace has a `PanfsNetwork` that is `Ready`**, for example from the [tenant chart](../panfs-tenant/Readme.md)
  with `network.enabled=true`. For a realm without a tenant network, the namespace has none;
  see [Realm without a tenant network](#realm-without-a-tenant-network).
- **The Secret exists** with the keys `api` and `token`: the Secret of the `PanfsNetwork`, or without one
  `panfs-realm` (from the tenant chart without `network.enabled`), or `realmSecretName`.
- **The name of the release is free.** A StorageClass has no namespace, so its name is unique in the cluster.

The chart checks the namespace before it creates anything, and stops with a message when a rule fails:

| The namespace has | `realmSecretName` | The install                                                        |
|:------------------|:------------------|:-------------------------------------------------------------------|
| a `PanfsNetwork`  | not set           | goes on when the `PanfsNetwork` is `Ready` and its Secret exists   |
| a `PanfsNetwork`  | set               | stops: the volumes would not be bound to the nodes of the tenant   |
| no `PanfsNetwork` | set               | goes on when that Secret exists                                    |
| no `PanfsNetwork` | not set           | goes on when the Secret `panfs-realm` exists                       |

The phase of the `PanfsNetwork` counts only for a new release, so an upgrade does not stop while a node restarts.
Helm reads these objects with your permissions. Set `checkNamespace=false` to skip the checks; the operator then
reports the state in the status of the resource.

## Install

In the namespace of a `PanfsNetwork`, no value is needed:

```bash
helm upgrade --install <TENANT_NAMESPACE>-storage ./ --namespace <TENANT_NAMESPACE>
```

This gives the same result as the manifest below:

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsStorageClass
metadata:
  name: <TENANT_NAMESPACE>-storage
  namespace: <TENANT_NAMESPACE>
```

With volume parameters and a reclaim policy:

```yaml
# overrides.yaml
parameters:
  panfs.csi.vdura.com/layout: "raid6+"
  panfs.csi.vdura.com/stripeunit: "64k"
reclaimPolicy: Retain
```

```bash
helm upgrade --install <TENANT_NAMESPACE>-storage ./ --namespace <TENANT_NAMESPACE> --values overrides.yaml
```

Some fields cannot change after the StorageClass exists;
see [Change or delete a StorageClass](../../docs/StorageClass.md#change-or-delete-a-storageclass).

### Realm without a tenant network

When the nodes reach the realm without a tenant network, the namespace has no `PanfsNetwork`. Install the
[tenant chart](../panfs-tenant/Readme.md) without `network.enabled`: it creates only the Secret `panfs-realm`,
and this chart needs no value. To use another Secret with the keys `api` and `token`, name it with `realmSecretName`;
see [Without a tenant network](../../docs/StorageClass.md#without-a-tenant-network).

## Test

```bash
helm test <TENANT_NAMESPACE>-storage --namespace <TENANT_NAMESPACE>
```

The test pod waits until the `PanfsStorageClass` has the phase `Ready`. It fails after `test.timeout`
(120 seconds by default). The status of the resource then says why:

```bash
kubectl -n <TENANT_NAMESPACE> describe panfsstorageclass <TENANT_NAMESPACE>-storage
```

- The test image must have `kubectl`. For a private registry, set `test.image` and `test.imagePullSecrets`.
- A pod that passed is deleted. A pod that failed stays, so you can read its log.
  `helm uninstall` does not remove it: `kubectl -n <TENANT_NAMESPACE> delete pod <TENANT_NAMESPACE>-storage-test`.
- Set `test.enabled=false` to leave out the test and its `ServiceAccount`, `Role` and `RoleBinding`.

### Render without a cluster

`helm template` has no cluster, so the operator check fails and the namespace check is skipped.
Tell Helm that the kind exists:

```bash
helm template <TENANT_NAMESPACE>-storage ./ --namespace <TENANT_NAMESPACE> \
    --api-versions panfs.vdura.com/v1alpha1/PanfsStorageClass
```

`helm lint` does not take that flag. Use `--set checkOperator=false` there.

## Upgrade

Run the install command again with the new chart and the same values. Some fields of a StorageClass cannot
change; see [Change or delete a StorageClass](../../docs/StorageClass.md#change-or-delete-a-storageclass).

## Uninstall

```bash
helm uninstall <TENANT_NAMESPACE>-storage --namespace <TENANT_NAMESPACE>
```

Helm deletes the `PanfsStorageClass`, and the operator deletes the StorageClass. Existing volumes keep working;
see [Change or delete a StorageClass](../../docs/StorageClass.md#change-or-delete-a-storageclass).

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| allowVolumeExpansion | bool | `nil` | Whether a volume can be expanded. Empty means the default of the operator: `true`. |
| checkNamespace | bool | `true` | Before the install, check that the namespace has a Ready `PanfsNetwork` or, without one, the Secret `panfs-realm` (or `realmSecretName`), that the Secret has `api` and `token`, and that the StorageClass name is free. Set it to `false` to skip the check. |
| checkOperator | bool | `true` | Check that the PanFS Tenant operator is installed before anything is created. Set it to `false` only to render or lint the chart without a cluster. |
| default | bool | `false` | Make the StorageClass the default one of the cluster |
| mountOptions | list | `[]` | Mount options of the volumes |
| parameters | object | `{}` | PanFS parameters of new volumes, for example `panfs.csi.vdura.com/layout`. Without them the defaults of the driver apply. Keys that start with `csi.storage.k8s.io/` are not allowed. They cannot change after the StorageClass was created. |
| realmSecretName | string | `""` | Only in a namespace without a `PanfsNetwork` (a realm that is reachable without a tenant network): name of a Secret in the namespace of the release with the keys `api` and `token`, and optionally `ca_cert` and `insecure_skip_tls_verify`. Leave it empty to use `panfs-realm`, the Secret of the chart panfs-tenant. Leave it empty in the namespace of a `PanfsNetwork`: the operator uses the Secret of the `PanfsNetwork`. |
| reclaimPolicy | string | `""` | `Delete` or `Retain`. Empty means the default of the operator: `Delete`. It cannot change after the StorageClass was created. |
| test.enabled | bool | `true` | Create the ServiceAccount, the Role and the RoleBinding of the test pod with the release. The Role allows reading the PanfsStorageClass of the release only. With `false`, `helm test` has no test. |
| test.image | string | `"registry.k8s.io/kubectl:v1.33.1"` | Image of the test pod. It must have `kubectl` |
| test.imagePullSecrets | list | `[]` | List of image pull secrets of the test pod, for an image in a private registry |
| test.timeout | string | `"120s"` | How long the test waits for the phase `Ready` |
| volumeBindingMode | string | `""` | `Immediate` or `WaitForFirstConsumer`. Empty means the default of the operator: `Immediate` with a tenant network, `WaitForFirstConsumer` without one. With a tenant network, `WaitForFirstConsumer` is refused. It cannot change after the StorageClass was created. |

### PanFS Specific Volume Parameters

The driver sends these keys of `parameters` to the realm when it creates a volume.
Without a key, the default of the realm applies. Values are strings: quote numbers, or use `--set-string`.

| Key                                    | Example    | Allowed values                                                 | Description                                                     |
|:---------------------------------------|:-----------|:---------------------------------------------------------------|:----------------------------------------------------------------|
| `panfs.csi.vdura.com/storageset`       | `"1"`      | a number is an id, other text is a name                        | storageset of the volumes; default: the first one of the tenant |
| `panfs.csi.vdura.com/layout`           | `"raid6+"` | `raid6+`, `raid5+`, `raid10+`, `raid5`, `raid10`               | RAID layout of the volumes                                      |
| `panfs.csi.vdura.com/stripeunit`       | `"64k"`    | a multiple of 16K, from 16K to 4M, written as `<N>K` or `<N>M` | stripe unit of the volumes                                      |
| `panfs.csi.vdura.com/maxwidth`         | `"3"`      | an integer, 1 or more                                          | maximum number of storage nodes to stripe over                  |
| `panfs.csi.vdura.com/rgwidth`          | `"3"`      | an integer from 3 to 20                                        | number of storage nodes in one RAID group                       |
| `panfs.csi.vdura.com/rgdepth`          | `"2"`      | an integer, 1 or more                                          | number of stripes written to a RAID group before the next one   |
| `panfs.csi.vdura.com/recoverypriority` | `"50"`     | an integer                                                     | recovery priority of the volumes                                |
| `panfs.csi.vdura.com/efsa`             | `"retry"`  | a mode that the realm accepts                                  | EFSA mode of the volumes                                        |
| `panfs.csi.vdura.com/volservice`       |            | not empty                                                      | id of the volume service that serves the volumes                |
| `panfs.csi.vdura.com/user`             | `"1001"`   | a numeric uid                                                  | owner user of the volume                                        |
| `panfs.csi.vdura.com/group`            | `"100"`    | a numeric gid                                                  | owner group of the volume                                       |
| `panfs.csi.vdura.com/uperm`            | `"all"`    | see below                                                      | permissions of the owner user                                   |
| `panfs.csi.vdura.com/gperm`            | `"all"`    | see below                                                      | permissions of the owner group                                  |
| `panfs.csi.vdura.com/operm`            | `"all"`    | see below                                                      | permissions of other users                                      |

The permission values are `none`, `read-only`, `write-only`, `execute-only`, `read-write`, `read-execute`,
`write-execute` and `all`. The driver checks the values when it creates a volume; a wrong value leaves the claim
`Pending` with an event that names the parameter.

- The driver ignores other keys with this prefix, and keys without it.
- The driver rejects `description`, `encryption` and `recovery` from earlier driver versions.
  Use `recoverypriority` in place of `recovery`. Volume encryption is not supported.
- Do not set keys that start with `csi.storage.k8s.io/`. The operator sets them, and refuses the resource otherwise.
- The size of the claim is the soft quota of the volume.
  The limit of the claim is the hard quota, or the size of the claim when the claim has no limit.
