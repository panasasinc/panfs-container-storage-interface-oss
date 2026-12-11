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

# PanFS CSI Driver Architecture

## In short

The PanFS CSI driver gives Kubernetes workloads persistent volumes on a PanFS realm.
A claim (PersistentVolumeClaim) becomes a PanFS volume, and a pod mounts it through the PanFS kernel client.
The driver manages volumes through PanAPI, the REST API of the realm, with the token of a realm service account.
The PanFS Tenant operator connects the worker nodes to the network of a realm tenant and creates the StorageClasses.
Read this page to understand the parts, the flows, the network and the permissions.
To install, see [Installation](./Installation.md).

## Contents

- [Components](#components)
- [Deployment](#deployment)
- [Platform tenant](#platform-tenant)
- [Volume flows](#volume-flows)
- [Network](#network)
- [Authentication and permissions](#authentication-and-permissions)
- [Changes from 1.x (SSH)](#changes-from-1x-ssh)
- [Reference: CSI support](#reference-csi-support)

## Components

```mermaid
flowchart LR
    subgraph K8S["Kubernetes cluster"]
        subgraph CTRL["CSI controller (Deployment)"]
            SIDE["Sidecars: csi-provisioner, csi-resizer, csi-attacher"]
            CPLUG["csi-panfs-plugin"]
        end
        subgraph NODE["CSI node (DaemonSet)"]
            NPLUG["csi-panfs-plugin and csi-driver-registrar"]
            KO["DFC: mount.panfs and panfs.ko (loaded by KMM)"]
        end
        OP["PanFS Tenant operator"]
        PN["PanfsTenant"]
        NETPOD["Tenant network pods (one per node,<br/>only with a tenant network)"]
        PSC["PanfsStorageClass"]
        SC["StorageClass and Secret (api, token)"]
    end
    subgraph REALM["PanFS realm"]
        API["PanAPI (REST)"]
        DATA["Directors and storage nodes"]
    end
    SIDE -->|"CSI gRPC"| CPLUG
    CPLUG -->|"HTTPS, Bearer token"| API
    NPLUG -->|"mount -t panfs"| KO
    KO -->|"PanFS data path"| DATA
    PN --> OP
    PSC --> OP
    OP -->|"check the token: tenant, subnet"| API
    OP -->|"runs"| NETPOD
    OP -->|"creates"| SC
    NETPOD -->|"attach node to the tenant subnet"| API
```

| Component               | Kind                   | Where it runs                | What it does                                                         |
|:------------------------|:-----------------------|:-----------------------------|:---------------------------------------------------------------------|
| CSI controller          | Deployment, 3 replicas | Any node, pod network        | Creates, expands and deletes volumes through PanAPI                  |
| Controller sidecars     | Containers             | In the controller pod        | Watch Kubernetes objects and call the plugin (standard CSI sidecars) |
| CSI node                | DaemonSet              | Every worker node            | Mounts and unmounts volumes; it never calls PanAPI                   |
| DFC (DirectFlow Client) | Container image        | In the CSI node pod, and KMM | The PanFS kernel client: `mount.panfs` and the kernel module         |
| KMM Module `panfs`      | `Module` resource      | Worker nodes                 | Loads `panfs.ko` that matches the kernel of each node                |
| PanFS Tenant operator   | Deployment             | Namespace of the driver      | Serves `PanfsTenant` and `PanfsStorageClass`                         |
| `PanfsTenant`           | Custom resource        | One per tenant namespace     | Names the realm Secret, selects the nodes, and turns the network on  |
| Tenant network pods     | DaemonSet              | The selected nodes           | Attach the node to the tenant subnet and set the ready label         |
| `PanfsStorageClass`     | Custom resource        | Tenant namespace             | Asks the operator for a StorageClass                                 |
| PanAPI                  | REST API               | PanFS realm                  | Manages volumes, tenants, subnets and attachments                    |

Terms used on this page:

- **Tenant**: a realm tenant. The token of a service account belongs to one tenant, and the driver works inside it.
- **Tenant subnet**: the network of a tenant on the realm. A node must be attached to it to mount the tenant volumes.
- **Ready label**: `panfs.vdura.com/tenant-network=<NAMESPACE>`. A tenant network pod sets it on its node
  while a director of the realm answers on the tenant interface.
- **`csi-attacher`**: it runs, but the `CSIDriver` object sets `attachRequired: false`.
  Kubernetes creates no `VolumeAttachment`, so the attacher has no work.

## Deployment

Three Helm charts install the driver, in this order: `panfs-csi-driver` once per cluster (it installs the operator
too), `panfs-tenant` once per tenant, and `panfs-storageclass` once per StorageClass.
For a `PanfsTenant` with `network.enabled=true`, the operator then creates the tenant network DaemonSet; without it,
it starts no pods. For a `PanfsStorageClass`, it creates the StorageClass and the permission of the CSI controller to
read the realm Secret, and the StorageClass needs no credentials in a namespace that has a `PanfsTenant`.
The [charts readme](../charts/Readme.md) lists what each chart creates and checks.
A realm without a tenant network uses the same `panfs-tenant` chart with the default `network.enabled=false`:
the [platform tenant](#platform-tenant).
Plain manifests are in [deploy/k8s](../deploy/k8s/Readme.md).

## Platform tenant

With the platform tenant, the driver uses the realm as it is, without multi-tenancy: it creates its volumes next to the
other volumes of the realm, and the nodes mount them over their own network. This suits a realm that does not use
tenants, and it needs less setup than multi-tenant mode. The setup is in
[Prepare the realm](./Installation.md#2-prepare-the-realm) and [Install the tenant](./Installation.md#51-install-the-tenant).

| Multi-tenant mode                                   | Platform tenant                                    |
|:----------------------------------------------------|:---------------------------------------------------|
| The nodes join the tenant network (VXLAN or VLAN)   | The nodes mount over their own network             |
| The `panfs-tenant` chart with `network.enabled`     | The `panfs-tenant` chart without it: no pods       |
| The tenant gets its storage sets when it is created | The realm administrator assigns a storage set once |

Inside the realm, the volumes belong to the built-in tenant `platform`, with the id
`00000000-0000-0000-0000-000000000000`. A realm that also holds tenants refuses, by default, every mount that arrives
on its own network; allow mounts from the platform tenant first, as [Network](./Installation.md#22-network)
shows.

- **Volumes.** The driver creates, expands and deletes volumes as it does in a tenant. A volume lives at the top of
  the realm namespace, for example `/pvc-<uid>`.
- **Storage set.** PanAPI creates a volume only in a storage set that is assigned, with a quota, to the owner of the
  volume. The driver picks the storage set from the `panfs.csi.vdura.com/storageset` parameter, or takes the first
  assigned one.
- **Mount.** The driver gives the nodes no `rmlist`: a node mounts from the host of the PanAPI address, over its own
  network; see [Without a tenant subnet](#without-a-tenant-subnet).
- **Nodes.** No tenant network pod runs, and no node is attached to a subnet. Without node labels, every node with
  the CSI node plugin can mount the volumes; with `tenant=<VALUE>` or a `nodeSelector`, only the labelled nodes can.
  See [Topology](./StorageClass.md#topology).
- **Tenant resource.** The `panfs-tenant` chart still creates the Secret and a `PanfsTenant`, with
  `network.enabled=false`. The operator reads the name of the tenant from the token (`platform`), and the
  StorageClass takes the Secret from the `PanfsTenant`, so it needs no credentials.

## Volume flows

All PanAPI paths below start with `/api/v1`. Every request carries `Authorization: Bearer <TOKEN>`.

### Create a volume

```mermaid
sequenceDiagram
    participant K as Kubernetes API
    participant P as csi-provisioner
    participant D as Controller plugin
    participant A as PanAPI
    K->>P: new PVC of a PanFS StorageClass
    P->>K: read the provisioner Secret
    P->>D: CreateVolume(name, size, parameters, secrets)
    D->>A: GET /volumes (a volume with this name exists?)
    opt storageset is a name, or not set
        D->>A: GET /auth/me, then GET /tenants/{id}/storagesets
    end
    D->>A: POST /volumes (name, storageset, soft and hard quota)
    D->>A: GET /volumes/{id}
    D->>A: GET /subnets, then GET /subnets/{id}/mount-info
    D-->>P: volume ID = PanAPI id, context = volume name and rmlist
    P->>K: create the PV with node affinity, bind the PVC
```

- The soft quota is the requested size. The hard quota is the limit of the claim, or the requested size.
- A repeated call with the same name returns the existing volume, so a retry creates no second volume.
- The `rmlist` is the list of director addresses on the tenant subnet. If the token cannot read the subnets,
  the volume is still created, and the node mounts from the host of the `api` address.

### Mount a volume

```mermaid
sequenceDiagram
    participant S as Scheduler
    participant KL as kubelet
    participant N as Node plugin
    participant M as DFC (mount.panfs, panfs.ko)
    participant R as Realm
    S->>KL: run the pod on a node that matches the PV node affinity
    KL->>KL: read the node-publish Secret
    KL->>N: NodePublishVolume(volume ID, context, secrets, target path)
    N->>N: source = panfs://first rmlist address/volume name
    N->>M: mount -t panfs source target -o rmlist=(...)
    M->>R: PanFS protocol to the directors and storage nodes
    N-->>KL: OK
    Note over KL,N: Pod deleted: NodeUnpublishVolume unmounts the target path
```

- There is no attach and no stage step: the driver mounts in `NodePublishVolume` only.
- Without an `rmlist` in the volume context, the source is `panfs://<HOST_OF_API>/<VOLUME_NAME>`.
- The node plugin reads only the `api` key of the Secret. It does not call PanAPI and does not use the token.

### Expand a volume

```mermaid
sequenceDiagram
    participant K as Kubernetes API
    participant RZ as csi-resizer
    participant D as Controller plugin
    participant A as PanAPI
    K->>RZ: PVC size raised
    RZ->>D: ControllerExpandVolume(volume ID, new size, secrets)
    D->>A: GET /volumes/{id}
    D->>A: PATCH /volumes/{id} (soft quota, and hard quota when it is smaller)
    D-->>RZ: new size, node expansion not required
    RZ->>K: update the PV and PVC size
```

The expansion is online: a mounted volume sees the new quota, and no node step runs.
An unlimited hard quota stays unlimited.

### Delete a volume

```mermaid
sequenceDiagram
    participant K as Kubernetes API
    participant P as csi-provisioner
    participant D as Controller plugin
    participant A as PanAPI
    K->>P: PVC deleted, PV reclaim policy Delete
    P->>D: DeleteVolume(volume ID, secrets)
    opt volume ID is a name (static or 1.x volume)
        D->>A: GET /volumes (find the id by name)
    end
    D->>A: DELETE /volumes/{id}
    D-->>P: OK (a volume that is not found counts as deleted)
    P->>K: delete the PV
```

With the reclaim policy `Retain`, the driver is not called and the volume stays on the realm.

## Network

The driver uses two paths:

- **Management path**: the CSI controller calls PanAPI over HTTPS from the pod network, so the pods must reach
  the `api` address. The operator and the tenant network pods call PanAPI too. The CSI node pods do not.
- **Data path**: the PanFS kernel client on each worker node talks to the directors and the storage nodes.
  The ports are in the PanFS documentation.

### Without a tenant subnet

```mermaid
flowchart LR
    CTRL["CSI controller pod"] -->|"HTTPS to api, Bearer token"| API["PanAPI"]
    NODE["Worker node: panfs.ko"] -->|"PanFS data path to the host of api"| REALM["Realm directors and storage nodes"]
```

The tenant has no subnet, or its `PanfsTenant` has no tenant network (`network.enabled=false`), or the namespace of
the StorageClass has no `PanfsTenant`.
The node mounts from the host of the `api` address, over the normal network of the node.

### With a tenant subnet

```mermaid
flowchart LR
    CTRL["CSI controller pod"] -->|"HTTPS, Bearer token"| API["PanAPI"]
    NETPOD["Tenant network pod"] -->|"attach the node (underlay IP)"| API
    NETPOD -->|"creates, adds to firewalld zone"| IF["Tenant interface on the node (overlay IP)"]
    NETPOD -->|"sets the ready label"| LABEL["Node label panfs.vdura.com/tenant-network"]
    KO["Worker node: panfs.ko"] -->|"mount from the rmlist addresses"| IF
    IF -->|"VXLAN to the realm nodes, or VLAN"| DIR["Tenant directors on the subnet"]
```

The operator runs a tenant network pod on every selected node. The pod attaches the node to the tenant subnet,
builds the tenant interface and sets the ready label while a director answers on it. On every check it reads the
attachment and creates it only when it is missing. The StorageClass allows only
nodes with the ready label (and the node labels of the tenant, if it has a node selector), so every pod of a tenant
volume runs on such a node; see [Topology](./StorageClass.md#topology).
The [Tenant Guide](./Tenant.md) covers the details and the troubleshooting. All node labels that decide where the
PanFS parts and the pods of PanFS volumes run are listed in [Node labels](./Troubleshooting.md#node-labels).

## Authentication and permissions

### Service account and token

The driver authenticates to PanAPI with the token of a realm service account. The token belongs to one tenant,
and all volumes of a StorageClass live in that tenant. The [installation](./Installation.md) creates the service
account `csi-driver` in the tenant and gives it the role `csi-driver`, for the platform tenant as for a tenant in
multi-tenant mode.

The token lives in a Kubernetes Secret, in the tenant namespace:

| Key                        | Required | Value                                                                       |
|:---------------------------|:---------|:----------------------------------------------------------------------------|
| `api`                      | Yes      | PanAPI address: a host, `host:port`, or a URL with `https://` or `http://`  |
| `token`                    | Yes      | The service account token                                                   |
| `ca_cert`                  | No       | PEM certificate of the CA that signed the realm certificate                 |
| `insecure_skip_tls_verify` | No       | `"true"` turns off the check of the realm certificate; for test realms only |

Who reads the Secret:

- The controller sidecars, for create, expand and delete. The operator gives the controller ServiceAccount
  a `Role` and a `RoleBinding` to read it. They stay while volumes of the StorageClass exist.
- The kubelet, for each mount. The node plugin uses only the `api` key.
- The operator and the tenant network pods, to find the tenant and to attach the nodes.

### Permissions per operation

All permissions are for the tenant of the token.

| Operation                          | Caller             | PanAPI requests                                        | Permissions                                 |
|------------------------------------|--------------------|--------------------------------------------------------|---------------------------------------------|
| CreateVolume                       | CSI controller     | `GET /volumes`, `POST /volumes`, `GET /volumes/{id}`   | List, read and create volumes               |
| CreateVolume, storageset not an id | CSI controller     | `GET /auth/me`, `GET /tenants/{id}/storagesets`        | Read the storagesets assigned to the tenant |
| CreateVolume, mount address        | CSI controller     | `GET /subnets`, `GET /subnets/{id}/mount-info`         | List subnets, read the mount recipe         |
| ControllerExpandVolume             | CSI controller     | `GET /volumes/{id}`, `PATCH /volumes/{id}`             | Read and update volumes                     |
| DeleteVolume                       | CSI controller     | `DELETE /volumes/{id}`                                 | Delete volumes                              |
| ValidateVolumeCapabilities         | CSI controller     | `GET /volumes/{id}`                                    | Read volumes                                |
| Find the tenant of a PanfsTenant   | Operator, node pod | `GET /auth/me`, `GET /tenants/{id}`, subnets as above  | Read the tenant, subnets as above           |
| Attach and detach a node           | Tenant network pod | `GET`, `POST`, `DELETE` on `/subnets/{id}/attachments` | List, create and delete attachments         |
| Mount and unmount                  | CSI node           | None                                                   | None                                        |

A volume ID that is a volume name (a static or a 1.x volume) is looked up with `GET /volumes` first.
The role `csi-driver` of the platform tenant grants no subnet permissions. The platform tenant has no subnet, so the
controller logs `failed to read the mount address; the nodes will mount from the PanAPI host` with HTTP 403 for each
new volume, and the nodes mount from the PanAPI host, as intended.
A refused request (HTTP 401 or 403) reaches Kubernetes as the gRPC code `Unauthenticated`, in the events of the claim.

### Token lifetime and rotation

A token has an expiry date that is chosen when it is issued, for example 365 days.
Before it expires, issue a new token for the same service account, with `panctl` or in the realm UI,
and put it in the Secret:

```bash
kubectl -n <TENANT_NAMESPACE> create secret generic <SECRET_NAME> \
  --from-literal=api=<REALM_API> --from-literal=token=<NEW_TOKEN> \
  --dry-run=client -o yaml | kubectl apply -f -
```

Add `--from-literal` for `ca_cert` or `insecure_skip_tls_verify` again if the Secret had them.
With the tenant chart, run `helm upgrade` with the new `realm.token` instead.
No restart is needed: the sidecars read the Secret for each call, the tenant network pods read their mounted
copy on each check, and the operator reads the Secret again when it changes.
Mounted volumes do not depend on the token.

### TLS to PanAPI

| Secret content                        | Behavior                                                                             |
|:--------------------------------------|:-------------------------------------------------------------------------------------|
| `api` without a scheme, or `https://` | HTTPS, the certificate is checked against the system trust store                     |
| `ca_cert` set                         | HTTPS, the certificate is checked against this CA only                               |
| `insecure_skip_tls_verify: "true"`    | HTTPS without a certificate check: a host that poses as the realm can read the token |
| `api` with `http://`                  | Plain HTTP: the token crosses the network in clear text; the driver logs a warning   |

The system trust store is the one of the containers that call PanAPI, not of the nodes.
The certificate must name the address in `api` as a subject alternative name. A certificate with only a Common Name
fails the check (`x509: certificate relies on legacy Common Name field`), and `ca_cert` does not help then.
TLS 1.2 is the minimum version. A failed certificate check returns an error that names the keys `ca_cert`
and `insecure_skip_tls_verify`. [Auth and TLS to PanAPI](./Troubleshooting.md#auth-and-tls-to-panapi) lists the
errors and their fixes.

## Changes from 1.x (SSH)

Versions up to 1.2.6 sent `pancli` commands to the realm over SSH. Version 2.0.0 calls PanAPI.

| Topic                    | 1.x (SSH)                                                                  | 2.0.0 (PanAPI)                                                 |
|:-------------------------|:---------------------------------------------------------------------------|:---------------------------------------------------------------|
| Transport                | SSH to the realm, `pancli` commands                                        | HTTPS (REST) to PanAPI                                         |
| Credentials              | Realm user with a password or a private key                                | Token of a realm service account, in one tenant                |
| Secret keys              | `realm_ip`, `user`, `password`, `private_key`, `kmip_config_data` and more | `api`, `token`, optional `ca_cert`, `insecure_skip_tls_verify` |
| StorageClass creation    | The chart `csi-panfs-storageclass` created it, with the Secret             | The operator creates it from a `PanfsStorageClass`             |
| Tenant network           | Not handled by the driver                                                  | Optional: the operator attaches the nodes (`PanfsTenant`)      |
| Topology                 | Not reported                                                               | Reported; each new PV gets node affinity                       |
| Volume ID of new volumes | The volume name                                                            | The PanAPI volume id                                           |
| Encryption               | `panfs.csi.vdura.com/encryption` with a KMIP configuration                 | Not supported; `kmm.encryptionSupport` defaults to `false`     |
| Removed parameters       | `description`, `recovery`                                                  | Rejected; use `recoverypriority` in place of `recovery`        |
| Driver chart             | `charts/panfs` (chart `csi-panfs`)                                         | `charts/panfs-csi-driver` (chart `panfs-csi-driver`)           |

What carries over:

- A PV of 1.x keeps the volume name as its volume ID. The driver finds such a volume by name,
  and the node mounts it from the host of the `api` address.
- A PV names its Secret. Keep the same Secret name and namespace, with the new keys, so that old PVs still work.
- A StorageClass cannot be changed. Create a new one through a `PanfsStorageClass`.

See the [CHANGELOG](../CHANGELOG.md) for the full list.

## Reference: CSI support

| CSI capability               | Support                                                            |
|:-----------------------------|:-------------------------------------------------------------------|
| CreateVolume, DeleteVolume   | Yes                                                                |
| ControllerExpandVolume       | Yes, online; no node expansion                                     |
| Topology (accessibility)     | Yes; the node reports `node.kubernetes.io/csi-driver.panfs.ready`  |
| Access modes                 | All, with the access type `mount`; block volumes are not supported |
| ControllerPublish, NodeStage | No (`attachRequired: false`)                                       |
| Snapshots, clones            | No                                                                 |
| Volume stats, GetCapacity    | No                                                                 |
| Ephemeral inline volumes     | No                                                                 |
