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

# PanFS CSI Driver: Installation

## In short

This guide goes from an empty cluster to a pod that writes to a PanFS volume of a new tenant, in three stages,
after [Prepare the realm](#prepare-the-realm) gave you a token for each tenant. Each stage stands on its own and
ends with a check:

1. [Prepare the cluster](#1-prepare-the-cluster): cert-manager and the KMM engine. Once per cluster.
2. [Install the CSI driver and the PanFS Tenant operator](#2-install-the-csi-driver-and-the-panfs-tenant-operator).
   Once per cluster.
3. [Add a tenant and its StorageClasses](#3-add-a-tenant-and-its-storageclasses): the tenant (its nodes, its realm
   Secret and its `PanfsTenant`) once per tenant, then one or more StorageClasses of the tenant.

Stages 2 and 3 install in one of three ways: Helm, the Makefile, or kubectl with plain manifests. Helm is the main
way. Run the commands of a section in one shell, from the root of this repository: later commands use the variables
of earlier ones. Replace each `<PLACEHOLDER>`; the other values are examples.

```mermaid
flowchart LR
    C["1. Cluster, once:<br/>cert-manager, KMM"] --> D["2. Cluster, once:<br/>CSI driver,<br/>PanFS Tenant operator"]
    D --> T["3.1 Each tenant:<br/>node labels, realm Secret,<br/>PanfsTenant"]
    T --> S["3.2 Each StorageClass<br/>of the tenant"]
```

## Contents

- [Prerequisites](#prerequisites)
- [Prepare the realm](#prepare-the-realm)
- [1. Prepare the cluster](#1-prepare-the-cluster)
- [2. Install the CSI driver and the PanFS Tenant operator](#2-install-the-csi-driver-and-the-panfs-tenant-operator)
- [3. Add a tenant and its StorageClasses](#3-add-a-tenant-and-its-storageclasses)
- [If a step fails](#if-a-step-fails)
- [Options](#options): Pod Security, TLS, the token out of the Helm values, single-tenant mode
- [Uninstall](#uninstall)

## Prerequisites

| Need               | Details                                                                                                                                              |
|:-------------------|:-----------------------------------------------------------------------------------------------------------------------------------------------------|
| Kubernetes         | Version 1.30.1 or later, with cluster-admin rights                                                                                                   |
| Tools              | [kubectl](https://kubernetes.io/docs/tasks/tools/); [Helm 4](https://helm.sh/docs/intro/install/) for Helm and the Makefile; `make` for the Makefile |
| Nodes              | A Linux kernel that the PanFS kernel module supports; containerd, CRI-O or Docker                                                                    |
| Network            | The ports that PanFS uses are open between the nodes and the realm (see the PanFS docs)                                                              |
| Container registry | Access to the registry that holds the PanFS DFC (kernel client) images                                                                               |

## Prepare the realm

The driver talks to the realm through PanAPI over HTTPS (or HTTP, when the address starts with `http://`). Each
tenant of the cluster needs a token of a PanAPI service account; the driver works inside the tenant of the token.
Prepare the realm with `panctl`, signed in as the realm administrator (role `platform-admin`). Sign in with a
password: a session that uses an API token cannot issue tokens.

```bash
panctl auth login <DIRECTOR>
```

There are two kinds of tenant:

- **Single-tenant mode:** the built-in `platform` tenant, for a realm without multi-tenancy. The nodes reach the realm
  over their own network; [Single-tenant mode](./Overview.md#single-tenant-mode) describes how it works.
- **Tenant with a tenant network:** a tenant of the realm with a subnet (VLAN or VXLAN). A volume of the tenant is
  reachable only from that network; the [PanFS Tenant operator](./Tenant.md) attaches the labelled nodes to it.

### Single-tenant mode

Allow mounts from the `platform` tenant. A realm that holds no other tenant does so by default. Otherwise, check the
realm setting as root on a director node, and set it to 1 if it is 0:

```bash
pan_rm_configdb_util -g uint32:tenant.platform.mount
pan_rm_configdb_util -s uint32:tenant.platform.mount:1
```

Assign a storage set to the `platform` tenant, with the quota that the volumes of the cluster may use in it (here
1 TiB in storage set 1). The command also changes the quota of a storage set that is already assigned. `GB` is
10^9 bytes and `GiB` is 2^30:

```bash
panctl storagesets list
panctl tenants assign-storagesets --tenant platform --storageset-id 1 --quota 1TiB
panctl tenants list-storagesets --tenant platform
```

### Tenant with a tenant network

Create the tenant, give it a storage set with a quota, and give it a subnet: the tenant network that its nodes join.
The tenant becomes `active` once it has the subnet.

```bash
TENANT=<TENANT_NAME>                       # short name of the tenant, for example acmecsi; fixed after creation

# Create the tenant
panctl tenants create \
  --name "${TENANT}" \
  --display-name "<DISPLAY_NAME>" \
  --email <CONTACT_EMAIL>

# Give it a storage set, with the quota its volumes may use there
panctl tenants assign-storagesets --tenant "${TENANT}" --storageset-id 1 --quota 1TiB

# The segment type of the realm, vlan or vxlan, says what the segment id below is: a VLAN id or a VXLAN VNI
panctl subnets segment-type get

# Create the subnet of the tenant
panctl subnets create \
  --tenant "${TENANT}" \
  --name "${TENANT}-net" \
  --cidr 192.168.0.0/16 \
  --gateway 192.168.0.1 \
  --segment-id <SEGMENT_ID>

# Wait until the tenant is active
panctl tenants get "${TENANT}" -o jsonpath='{.tenant.status}' --wait-for=active --wait-timeout=1500
```

The segment id must not be in use by another subnet of the realm, and it cannot change after creation. Subnets take
`--tenant`, not `--as-tenant-admin`: no tenant role may manage subnets, so a command run as the tenant administrator
is refused. The operator reads the subnet and the segment type of the realm and builds the tenant network on the
nodes; see the [Tenant guide](./Tenant.md).


### Service account and token

Create the service account, give it its role, and issue its token. The commands below are for single-tenant mode:
the realm has no `csi-driver` role outside a tenant, so the account gets `storage-admin`, the smallest realm role
that grants every request of the driver (see [Permissions per operation](./Overview.md#permissions-per-operation)).

For a tenant with a tenant network, run the same commands with `--as-tenant-admin "${TENANT}"` and the tenant role
`csi-driver`, as the comments show. This is the recommended setup whenever the realm has tenants: the account then
lives in the tenant, and `csi-driver` grants only the requests of the driver, while `storage-admin` applies to the
whole realm.

```bash
# Tenant with a tenant network: set TENANT, add --as-tenant-admin "${TENANT}" after "panctl" in each command,
# use --roles csi-driver, and write the token to "${TENANT}.token".
# TENANT is set in the step above; single-tenant mode does not need it.

# Create the service account
panctl service-accounts create \
  --name csi-driver \
  --display-name "CSI Driver" \
  --description "Kubernetes CSI driver"

# Give it its role: storage-admin in single-tenant mode, csi-driver in a tenant
panctl service-accounts set-roles \
  --service-account csi-driver \
  --roles storage-admin \
  --yes

# Issue a token for one year
panctl service-accounts tokens create \
  --service-account csi-driver \
  --name csi-driver-1y \
  --expires-in-days 365 \
  -o 'jsonpath={.token}' > platform.token
```

### Check the token

`tokens create` prints the token once; keep the file private. A token lives 30, 90, 180 or 365 days; see
[Token lifetime and rotation](./Overview.md#token-lifetime-and-rotation). `set-roles` replaces the roles of the
account, so check the name before you run it. The answer of this call names the tenant and the role of the token:

```bash
PANCTL_API_SERVER="<REALM_API>" PANCTL_API_TOKEN="$(cat <TOKEN_FILE>)" panctl api GET /api/v1/auth/me
```

## 1. Prepare the cluster

Once per cluster. The PanFS kernel module of the DFC is loaded through KMM (Kernel Module Management), and KMM
needs cert-manager. `make deploy-k8s-prereq` does the same as 1.1 and 1.2.

### 1.1 Install cert-manager

```bash
helm repo add jetstack https://charts.jetstack.io --force-update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --version v1.18.2 --set crds.enabled=true --wait
```

### 1.2 Install the KMM engine

```bash
kubectl apply --server-side -k \
  "https://github.com/kubernetes-sigs/kernel-module-management/config/default?ref=v2.7.0"
```

### 1.3 Check the cluster

Both commands end with `condition met` for each Deployment.

```bash
kubectl -n cert-manager wait deployment --all --for=condition=Available --timeout=5m
kubectl -n kmm-operator-system wait deployment --all --for=condition=Available --timeout=5m
```

## 2. Install the CSI driver and the PanFS Tenant operator

Once per cluster, after [section 1](#1-prepare-the-cluster). The CSI driver creates, mounts and deletes PanFS
volumes; KMM loads the PanFS module on the nodes for it. The PanFS Tenant operator serves the resources
`PanfsTenant` and `PanfsStorageClass` that [section 3](#3-add-a-tenant-and-its-storageclasses) creates.
The [charts readme](../charts/Readme.md) says what each part creates.

### 2.1 Create the namespace and the pull Secret

The namespace `csi-panfs` holds the driver and the operator. The pull Secret pulls the DFC images.

```bash
REGISTRY="<REGISTRY>"                     # container registry that holds the DFC images
REGISTRY_USER="<REGISTRY_USER>"           # user of that registry
REGISTRY_PASSWORD="<REGISTRY_PASSWORD>"   # password of that user
export IMAGE_PULL_SECRET_NAME="<PULL_SECRET_NAME>"  # name of the Secret that pulls the DFC images
export DFC_REGISTRY="<DFC_REGISTRY>"      # registry path of the DFC images, for example <REGISTRY>/<PROJECT>
export DFC_VERSION="<DFC_VERSION>"        # DFC release version

kubectl create namespace csi-panfs --dry-run=client -o yaml | kubectl apply -f -

# The CSI node pods are privileged. The label lets them start where Pod Security is enforced by default;
# elsewhere it changes nothing, so set it on every cluster.
kubectl label namespace csi-panfs pod-security.kubernetes.io/enforce=privileged --overwrite

kubectl create secret docker-registry "${IMAGE_PULL_SECRET_NAME}" \
  --docker-server="${REGISTRY}" \
  --docker-username="${REGISTRY_USER}" \
  --docker-password="${REGISTRY_PASSWORD}" \
  --namespace=csi-panfs --dry-run=client -o yaml | kubectl apply -f -
```

### 2.2 Install the driver and the operator

Choose one way.

#### 2.2.1 With Helm

One chart installs the driver, the PanFS Tenant operator and the two resource definitions of the operator.

```bash
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set dfc.version="${DFC_VERSION}" \
  --set dfc.privateRegistry="${DFC_REGISTRY}" \
  --set "imagePullSecrets[0]=${IMAGE_PULL_SECRET_NAME}"
```

The [readme of the chart](../charts/panfs-csi-driver/Readme.md) lists all its values, including `tenantOperator.*`.

<details>
<summary><b>2.2.2 With the Makefile</b></summary>

The Makefile reads the variables of 2.1, checks them, deploys each part and waits until it is ready.
`make help` lists all targets and variables; the [scripts](../scripts) do the work.

```bash
export USE_HELM=true                      # true uses the Helm charts, false the plain manifests

make deploy-csi-driver
```

</details>

<details>
<summary><b>2.2.3 With kubectl</b></summary>

The folder [deploy/k8s](../deploy/k8s/Readme.md) holds plain manifests, rendered from the charts.

```bash
# The CSI driver and the PanFS Tenant operator (with KMM and SELinux support;
# deploy/k8s/Readme.md lists the other variants)
sed -e "s|<PANFS_DFC_KMM_PRIVATE_REGISTRY>|${DFC_REGISTRY}|g" \
    -e "s|<DFC_RELEASE_VERSION>|${DFC_VERSION}|g" \
    -e "s|<IMAGE_PULL_SECRET_NAME>|${IMAGE_PULL_SECRET_NAME}|g" \
    deploy/k8s/csi-driver/template-csi-panfs.yaml > csi-panfs.yaml
kubectl apply -f csi-panfs.yaml
kubectl -n csi-panfs rollout status daemonset/csi-panfs-node
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator
```

Keep `csi-panfs.yaml`: the uninstall deletes the driver with it.

</details>

### 2.3 Check the driver and the operator

The pods of `csi-panfs` are `Running`. The two node lists are the same: KMM loaded the PanFS module on these nodes,
and the CSI node plugin runs there. The CSIDriver and the two resource definitions of the operator exist.
`make status` shows the same in one table.

```bash
kubectl -n csi-panfs get pods -o wide
kubectl get nodes -l kmm.node.kubernetes.io/csi-panfs.panfs.ready
kubectl get nodes -l node.kubernetes.io/csi-driver.panfs.ready
kubectl get csidriver com.vdura.csi.panfs
kubectl get crd panfstenants.panfs.vdura.com panfsstorageclasses.panfs.vdura.com
```

## 3. Add a tenant and its StorageClasses

After [section 2](#2-install-the-csi-driver-and-the-panfs-tenant-operator). Install each tenant once (3.1), then give
it one or more StorageClasses (3.2). Repeat this section for each further tenant.

### 3.1 Install the tenant

Once per tenant. The tenant gets a namespace of its name, a realm Secret with its token, and a `PanfsTenant` that
attaches its nodes to the tenant network. The chart always creates the Secret and the `PanfsTenant`;
`network.enabled=true` turns the tenant network on. Without it, the operator starts no pods, and the nodes reach the
realm over their own network (single-tenant mode).

The realm must provide what [Prepare the realm](#prepare-the-realm) lists: the tenant with a storage
set and a subnet, and a token of a service account with the role `csi-driver` in that tenant.
Get the PanAPI address, the name of the tenant and the token from the realm administrator.

```bash
export REALM_API="<REALM_API>"            # PanAPI address: a host name, or a full https:// or http:// URL
export TENANT_NAMESPACE="<TENANT_NAMESPACE>"  # name of the realm tenant; also the Kubernetes namespace of the tenant
export REALM_TOKEN="<REALM_TOKEN>"        # token of the service account
```

Label the nodes of the tenant. The `PanfsTenant` selects its nodes with the label
`panfs.vdura.com/tenant=<TENANT_NAMESPACE>`; the chart value `tenant=<TENANT_NAMESPACE>` is the short form of that
selector. Put it only on nodes in `kmm.selector` of the driver chart
(by default, nodes with `node-role.kubernetes.io/worker`), where KMM loads the PanFS module;
see [Node labels](./Troubleshooting.md#node-labels).

```bash
NODES="<NODE_1> <NODE_2>"                 # worker nodes that mount volumes of this tenant

# The operator attaches these nodes to the tenant network; only they can mount volumes of the tenant.
# No quotes around ${NODES}: one argument per node.
kubectl label nodes ${NODES} panfs.vdura.com/tenant="${TENANT_NAMESPACE}"
```

Then install the tenant in one of three ways. Each waits until the phase of the `PanfsTenant` is `Ready`.

#### 3.1.1 With Helm

```bash
# The name of the release is the name of the PanfsTenant
helm upgrade --install "${TENANT_NAMESPACE}" charts/panfs-tenant \
  --namespace "${TENANT_NAMESPACE}" --create-namespace \
  --set realm.api="${REALM_API}" --set realm.insecureSkipTLSVerify=true \
  --set realm.token="${REALM_TOKEN}" \
  --set network.enabled=true \
  --set tenant="${TENANT_NAMESPACE}" --wait
kubectl -n "${TENANT_NAMESPACE}" wait panfstenant/"${TENANT_NAMESPACE}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
```

In single-tenant mode, install the tenant without `network.enabled`. Without `tenant`, the volumes mount on every
node with the CSI node plugin; with `tenant=platform`, only on the nodes labelled `panfs.vdura.com/tenant=platform`:

```bash
helm upgrade --install platform charts/panfs-tenant \
  --namespace csi-platform --create-namespace \
  --set realm.api="${REALM_API}" \
  --set realm.token="$(cat platform.token)" --wait
```

Before you use this on a production realm, read [Options](#options): `realm.insecureSkipTLSVerify=true` is for
test realms only, and Pod Security can block the tenant network. The [tenant chart readme](../charts/panfs-tenant/Readme.md)
lists all its values.

<details>
<summary><b>3.1.2 With the Makefile</b></summary>

```bash
export USE_HELM=true                      # true uses the Helm charts, false the plain manifests
export TENANT_NODE_SELECTOR="panfs.vdura.com/tenant=${TENANT_NAMESPACE}"  # the nodes of the tenant
export REALM_INSECURE_SKIP_TLS_VERIFY=true  # test realms only; see Options

make deploy-tenant
```

The Makefile names the `PanfsTenant` after the namespace, turns the tenant network on, and creates the namespace
with the Pod Security level `privileged`. The [Tenant guide](./Tenant.md) describes `make deploy-tenant` in detail.

</details>

<details>
<summary><b>3.1.3 With kubectl</b></summary>

```bash
kubectl create namespace "${TENANT_NAMESPACE}"
kubectl label namespace "${TENANT_NAMESPACE}" pod-security.kubernetes.io/enforce=privileged

kubectl -n "${TENANT_NAMESPACE}" create secret generic "${TENANT_NAMESPACE}-realm" \
  --from-literal=api="${REALM_API}" --from-literal=token="${REALM_TOKEN}" \
  --from-literal=insecure_skip_tls_verify=true
sed -e "s|<NAME>|${TENANT_NAMESPACE}|" \
    -e "s|<TENANT_NAMESPACE>|${TENANT_NAMESPACE}|" \
    -e "s|<SECRET_NAME>|${TENANT_NAMESPACE}-realm|" \
    -e "s|<LABEL_KEY>: <LABEL_VALUE>|panfs.vdura.com/tenant: ${TENANT_NAMESPACE}|" \
    deploy/k8s/tenant/template-panfstenant.yaml > "panfstenant-${TENANT_NAMESPACE}.yaml"
kubectl apply -f "panfstenant-${TENANT_NAMESPACE}.yaml"
kubectl -n "${TENANT_NAMESPACE}" wait panfstenant/"${TENANT_NAMESPACE}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
```

Keep the filled-in file: the uninstall deletes the `PanfsTenant` with it. The comments in the template describe the
optional fields.

</details>

### 3.2 Install a StorageClass of the tenant

Once per StorageClass, after 3.1. A tenant can have several StorageClasses, for example with different volume
settings; the [StorageClass guide](./StorageClass.md) describes the settings. Each one is a `PanfsStorageClass` in
the namespace of the tenant, from which the operator creates the StorageClass.
A tenant without node labels mounts its volumes on every node, including the nodes of other tenants; see
[Keep a tenant off the nodes of another tenant](./StorageClass.md#keep-a-tenant-off-the-nodes-of-another-tenant).

```bash
STORAGE_CLASS_NAME=csi-panfs-storage-class  # one name per StorageClass: StorageClass names are cluster-wide
```

Install it in one of three ways. Each waits until the phase of the `PanfsStorageClass` is `Ready`.

#### 3.2.1 With Helm

```bash
# The name of the release is the name of the StorageClass
helm upgrade --install "${STORAGE_CLASS_NAME}" charts/panfs-storageclass \
  --namespace "${TENANT_NAMESPACE}" --set default=false --wait
kubectl -n "${TENANT_NAMESPACE}" wait panfsstorageclass/"${STORAGE_CLASS_NAME}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
```

The [StorageClass chart readme](../charts/panfs-storageclass/Readme.md) lists all its values.

<details>
<summary><b>3.2.2 With the Makefile</b></summary>

```bash
export STORAGE_CLASS_NAME

make deploy-storageclass
```

The Makefile makes the StorageClass the default one of the cluster; set `SET_STORAGECLASS_DEFAULT=false` for every
further StorageClass.

</details>

<details>
<summary><b>3.2.3 With kubectl</b></summary>

```bash
sed -e "s|<STORAGE_CLASS_NAME>|${STORAGE_CLASS_NAME}|" \
    -e "s|<NAMESPACE>|${TENANT_NAMESPACE}|" \
    deploy/k8s/storage-class/template-panfsstorageclass.yaml > "panfsstorageclass-${STORAGE_CLASS_NAME}.yaml"
kubectl apply -f "panfsstorageclass-${STORAGE_CLASS_NAME}.yaml"
kubectl -n "${TENANT_NAMESPACE}" wait panfsstorageclass/"${STORAGE_CLASS_NAME}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
```

Keep the filled-in file: the uninstall deletes the `PanfsStorageClass` with it.

</details>

### 3.3 Check the StorageClass with a demo pod

The `PanfsTenant` and the `PanfsStorageClass` are `Ready`, and the StorageClass exists. The demo is a claim of the
StorageClass `csi-panfs-storage-class` and a pod that mounts it. They run in the namespace `default`, not in the
namespace of the tenant: workloads in any namespace use the StorageClass, and the volume belongs to the tenant of the
StorageClass. For a StorageClass of another name, change `storageClassName` in the file. The pod writes to the volume
and reads back `hello`.

```bash
kubectl -n "${TENANT_NAMESPACE}" get panfstenant,panfsstorageclass
kubectl get storageclass "${STORAGE_CLASS_NAME}"

kubectl apply -f examples/k8s/dynamic-provisioning/single-pod.yaml
kubectl wait pod/single-pod --for=condition=Ready --timeout=5m
kubectl get pvc,pod -o wide
kubectl exec single-pod -- sh -c 'echo hello > /data-1/f && cat /data-1/f'
```

Delete the demo with `kubectl delete -f examples/k8s/dynamic-provisioning/single-pod.yaml`; the driver then deletes
its volume. More workloads are in the [Usage guide](./Readme.md).

## If a step fails

If the phase of the `PanfsTenant` or the `PanfsStorageClass` does not become `Ready`, its status and its events say
why:

```bash
kubectl -n "${TENANT_NAMESPACE}" describe panfstenant,panfsstorageclass
kubectl -n "${TENANT_NAMESPACE}" get events --sort-by=.lastTimestamp
```

The [Tenant guide](./Tenant.md) and the [StorageClass guide](./StorageClass.md) explain the checks and the usual
failures. [Troubleshooting](./Troubleshooting.md) covers the driver and the mounts. `make status` shows which parts
are deployed and ready.

## Options

- **Pod Security:** the node pods of the tenant network need the Pod Security level `privileged`. On a cluster
  that enforces Pod Security, label the namespace of the tenant before the tenant is installed; see the
  [Tenant guide requirements](./Tenant.md#requirements).
  The Makefile and kubectl ways of [3.1](#31-install-the-tenant) do this.
- **TLS:** `insecureSkipTLSVerify` is for test realms only: a host that poses as the realm can read the token.
  Leave out the setting when the system trust store of the driver containers trusts the realm certificate.
  For a certificate that a private CA signed, add the CA: `--set-file realm.caCert=<CA_CERT_FILE>` with Helm,
  `REALM_CA_CERT` with the Makefile, or the Secret key `ca_cert` with kubectl.
  See [TLS to PanAPI](./Overview.md#tls-to-panapi).
- **Token out of the Helm values:** Helm stores the values of a release in the cluster. To keep the token out of
  them, create a Secret such as `<TENANT_NAMESPACE>-realm` and name it with `existingSecret`;
  see [Deploy a tenant](./Tenant.md#2-install-the-tenant-chart).
- **Single-tenant mode:** install the tenant chart without `network.enabled`: the nodes reach the realm over their
  own network, and the operator starts no pods; see [Single-tenant mode](./Overview.md#single-tenant-mode).
  A StorageClass chart in the same namespace needs no credentials, as with a tenant network.

## Uninstall

Remove the parts in the reverse order of the installation: the StorageClasses and the tenants first, then the
driver and the operator.
The variables are the ones of the sections above.

> **Warning:** when a claim is deleted, the driver deletes its PanFS volume and the data on it, if the reclaim policy
> of the StorageClass is `Delete` (the default). Back up the data first; see
> [Claims and volumes](./Volumes.md).

### Remove a StorageClass

First find the volumes of the driver, and delete the workloads and the claims that use the StorageClass:

```bash
kubectl get pv -o jsonpath='{.items[?(@.spec.csi.driver=="com.vdura.csi.panfs")].metadata.name}'
```

Then remove it:

```bash
# Installed with Helm
helm uninstall "${STORAGE_CLASS_NAME}" --namespace "${TENANT_NAMESPACE}" --wait

# Installed with the Makefile
make uninstall-storageclass

# Installed with kubectl
kubectl delete -f "panfsstorageclass-${STORAGE_CLASS_NAME}.yaml"
```

### Remove a tenant

Do this after the last StorageClass of the tenant is removed, while the operator still runs, so that it takes the
nodes off the tenant network.

```bash
# Installed with Helm: the release waits until the nodes are off the tenant network
helm uninstall "${TENANT_NAMESPACE}" --namespace "${TENANT_NAMESPACE}" --wait

# Installed with the Makefile
make uninstall-tenant

# Installed with kubectl
kubectl delete -f "panfstenant-${TENANT_NAMESPACE}.yaml" --wait

# All ways: the namespace, and the label of the nodes
kubectl delete namespace "${TENANT_NAMESPACE}" --ignore-not-found
kubectl label nodes -l panfs.vdura.com/tenant="${TENANT_NAMESPACE}" panfs.vdura.com/tenant-
```

The realm tenant, its subnet and the service account stay on the realm; the realm administrator removes them
when they are no longer needed.

### Remove the driver and the operator

Do this after the last tenant is removed.

```bash
# Installed with Helm: Helm does not delete the resource definitions of the operator
helm uninstall csi-panfs --namespace csi-panfs --wait
kubectl delete crd panfstenants.panfs.vdura.com panfsstorageclasses.panfs.vdura.com

# Installed with the Makefile: it stops while PersistentVolumes of the driver exist.
# It first deletes the PanfsStorageClass and PanfsTenant objects that are left, then the driver, then the CRDs.
make uninstall-csi-driver

# Installed with kubectl: this deletes the operator and the resource definitions too
kubectl delete -f csi-panfs.yaml

# All ways: the node label that the driver sets, and the namespace
kubectl label nodes --all node.kubernetes.io/csi-driver.panfs.ready-
kubectl delete namespace csi-panfs
```

### Remove the cluster prerequisites

If nothing else uses them, remove KMM and cert-manager, the reverse of [section 1](#1-prepare-the-cluster):

```bash
make uninstall-k8s-prereq
```
