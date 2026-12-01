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

This guide goes from an empty cluster to a pod that writes to a PanFS volume of a new tenant.

- Steps 1 to 6 prepare the realm with `panctl`. They need the platform administrator of the realm.
- Steps 7 and 8 prepare the cluster.
- Step 9 labels the nodes of the tenant and installs the driver, the PanFS Tenant operator, the tenant and the
  StorageClass. Choose one way:
  [Helm](#step-9a-install-with-helm), [the Makefile](#step-9b-install-with-the-makefile) or
  [kubectl and plain manifests](#step-9c-install-with-kubectl). Helm is the main way.
- Step 10 runs a demo workload.

Run the steps in one shell, from the root of this repository: later steps use the variables of earlier ones.
Replace each `<PLACEHOLDER>`; the other values are examples.

```mermaid
flowchart LR
    R["1-6. Realm:<br/>tenant, storage set, subnet,<br/>service account, token"] --> C["7-8. Cluster:<br/>cert-manager, KMM,<br/>namespace, pull Secret"]
    C --> I["9. Node labels, driver,<br/>operator, tenant, StorageClass"]
    I --> W["10. Demo workload"]
```

## Contents

- [Prerequisites](#prerequisites)
- [PanFS realm requirements](#panfs-realm-requirements)
- [Prepare the realm](#prepare-the-realm) (steps 1 to 6)
- [Prepare the cluster](#prepare-the-cluster) (steps 7 and 8)
- [Install](#install) (step 9: Helm, Makefile or kubectl)
- [Step 10: Run a demo workload](#step-10-run-a-demo-workload)
- [If a step fails](#if-a-step-fails)
- [Options](#options): Pod Security, TLS, the token out of the Helm values, a realm without a tenant network
- [Uninstall](#uninstall)

## Prerequisites

| Need               | Details                                                                                                                                              |
|:-------------------|:-----------------------------------------------------------------------------------------------------------------------------------------------------|
| Kubernetes         | Version 1.30.1 or later, with cluster-admin rights                                                                                                   |
| Tools              | [kubectl](https://kubernetes.io/docs/tasks/tools/); [Helm 4](https://helm.sh/docs/intro/install/) for Helm and the Makefile; `make` for the Makefile |
| `panctl`           | The command-line client of PanAPI. The PanFS realm publishes it: download it from your realm                                                         |
| Nodes              | A Linux kernel that the PanFS kernel module supports; containerd, CRI-O or Docker                                                                    |
| Network            | The ports that PanFS uses are open between the nodes and the realm (see the PanFS docs)                                                              |
| Container registry | Access to the registry that holds the PanFS DFC (kernel client) images                                                                               |

## PanFS realm requirements

The driver talks to the realm through PanAPI over HTTPS (or HTTP, when the address starts with `http://`).

- **Service account token:** a token of a PanAPI service account. The driver works inside the tenant of the token.
- **Storage set:** at least one storage set is assigned to the tenant.
- **Tenant network:** a volume of a tenant is reachable only from the network of that tenant. The
  [PanFS Tenant operator](./Tenant.md) attaches the nodes that you label to that network.
- **Permissions of the token:** the realm role `csi-driver` (step 5) grants them, all for the tenant of the token.
  [Permissions per operation](./Overview.md#permissions-per-operation) lists them.

Steps 1 to 6 create a tenant, a service account and a token that meet these requirements.
If your realm administrator gives you a tenant and a token, set `REALM_API`, `TENANT_NAMESPACE` and `REALM_TOKEN`,
and go to [step 7](#step-7-install-cert-manager-and-the-kmm-engine).

## Prepare the realm

### Step 1: Log in to the realm

Log in as the platform administrator. `panctl` asks for the password, or reads `PANCTL_PASSWORD`.

```bash
export REALM_API="<REALM_API>"            # PanAPI address: a host name, or a full https:// or http:// URL

panctl auth login "${REALM_API}" --username=platform/admin
```

### Step 2: Create the tenant

```bash
export TENANT_NAMESPACE="<TENANT_NAMESPACE>"  # name of the realm tenant, and the Kubernetes namespace of the tenant
TENANT_ADMIN_EMAIL="<TENANT_ADMIN_EMAIL>"     # contact email address of the tenant

panctl tenants create --name="${TENANT_NAMESPACE}" --display-name="${TENANT_NAMESPACE}" \
  --email="${TENANT_ADMIN_EMAIL}"
```

### Step 3: Assign a storage set to the tenant

The volumes of the tenant live on its storage sets. Without a storage set, the driver cannot create volumes.
Use a storage set and a quota of your realm.

```bash
STORAGESET_ID=1                           # realm storage set that holds the volumes of the tenant
TENANT_QUOTA=100GB                        # space of the tenant on that storage set

panctl tenants assign-storagesets --tenant="${TENANT_NAMESPACE}" \
  --storageset-id="${STORAGESET_ID}" --quota="${TENANT_QUOTA}"
```

### Step 4: Create the subnet of the tenant

The tenant network of the nodes uses this subnet. Use addresses that are free in your realm, then wait until the
tenant is active.

```bash
SUBNET_CIDR=192.168.0.0/16                # address range of the tenant subnet
SUBNET_GATEWAY=192.168.0.1                # gateway of the tenant subnet
SUBNET_SEGMENT_ID="<VNI>"                 # network segment of the tenant subnet: a VXLAN VNI or a VLAN ID

panctl subnets create --tenant="${TENANT_NAMESPACE}" --name="subnet-${TENANT_NAMESPACE}" \
  --cidr="${SUBNET_CIDR}" --gateway="${SUBNET_GATEWAY}" \
  --segment-id="${SUBNET_SEGMENT_ID}"
panctl tenants get "${TENANT_NAMESPACE}" -o jsonpath='{.tenant.status}' \
  --wait-for=active --wait-timeout=600
```

### Step 5: Create the service account of the driver

The service account lives in the tenant and has the realm role `csi-driver`.

```bash
panctl service-accounts create --as-tenant-admin="${TENANT_NAMESPACE}" \
  --name=csi-driver --display-name="PanFS CSI Driver"
panctl service-accounts set-roles --as-tenant-admin="${TENANT_NAMESPACE}" \
  --service-account=csi-driver --roles=csi-driver --yes
```

### Step 6: Issue a token

The token is valid for 365 days. Before it expires, issue a new token for the same service account, with `panctl`
or in the realm UI, and put it in the Secret; see
[Token lifetime and rotation](./Overview.md#token-lifetime-and-rotation).

```bash
export REALM_TOKEN=$(panctl service-accounts tokens create --as-tenant-admin="${TENANT_NAMESPACE}" \
  --service-account=csi-driver --name=csi-driver-365d --expires-in-days=365 \
  -o jsonpath='{.token}')
```

## Prepare the cluster

### Step 7: Install cert-manager and the KMM engine

The PanFS kernel module of the DFC is loaded through KMM, and KMM needs cert-manager.
`make deploy-k8s-prereq` does the same.

```bash
helm repo add jetstack https://charts.jetstack.io --force-update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --version v1.18.2 --set crds.enabled=true --wait
kubectl apply --server-side -k \
  "https://github.com/kubernetes-sigs/kernel-module-management/config/default?ref=v2.7.0"
```

### Step 8: Create the namespace and the pull Secret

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

## Install

Choose one of the three ways. Each installs the same four parts, in this order: the CSI driver, the PanFS Tenant
operator, the tenant (its realm Secret and its `PanfsNetwork`), and the StorageClass. The
[charts readme](../charts/Readme.md) says what each part creates.

All three ways need the nodes of the tenant labelled first. The `PanfsNetwork` of the tenant selects its nodes with
the label `panfs.vdura.com/tenant=<TENANT_NAMESPACE>`, where `TENANT_NAMESPACE` is the realm tenant of
[step 2](#step-2-create-the-tenant). Put it only on nodes in `kmm.selector` of the driver chart
(by default, nodes with `node-role.kubernetes.io/worker`), where KMM loads the PanFS module;
see [Node labels](./Troubleshooting.md#node-labels).

```bash
NODES="<NODE_1> <NODE_2>"                 # worker nodes that mount volumes of the tenant

# The operator attaches these nodes to the tenant network; only they can mount volumes of the tenant.
# No quotes around ${NODES}: one argument per node.
kubectl label nodes ${NODES} panfs.vdura.com/tenant="${TENANT_NAMESPACE}"
```

### Step 9a: Install with Helm

```bash
# The CSI driver
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set dfc.version="${DFC_VERSION}" \
  --set dfc.privateRegistry="${DFC_REGISTRY}" \
  --set "imagePullSecrets[0]=${IMAGE_PULL_SECRET_NAME}"

# The PanFS Tenant operator: it serves PanfsNetwork and PanfsStorageClass
helm upgrade --install panfs-tenant-operator charts/panfs-tenant-operator \
  --namespace csi-panfs --wait

# The tenant: the realm Secret and the PanfsNetwork, which attaches the labelled nodes to the tenant network.
# The name of the release is the name of the PanfsNetwork.
helm upgrade --install "${TENANT_NAMESPACE}" charts/panfs-tenant \
  --namespace "${TENANT_NAMESPACE}" --create-namespace \
  --set realm.api="${REALM_API}" --set realm.insecureSkipTLSVerify=true \
  --set realm.token="${REALM_TOKEN}" \
  --set "nodeSelector.panfs\.vdura\.com/tenant=${TENANT_NAMESPACE}" --wait
kubectl -n "${TENANT_NAMESPACE}" wait panfsnetwork/"${TENANT_NAMESPACE}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m

# The StorageClass: the chart creates a PanfsStorageClass, and the operator creates the StorageClass from it.
# The name of the release is the name of the StorageClass.
helm upgrade --install csi-panfs-storage-class charts/panfs-storageclass \
  --namespace "${TENANT_NAMESPACE}" --set default=false --wait
kubectl -n "${TENANT_NAMESPACE}" wait panfsstorageclass/csi-panfs-storage-class \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
kubectl get storageclass csi-panfs-storage-class
```

Before you use this on a production realm, read [Options](#options): `realm.insecureSkipTLSVerify=true` is for
test realms only, and Pod Security can block the tenant network. The readme of each chart lists all its values:
[driver](../charts/panfs-csi-driver/Readme.md), [operator](../charts/panfs-tenant-operator/Readme.md),
[tenant](../charts/panfs-tenant/Readme.md), [StorageClass](../charts/panfs-storageclass/Readme.md).

### Step 9b: Install with the Makefile

`make deploy-csi-all` checks every setting first, then deploys the four parts and waits until each one is ready.
It reads the variables that steps 1 to 8 exported. `make help` lists all targets and variables; the
[scripts](../scripts) do the work.

```bash
export USE_HELM=true                      # true uses the Helm charts, false the plain manifests
export TENANT_NODE_SELECTOR="panfs.vdura.com/tenant=${TENANT_NAMESPACE}"  # the nodes of the tenant
export REALM_INSECURE_SKIP_TLS_VERIFY=true  # test realms only; see Options

make deploy-csi-all
make status
```

The Makefile names the `PanfsNetwork` after the namespace, creates the namespace with the Pod Security level
`privileged`, and makes `csi-panfs-storage-class` the default StorageClass. To change that, set
`STORAGE_CLASS_NAME` and `SET_STORAGECLASS_DEFAULT`. The [Tenant guide](./Tenant.md) and the
[StorageClass guide](./StorageClass.md) describe `make deploy-tenant` and `make deploy-storageclass` in detail.

### Step 9c: Install with kubectl

The folder [deploy/k8s](../deploy/k8s/Readme.md) holds plain manifests, rendered from the charts. Fill in a copy of
each template, then apply it.

```bash
# The CSI driver (with KMM and SELinux support; deploy/k8s/Readme.md lists the other variants)
sed -e "s|<PANFS_DFC_KMM_PRIVATE_REGISTRY>|${DFC_REGISTRY}|g" \
    -e "s|<DFC_RELEASE_VERSION>|${DFC_VERSION}|g" \
    -e "s|<IMAGE_PULL_SECRET_NAME>|${IMAGE_PULL_SECRET_NAME}|g" \
    deploy/k8s/csi-driver/template-csi-panfs.yaml > csi-panfs.yaml
kubectl apply -f csi-panfs.yaml
kubectl -n csi-panfs rollout status daemonset/csi-panfs-node

# The PanFS Tenant operator and its resource definitions
kubectl apply --server-side -f deploy/k8s/tenant-operator/panfs-tenant-operator.yaml
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator

# The tenant: its namespace, the realm Secret and the PanfsNetwork
kubectl create namespace "${TENANT_NAMESPACE}"
kubectl label namespace "${TENANT_NAMESPACE}" pod-security.kubernetes.io/enforce=privileged
kubectl -n "${TENANT_NAMESPACE}" create secret generic "${TENANT_NAMESPACE}-realm" \
  --from-literal=api="${REALM_API}" --from-literal=token="${REALM_TOKEN}" \
  --from-literal=insecure_skip_tls_verify=true
sed -e "s|<NAME>|${TENANT_NAMESPACE}|" \
    -e "s|<TENANT_NAMESPACE>|${TENANT_NAMESPACE}|" \
    -e "s|<SECRET_NAME>|${TENANT_NAMESPACE}-realm|" \
    -e "s|<LABEL_KEY>: <LABEL_VALUE>|panfs.vdura.com/tenant: ${TENANT_NAMESPACE}|" \
    deploy/k8s/tenant-operator/template-panfsnetwork.yaml > panfsnetwork.yaml
kubectl apply -f panfsnetwork.yaml
kubectl -n "${TENANT_NAMESPACE}" wait panfsnetwork/"${TENANT_NAMESPACE}" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m

# The StorageClass
sed -e "s|<STORAGE_CLASS_NAME>|csi-panfs-storage-class|" \
    -e "s|<NAMESPACE>|${TENANT_NAMESPACE}|" \
    deploy/k8s/storage-class/template-panfsstorageclass.yaml > panfsstorageclass.yaml
kubectl apply -f panfsstorageclass.yaml
kubectl -n "${TENANT_NAMESPACE}" wait panfsstorageclass/csi-panfs-storage-class \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
kubectl get storageclass csi-panfs-storage-class
```

Keep the filled-in files: the uninstall deletes the objects with them. The comments in each template describe the
optional fields.

## Step 10: Run a demo workload

A claim of `csi-panfs-storage-class` and a pod that mounts it, in the namespace `default`.

```bash
kubectl apply -f examples/k8s/dynamic-provisioning/single-pod.yaml
kubectl wait pod/single-pod --for=condition=Ready --timeout=5m
kubectl get pvc,pod -o wide
kubectl exec single-pod -- sh -c 'echo hello > /data-1/f && cat /data-1/f'
```

More workloads are in the [Usage guide](./Readme.md).

## If a step fails

If the phase of the `PanfsNetwork` or the `PanfsStorageClass` does not become `Ready`, its status and its events say
why:

```bash
kubectl -n "${TENANT_NAMESPACE}" describe panfsnetwork,panfsstorageclass
kubectl -n "${TENANT_NAMESPACE}" get events --sort-by=.lastTimestamp
```

The [Tenant guide](./Tenant.md) and the [StorageClass guide](./StorageClass.md) explain the checks and the usual
failures. [Troubleshooting](./Troubleshooting.md) covers the driver and the mounts. `make status` shows which parts
are deployed and ready.

## Options

- **Pod Security:** the node pods of the tenant network need the Pod Security level `privileged`. On a cluster
  that enforces Pod Security, label the namespace of the tenant before the tenant is installed; see the
  [Tenant guide requirements](./Tenant.md#requirements). The Makefile and step 9c do this.
- **TLS:** `insecureSkipTLSVerify` is for test realms only: a host that poses as the realm can read the token.
  Leave out the setting when the system trust store of the driver containers trusts the realm certificate.
  For a certificate that a private CA signed, add the CA: `--set-file realm.caCert=<CA_CERT_FILE>` with Helm,
  `REALM_CA_CERT` with the Makefile, or the Secret key `ca_cert` with kubectl.
  See [TLS to PanAPI](./Overview.md#tls-to-panapi).
- **Token out of the Helm values:** Helm stores the values of a release in the cluster. To keep the token out of
  them, create the Secret `<TENANT_NAMESPACE>-realm` and name it with `existingSecret`;
  see [Deploy a tenant](./Tenant.md#2-install-the-tenant-chart).
- **A realm without a tenant network:** leave out the tenant and name a Secret in the StorageClass;
  see [Without a tenant network](./StorageClass.md#without-a-tenant-network).

## Uninstall

Remove the parts in the reverse order of the installation. The variables are the ones of the steps above.

> **Warning:** when a claim is deleted, the driver deletes its PanFS volume and the data on it, if the reclaim policy
> of the StorageClass is `Delete` (the default). Back up the data first.

First find the volumes of the driver, and delete the workloads and the claims that use them:

```bash
kubectl get pv -o jsonpath='{.items[?(@.spec.csi.driver=="com.vdura.csi.panfs")].metadata.name}'
```

**Installed with Helm:**

```bash
# The StorageClass and the tenant, while the operator still runs.
# The tenant release waits until the nodes are off the tenant network.
helm uninstall csi-panfs-storage-class --namespace "${TENANT_NAMESPACE}" --wait
helm uninstall "${TENANT_NAMESPACE}" --namespace "${TENANT_NAMESPACE}" --wait
kubectl delete namespace "${TENANT_NAMESPACE}"

# The operator and its resource definitions (Helm does not delete them)
helm uninstall panfs-tenant-operator --namespace csi-panfs --wait
kubectl delete crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com

# The driver, the node label that the driver sets, and the namespace
helm uninstall csi-panfs --namespace csi-panfs --wait
kubectl label nodes --all node.kubernetes.io/csi-driver.panfs.ready-
kubectl delete namespace csi-panfs
```

**Installed with the Makefile:** `make uninstall-csi-all`, with the same variables. It stops while PersistentVolumes
of the driver exist.

**Installed with kubectl:** delete with the filled-in files, while the operator still runs, so that it cleans up
the nodes:

```bash
kubectl delete -f panfsstorageclass.yaml
kubectl delete -f panfsnetwork.yaml --wait
kubectl delete namespace "${TENANT_NAMESPACE}"
kubectl delete -f deploy/k8s/tenant-operator/panfs-tenant-operator.yaml
kubectl delete -f csi-panfs.yaml
kubectl label nodes --all node.kubernetes.io/csi-driver.panfs.ready-
kubectl delete namespace csi-panfs
```

You can then remove KMM and cert-manager (`make uninstall-k8s-prereq`), if nothing else uses them. Remove the label
`panfs.vdura.com/tenant` from the nodes. The realm tenant, its subnet and the service account stay on the realm;
remove them with `panctl` when you no longer need them.
