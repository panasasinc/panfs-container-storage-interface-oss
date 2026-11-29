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

## What the PanFS StorageClass chart is

The chart creates one `PanfsStorageClass` resource as a Helm release. The
[PanFS Tenant operator](../panfs-tenant-operator/Readme.md) then creates the StorageClass of the PanFS CSI driver from it.

The name of the release is the name of the `PanfsStorageClass` and of the StorageClass.
The namespace of the release is the namespace of the tenant, or of the realm Secret.

> **Note:** before version 2.0.0 this chart created a StorageClass and a Secret itself, without an operator.
> It now needs the PanFS Tenant operator. To move a StorageClass of the old chart, see
> [Moving a StorageClass of the old StorageClass chart](../panfs-tenant-operator/Readme.md#moving-a-storageclass-of-the-old-storageclass-chart).

### Resources Created by the Helm Chart

- A `PanfsStorageClass` with the name of the release.
- A `ServiceAccount`, a `Role` and a `RoleBinding` named `<release>-test`, for the pod of `helm test`;
  see [Testing the release](#testing-the-release).

The operator then creates the StorageClass, and a `Role` and a `RoleBinding` in the same namespace;
see the [operator documentation](../panfs-tenant-operator/Readme.md#resources-created-by-the-operator).

## Requirements

- **The PanFS Tenant operator is installed** (chart [`panfs-tenant-operator`](../panfs-tenant-operator/Readme.md)).
  The chart checks this before it creates anything, and it stops with a message when the operator is missing.
  The check looks for the resource kind `PanfsStorageClass`, so it proves that the operator chart is installed,
  not that the operator pod runs at this moment.
- **The namespace has a `TenantNetwork`**, for example from the [tenant chart](../panfs-tenant/Readme.md).
  The operator finds it: a namespace holds the network of one tenant. For a realm that is reachable without
  a tenant network, set `realmSecretName` instead; see [Realm without a tenant network](#realm-without-a-tenant-network).
- **The chart checks the namespace before it creates anything**, with the rules of the operator, and it stops
  with a message when one fails:

| The namespace has  | `realmSecretName` | The install                                                        |
|:-------------------|:------------------|:-------------------------------------------------------------------|
| a `TenantNetwork`  | not set           | goes on when the `TenantNetwork` is `Ready` and its Secret exists  |
| a `TenantNetwork`  | set               | stops: the volumes would not be bound to the nodes of the tenant   |
| no `TenantNetwork` | set               | goes on when that Secret exists                                    |
| no `TenantNetwork` | not set           | stops: install the tenant chart first, or pass the right namespace |

  The Secret must have the keys `api` and `token`. The phase of the `TenantNetwork` counts only for a new release:
  an upgrade does not stop while a node of the tenant restarts. Helm reads these objects with your permissions,
  so you need to read the `TenantNetwork` resources and that Secret in the namespace.
  Set `checkNamespace=false` to install first and let the operator report the state in the status of the resource.
- **The name of the release is free:** a StorageClass has no namespace, so its name must be unique in the cluster.
  The chart checks this too: the install stops when a StorageClass with that name exists and the operator
  did not create it for this release.

## Usage

### 1. Install a release in the namespace of the tenant

No value is needed in the namespace of a `TenantNetwork`:

```bash
helm upgrade --install acme-storage ./ --namespace acme
```

It is the same as this manifest:

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsStorageClass
metadata:
  name: acme-storage
  namespace: acme
```

#### Using Helm overrides:

```yaml
# overrides.yaml
parameters:
  panfs.csi.vdura.com/layout: "raid6+"
  panfs.csi.vdura.com/stripeunit: "64k"

reclaimPolicy: Retain
```

```bash
helm upgrade --install acme-storage ./ \
    --namespace acme \
    --values overrides.yaml
```

The parameters, the reclaim policy and the volume binding mode cannot change after the StorageClass was created;
see [Changing a PanfsStorageClass](../panfs-tenant-operator/Readme.md#changing-a-panfsstorageclass).

#### Realm without a tenant network

When the nodes reach the realm without a tenant network, the namespace has no `TenantNetwork`.
The chart does not create the Secret. Create it first, with the keys `api` and `token`, and optionally `ca_cert`:

```bash
kubectl create namespace <NAMESPACE>
kubectl -n <NAMESPACE> create secret generic <SECRET_NAME> \
    --from-literal=api=<REALM_API> \
    --from-literal=token=<REALM_TOKEN>
```

Then name the Secret:

```bash
helm upgrade --install realm-storage ./ \
    --namespace <NAMESPACE> \
    --set realmSecretName=<SECRET_NAME>
```

The PanFS Tenant operator must be installed for this case too. Its tenant network part then has nothing to do.

### 2. Check the result

```bash
kubectl -n acme get panfsstorageclass acme-storage
kubectl -n acme describe panfsstorageclass acme-storage
kubectl get storageclass acme-storage
```

The phase must become `Ready`. The phase `Pending` means that the `TenantNetwork` is not ready yet.
The status and the events are described in the [operator documentation](../panfs-tenant-operator/Readme.md#status).

### Testing the release

The chart checks the namespace before the install, but the install does not wait for the operator:
it succeeds as soon as the `PanfsStorageClass` is created.
`helm test` checks the result: it runs a pod that waits until the resource has the phase `Ready`.

```bash
helm test acme-storage --namespace acme
```

The command fails when the phase is not `Ready` after `test.timeout` (120 seconds by default), for example when
the name of the StorageClass is taken. The status of the resource then says why:
`kubectl -n acme describe panfsstorageclass acme-storage`.

- The test pod uses the image `test.image`, which must have `kubectl`. For a private registry, set `test.image`
  and `test.imagePullSecrets`.
- The release holds a `ServiceAccount`, a `Role` and a `RoleBinding` named `<release>-test` for the pod.
  The `Role` allows reading the `PanfsStorageClass` of the release, and nothing else.
  Set `test.enabled=false` to leave them out; `helm test` then has no test.
- A test pod that passed is deleted. A pod that failed stays, so that its log can be read, and `helm uninstall`
  does not remove it: `kubectl -n acme delete pod acme-storage-test`.

### Rendering the chart without a cluster

`helm template` has no cluster to ask, so the check for the operator fails there, and the check of the namespace
is skipped. Tell Helm that the kind exists:

```bash
helm template acme-storage ./ --namespace acme \
    --api-versions panfs.vdura.com/v1alpha1/PanfsStorageClass
```

`helm lint` cannot take that flag; switch the check off there with `--set checkOperator=false`.

### Uninstalling the chart

```bash
helm uninstall acme-storage --namespace acme
```

The uninstall deletes the `PanfsStorageClass`, and the operator deletes the StorageClass. Existing volumes keep working;
see [Deleting a PanfsStorageClass](../panfs-tenant-operator/Readme.md#deleting-a-panfsstorageclass).

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| allowVolumeExpansion | bool | `nil` | Whether a volume can be expanded. Empty means the default of the operator: `true`. |
| checkNamespace | bool | `true` | Check the cluster before anything is created: the namespace has a `TenantNetwork` that is `Ready` (for a new release), or `realmSecretName` is set and it has none; the Secret exists with the keys `api` and `token`; and no other StorageClass has the name of the release. The install stops with a message otherwise. Helm reads these objects with your permissions. Set it to `false` to install first and let the operator report the state in the status of the resource. |
| checkOperator | bool | `true` | Check that the PanFS Tenant operator is installed before anything is created. Set it to `false` only to render or lint the chart without a cluster. |
| default | bool | `false` | Make the StorageClass the default one of the cluster |
| mountOptions | list | `[]` | Mount options of the volumes |
| parameters | object | `{}` | PanFS parameters of new volumes, for example `panfs.csi.vdura.com/layout`. Without them the defaults of the driver apply. They cannot change after the StorageClass was created. |
| realmSecretName | string | `""` | Only for a realm that is reachable without a tenant network, in a namespace without a `TenantNetwork`: name of a Secret in the namespace of the release with the keys `api` and `token`, and optionally `ca_cert`. Leave it empty in the namespace of a `TenantNetwork`: the operator uses the Secret of the `TenantNetwork`. |
| reclaimPolicy | string | `""` | `Delete` or `Retain`. Empty means the default of the operator: `Delete`. It cannot change after the StorageClass was created. |
| test.enabled | bool | `true` | Create the ServiceAccount, the Role and the RoleBinding of the test pod with the release. The Role allows reading the PanfsStorageClass of the release only. With `false`, `helm test` has no test. |
| test.image | string | `"registry.k8s.io/kubectl:v1.33.1"` | Image of the test pod. It must have `kubectl` |
| test.imagePullSecrets | list | `[]` | List of image pull secrets of the test pod, for an image in a private registry |
| test.timeout | string | `"120s"` | How long the test waits for the phase `Ready` |
| volumeBindingMode | string | `""` | `Immediate` or `WaitForFirstConsumer`. Empty means the default of the operator: `Immediate` with a tenant network, `WaitForFirstConsumer` without one. It cannot change after the StorageClass was created. |

### PanFS Specific Volume Parameters

The driver passes the following keys of `parameters` to the realm when it creates a volume.
Without a key, the default of the driver or of the realm applies.

| Key                                    | Example    | Description                                                                             |
|:---------------------------------------|:-----------|:----------------------------------------------------------------------------------------|
| `panfs.csi.vdura.com/storageset`       | `"1"`      | Storageset that holds the volumes: its id or its name; default: the first of the tenant |
| `panfs.csi.vdura.com/recoverypriority` | `"50"`     | Recovery priority of the volumes                                                        |
| `panfs.csi.vdura.com/efsa`             | `"retry"`  | EFSA volume mode                                                                        |
| `panfs.csi.vdura.com/layout`           | `"raid6+"` | Layout of the volumes                                                                   |
| `panfs.csi.vdura.com/maxwidth`         | `"3"`      | Maximum number of storages to stripe over                                               |
| `panfs.csi.vdura.com/stripeunit`       | `"64k"`    | Stripe unit of the volumes                                                              |
| `panfs.csi.vdura.com/rgwidth`          | `"3"`      | Number of storage nodes to stripe over in a single RAID group                           |
| `panfs.csi.vdura.com/rgdepth`          | `"2"`      | Number of stripes written to a RAID parity group before advancing to the next group     |
| `panfs.csi.vdura.com/volservice`       |            | Volume service id of the volumes                                                        |
| `panfs.csi.vdura.com/user`             | `"1001"`   | Numeric id of the owner user                                                            |
| `panfs.csi.vdura.com/group`            | `"100"`    | Numeric id of the owner group                                                           |
| `panfs.csi.vdura.com/uperm`            | `"all"`    | User permissions                                                                        |
| `panfs.csi.vdura.com/gperm`            | `"all"`    | Group permissions                                                                       |
| `panfs.csi.vdura.com/operm`            | `"all"`    | Other permissions                                                                       |

The values are strings: quote the numbers, or pass them with `--set-string`.
The driver rejects the parameters `description`, `encryption` and `recovery` of earlier driver versions.
Use `recoverypriority` in place of `recovery`. Volume encryption is not supported.
