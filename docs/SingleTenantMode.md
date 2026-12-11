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

# PanFS Single-Tenant Mode Guide

## In short

In single-tenant mode the CSI driver uses the realm as it is, without multi-tenancy: it creates its volumes next to
the other volumes of the realm, and the nodes mount them over their own network. This suits a realm that does not use
tenants, and it needs less setup than a tenant:

| With a tenant network ([Tenant Guide](Tenant.md))   | In single-tenant mode                                      |
|:----------------------------------------------------|:-----------------------------------------------------------|
| The nodes join the tenant network (VXLAN or VLAN)   | The nodes mount over their own network                     |
| The `panfs-tenant` chart with `network.enabled`     | The `panfs-tenant` chart without it: no pods, no node list |
| The tenant defines the role `csi-driver`            | The service account gets the role `storage-admin`          |
| The tenant gets its storage sets when it is created | The realm administrator assigns a storage set once         |

Inside the realm, the volumes of single-tenant mode belong to the built-in tenant named `platform`, with the id
`00000000-0000-0000-0000-000000000000`. You meet that name only in a few `panctl` commands below.

> **Important:** a realm that also holds tenants refuses, by default, every mount that arrives on its own network.
> On such a realm, allow single-tenant mounts first (see [Requirements](#requirements)), or give the cluster its own
> tenant and follow the [Tenant Guide](Tenant.md).

## Table of Contents

- [How the driver works in single-tenant mode](#how-the-driver-works-in-single-tenant-mode)
- [Requirements](#requirements)
- [1. Prepare the realm](#1-prepare-the-realm)
- [2. Install the driver and the operator](#2-install-the-driver-and-the-operator)
- [3. Install the tenant and the StorageClass](#3-install-the-tenant-and-the-storageclass)
- [4. Check it](#4-check-it)
- [Troubleshooting](#troubleshooting)

## How the driver works in single-tenant mode

- **Volumes.** The driver creates, expands and deletes volumes as it does in a tenant. A volume lives at the top of
  the realm namespace, for example `/pvc-<uid>`.
- **Storage set.** PanAPI creates a volume only in a storage set that is assigned, with a quota, to the owner of the
  volume. The driver picks the storage set from the `panfs.csi.vdura.com/storageset` parameter, or takes the first
  assigned one.
- **Mount.** The driver gives the nodes no `rmlist`: a node mounts from the host of the PanAPI address, over its own
  network. See [Without a tenant subnet](./Overview.md#without-a-tenant-subnet).
- **Nodes.** No tenant network pod runs, and no node is attached to a subnet. A node can mount once the CSI node
  plugin runs on it; the plugin sets the label `node.kubernetes.io/csi-driver.panfs.ready=true`.
- **Tenant resource.** The `panfs-tenant` chart still creates the Secret and a `PanfsTenant`, with
  `network.enabled=false`. The operator starts no pods for it. It reads the name of the tenant from the token
  (`platform`), and the StorageClass takes the Secret from the `PanfsTenant`, so it needs no credentials.

## Requirements

- The realm accepts single-tenant mounts. A realm that holds no tenant does so by default: `panctl tenants list`
  shows only `platform`. A realm that also holds tenants needs the realm setting `tenant.platform.mount`; set it once,
  as root on a director node:

  ```bash
  pan_rm_configdb_util -s uint32:tenant.platform.mount:1
  ```

  The nodes of the cluster then mount over their own network, and the tenants keep their own networks.
- The realm has at least one storage set.
- Every worker node that mounts volumes reaches the host of the PanAPI address and the realm nodes on the ports that
  PanFS uses (see the PanFS documentation).
- You can sign in with `panctl auth login` as the realm administrator (role `platform-admin`). An API token is not
  enough: PanAPI issues a service account key only to a signed-in user.
- The cluster requirements of the [Installation](./Installation.md#prerequisites) are met.

## 1. Prepare the realm

Run as the signed-in realm administrator.

Assign a storage set to single-tenant mode, with the quota that the volumes of the cluster may use in it (here 1 TB
in storage set 1). The id in the path is the built-in `platform` tenant. The quotas on a storage set must fit in its
capacity:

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

The last command prints the key once. Keep it for [step 3](#3-install-the-tenant-and-the-storageclass).
`set-roles` replaces the roles of the account; check the name before you run it.

The realm defines no `csi-driver` role outside a tenant, and PanAPI has no call to define one. Of the realm roles,
`storage-admin` is the smallest that grants every request of the driver (see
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
Do not follow [3.1 Install the tenant](./Installation.md#31-install-the-tenant) with a tenant network:
single-tenant mode has no tenant network, so no node labels and no `network.enabled` are needed.
Step 3 uses the same `panfs-tenant` chart without them.

## 3. Install the tenant and the StorageClass

The `panfs-tenant` chart without `network.enabled` creates the Secret with the key of step 1, and a `PanfsTenant`
that starts no pods. The `panfs-storageclass` chart then creates the StorageClass in the same namespace,
without credentials: the operator takes the Secret from the `PanfsTenant`.

```bash
export REALM_API="<REALM_API>"        # PanAPI address: a host name, or a full https:// or http:// URL
export NAMESPACE="csi-platform"

helm install platform charts/panfs-tenant \
    --namespace "${NAMESPACE}" --create-namespace \
    --set realm.api="${REALM_API}" \
    --set realm.token="$(cat <TOKEN_FILE>)"        # file with the key of step 1

helm install gold charts/panfs-storageclass \
    --namespace "${NAMESPACE}"
```

Without `tenant` and `nodeSelector`, all nodes are nodes of the tenant, and the volumes are not bound to any node:
every node with the CSI node plugin can mount them. The StorageClass has no `allowedTopologies`.
Set `tenant=<VALUE>` or a `nodeSelector` to limit the volumes to the nodes with that label, still without a network;
see [Topology](./StorageClass.md#topology).

Add `--set-file realm.caCert=<CA_CERT_FILE>` for a realm certificate that a private CA signed; see
[TLS to PanAPI](./Overview.md#tls-to-panapi).
To keep the key out of the Helm values, create the Secret yourself and name it with `existingSecret`;
see the [tenant chart readme](../charts/panfs-tenant/Readme.md).
Without the `storageset` parameter, new volumes go to the first storage set assigned in step 1.
All values are in [With a `PanfsTenant`](./StorageClass.md#with-a-panfstenant).

## 4. Check it

```bash
kubectl -n "${NAMESPACE}" get panfstenant platform                      # PHASE Ready, NETWORK false
kubectl -n "${NAMESPACE}" get panfsstorageclass gold                    # PHASE Ready
kubectl get nodes -l node.kubernetes.io/csi-driver.panfs.ready=true     # the nodes that can mount
```

Then create a claim and a pod with the StorageClass `gold`, as the [Usage Guide](./Readme.md) shows.
The volume appears in `panctl volumes list` of the realm administrator.

## Troubleshooting

| Symptom                                                              | Cause                                              | Fix                                               |
|:---------------------------------------------------------------------|:---------------------------------------------------|:--------------------------------------------------|
| Claim event `no storageset is assigned to the tenant of the token`   | No storage set is assigned to single-tenant mode   | [Assign one](#1-prepare-the-realm)                |
| Claim event `HTTP 404: Storageset assignment <N> not found`          | The `storageset` parameter names an unassigned set | Assign that set, or change the parameter          |
| Claim event `Unauthenticated` with `Forbidden`                       | The role of the key lacks a volume permission      | Give the service account the role `storage-admin` |
| Claim event `invalid header field value for "Authorization"`         | The `token` key of the Secret ends with a newline  | Install again with a token without a newline      |
| Pod event `the realm holds more than the default tenant ... refused` | The realm also holds tenants                       | [Allow single-tenant mounts](#requirements)       |

For the general steps, see [Troubleshooting](./Troubleshooting.md).
