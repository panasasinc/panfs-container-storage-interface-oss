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

# PanFS Platform Tenant Guide

## In short

Every PanFS realm has a built-in tenant named `platform`. A realm that does not use multi-tenancy keeps all its
volumes there. The CSI driver can create its volumes in the platform tenant: give it the token of a service account
of the platform tenant.

> **Important:** once a realm holds a custom tenant, it refuses by default every mount that arrives on its own
> network, and the platform tenant has no other network: volumes are still created, but no node can mount them.
> On such a realm, either allow platform mounts (see [Requirements](#requirements)) or create a custom tenant for the
> cluster and follow the [Tenant Guide](Tenant.md).

The platform tenant differs from a custom tenant in three ways:

| Custom tenant                            | Platform tenant                                     | What it means for the setup                   |
|:-----------------------------------------|:----------------------------------------------------|:----------------------------------------------|
| Has a subnet, the tenant network         | Has no subnet and cannot get one                    | No `panfs-tenant` chart and no `PanfsNetwork` |
| Defines the realm role `csi-driver`      | Does not define `csi-driver`                        | Use the role `storage-admin`                  |
| Gets its storage sets assigned at create | Has no storage set assignment until you give it one | Assign a storage set to the platform tenant   |

## Table of Contents

- [How the driver works in the platform tenant](#how-the-driver-works-in-the-platform-tenant)
- [Requirements](#requirements)
- [1. Prepare the realm](#1-prepare-the-realm)
- [2. Install the driver and the operator](#2-install-the-driver-and-the-operator)
- [3. Create the StorageClass](#3-create-the-storageclass)
- [4. Check it](#4-check-it)
- [Troubleshooting](#troubleshooting)

## How the driver works in the platform tenant

- **Volumes.** The driver creates, expands and deletes volumes as in a custom tenant. A volume of the platform
  tenant lives at the top of the realm namespace, for example `/pvc-<uid>`.
- **Storage set.** PanAPI creates a volume only in a storage set that is assigned to the tenant, with a quota, and
  this holds for the platform tenant too. The driver picks the storage set as in a custom tenant: the
  `panfs.csi.vdura.com/storageset` parameter, or the first assigned one.
- **Mount.** The platform tenant has no subnet, so the driver gives the nodes no `rmlist`. A node mounts from the host
  of the PanAPI address, over its own network. See [Without a tenant subnet](./Overview.md#without-a-tenant-subnet).
- **Nodes.** No tenant network pod runs, and nothing is attached to a subnet. A node can mount once the CSI node plugin
  runs on it; the plugin sets the label `node.kubernetes.io/csi-driver.panfs.ready=true`.

## Requirements

- The realm accepts mounts of the platform tenant. A realm with no custom tenant does so by default:
  `panctl tenants list` shows only `platform`. A realm that also holds custom tenants needs the realm setting
  `tenant.platform.mount`; set it once, as root on a director node:

  ```bash
  pan_rm_configdb_util -s uint32:tenant.platform.mount:1
  ```

  The nodes then mount platform volumes over their own network, while the custom tenants keep their subnets.
- The realm has at least one storage set.
- Every worker node that mounts volumes reaches the host of the PanAPI address and the realm nodes on the ports that
  PanFS uses (see the PanFS documentation).
- You can sign in with `panctl auth login` as the realm administrator, a user of the platform tenant with the role
  `platform-admin`. An API token is not enough: PanAPI issues a service account key only to a signed-in user.
- The cluster requirements of the [Installation](./Installation.md#requirements) are met.

## 1. Prepare the realm

Run as the signed-in realm administrator.

Assign a storage set to the platform tenant, with the quota that the volumes of the cluster may use in it
(here 1 TB in storage set 1). The quotas of all tenants on a storage set must fit in its capacity:

```bash
panctl storagesets list
echo '{"quota_bytes": 1000000000000}' | \
    panctl api PUT /api/v1/tenants/00000000-0000-0000-0000-000000000000/storagesets/1 -f -
```

Create the service account, give it its role, and issue its key:

```bash
panctl service-accounts create --name csi-driver --display-name "CSI Driver" \
    --description "Kubernetes CSI driver"
panctl service-accounts set-roles --service-account csi-driver --roles storage-admin -y
panctl service-accounts tokens create --service-account csi-driver --name csi-driver \
    --expires-in-days 365 --format 'jsonpath={.token}'
```

The last command prints the key once. Keep it for [step 3](#3-create-the-storageclass).
`set-roles` replaces the roles of the account; check the name before you run it.

The platform tenant defines no `csi-driver` role, and PanAPI has no call to define one. Of its roles, `storage-admin`
is the smallest that grants every request of the driver (see
[Permissions per operation](./Overview.md#permissions-per-operation)). It also grants the creation, change and
deletion of storage sets, which the driver never requests. Guard the key accordingly; see
[Token lifetime and rotation](./Overview.md#token-lifetime-and-rotation).

Check the key. The answer names the tenant `00000000-0000-0000-0000-000000000000` and the role `storage-admin`:

```bash
PANCTL_API_SERVER="<REALM_API>" PANCTL_API_TOKEN="<REALM_TOKEN>" panctl api GET /api/v1/auth/me
```

## 2. Install the driver and the operator

Follow [section 1](./Installation.md#1-prepare-the-cluster) and
[section 2](./Installation.md#2-install-the-csi-driver-and-the-panfs-tenant-operator) of the installation.
The operator is needed: it builds the StorageClass from the `PanfsStorageClass`.
Skip [3.1 Install the tenant](./Installation.md#31-install-the-tenant): the platform tenant has no tenant network,
so no node labels, no `panfs-tenant` chart and no `PanfsNetwork` are needed.

## 3. Create the StorageClass

Create a namespace for the Secret of the key, then a StorageClass that names the Secret with `realmSecretName`.
The namespace must not hold a `PanfsNetwork`.

```bash
export REALM_API="<REALM_API>"        # PanAPI address: a host name, or a full https:// or http:// URL
export REALM_TOKEN="<REALM_TOKEN>"    # key of step 1
export NAMESPACE="panfs-platform"

kubectl create namespace "${NAMESPACE}"
kubectl -n "${NAMESPACE}" create secret generic panfs-platform-realm \
    --from-literal=api="${REALM_API}" \
    --from-literal=token="${REALM_TOKEN}"

helm upgrade --install panfs-platform-storage charts/panfs-storageclass \
    --namespace "${NAMESPACE}" \
    --set realmSecretName=panfs-platform-realm
```

Pass the key with `--from-literal`. A key file made with `--from-file` usually ends with a newline, which makes every
PanAPI request fail with `invalid header field value for "Authorization"`.
Add `--from-literal=ca_cert=...` for a realm certificate that a private CA signed; see
[TLS to PanAPI](./Overview.md#tls-to-panapi).
Without the `storageset` parameter, new volumes go to the first storage set assigned to the platform tenant.
All values are in [Without a tenant network](./StorageClass.md#without-a-tenant-network).

## 4. Check it

```bash
kubectl -n "${NAMESPACE}" get panfsstorageclass panfs-platform-storage   # PHASE Ready
kubectl get nodes -l node.kubernetes.io/csi-driver.panfs.ready=true      # the nodes that can mount
```

Then create a claim and a pod with the StorageClass `panfs-platform-storage`, as the
[Usage Guide](./Readme.md) shows. The volume appears in `panctl volumes list` of the realm administrator.

## Troubleshooting

| Symptom                                                              | Cause                                              | Fix                                               |
|:---------------------------------------------------------------------|:---------------------------------------------------|:--------------------------------------------------|
| Claim event `no storageset is assigned to the tenant of the token`   | The platform tenant has no storage set assignment  | [Assign one](#1-prepare-the-realm)                |
| Claim event `HTTP 404: Storageset assignment <N> not found`          | The `storageset` parameter names an unassigned set | Assign that set, or change the parameter          |
| Claim event `Unauthenticated` with `Forbidden`                       | The role of the key lacks a volume permission      | Give the service account the role `storage-admin` |
| Claim event `invalid header field value for "Authorization"`         | The `token` key of the Secret ends with a newline  | Create the Secret again with `--from-literal`     |
| Pod event `the realm holds more than the default tenant ... refused` | The realm has a custom tenant                      | [Allow platform mounts](#requirements)            |

For the general steps, see [Troubleshooting](./Troubleshooting.md).
