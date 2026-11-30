## VDURA PanFS Container Storage Interface Driver

The official CSI driver that connects **PanFS** storage to Kubernetes.

[![Driver deployment](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/main.yaml/badge.svg)](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/main.yaml)
[![Vulnerability Scan](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/vulnerability.yaml/badge.svg)](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/vulnerability.yaml)

## In short

- An application in Kubernetes asks for storage with a PersistentVolumeClaim. The driver creates a PanFS volume
  for it on the PanFS realm and mounts the volume into the pod.
- The driver talks to the realm through **PanAPI**, the REST API of the realm, with a service account token.
- One realm can serve many **tenants**. The PanFS Tenant operator puts the nodes of a tenant on the network of that
  tenant and creates its StorageClass.

```mermaid
flowchart LR
    app["Application pod"] --> pvc["PersistentVolumeClaim"]
    pvc --> sc["StorageClass"]
    sc --> drv["PanFS CSI driver"]
    op["PanFS Tenant operator"] -. "creates" .-> sc
    op -. "tenant network" .-> node["Kubernetes node<br/>(PanFS client)"]
    drv -- "PanAPI: create, expand, delete" --> realm[("PanFS realm")]
    node -- "data: mount" --> realm
```

## Documentation

| Document                                                          | Read it to                                                                  |
|:------------------------------------------------------------------|:----------------------------------------------------------------------------|
| [Overview](./docs/Overview.md)                                    | Understand the architecture: components, flows, network, permissions        |
| [Installation with Helm](#installation-with-helm)                 | Install the whole solution, from an empty cluster to a mounted volume       |
| [Usage Guide](./docs/Usage-Guide.md)                              | Run workloads with PanFS volumes: dynamic and static provisioning           |
| [Tenant Guide](./docs/Tenant-Guide.md)                            | Set up the PanFS Tenant operator and the network of a tenant, and fix it    |
| [StorageClass Guide](./docs/StorageClass-Guide.md)                | Create a StorageClass with `PanfsStorageClass`, and fix it                  |
| [KMM](./docs/KMM.md)                                              | Load the PanFS kernel module on the nodes with Kernel Module Management     |
| [SELinux](./docs/SELinux.md)                                      | Run the driver on nodes with SELinux                                        |
| [Upgrade](./docs/Upgrade.md)                                      | Upgrade the driver and the charts                                           |
| [Troubleshooting](./docs/Troubleshooting.md)                      | Find the cause of a problem, and collect data for VDURA Technical Support   |
| [Helm charts](./charts/Readme.md)                                 | See what each chart installs, and in which order                            |
| [Driver chart](./charts/panfs-csi-driver/Readme.md)               | Reference: values of the driver chart                                       |
| [Tenant Operator chart](./charts/panfs-tenant-operator/Readme.md) | Reference: values, and the fields of `PanfsNetwork` and `PanfsStorageClass` |
| [Tenant chart](./charts/panfs-tenant/Readme.md)                   | Reference: values of the chart for one tenant                               |
| [StorageClass chart](./charts/panfs-storageclass/Readme.md)       | Reference: values and PanFS volume parameters                               |
| [Plain manifests](./deploy/k8s/Readme.md)                         | Install without Helm                                                        |

## Contents

* [In short](#in-short)
* [Documentation](#documentation)
* [Capabilities](#capabilities)
* [Compatibility](#compatibility)
* [Getting started](#getting-started)
  * [Prerequisites](#prerequisites)
  * [PanFS Realm Requirements](#panfs-realm-requirements)
  * [Installation with Helm](#installation-with-helm)
  * [Other ways to install](#other-ways-to-install)
* [Deploying Workloads](#deploying-workloads)
* [Uninstallation](#uninstallation)
* [Development](#development)

## Capabilities

| Area                    | What the driver does                                                                     |
|:------------------------|:-----------------------------------------------------------------------------------------|
| CSI services            | Identity, Controller (`CreateVolume`, `DeleteVolume`, `ControllerExpandVolume`) and Node |
| Volume expansion        | Grows a volume while a pod uses it                                                       |
| Quotas and layouts      | Soft and hard quotas; PanFS layouts such as `raid6+`, `raid5+`, `raid10+`                |
| Static provisioning     | A PersistentVolume can name an existing PanFS volume, or a directory inside it           |
| Topology                | The pods of a tenant volume run only on nodes of the tenant network                      |
| Mount options           | Custom PanFS mount options in the `mountOptions` of a PersistentVolume                   |
| StorageClass parameters | Storage set, layout and more: see [PanFS Specific Volume Parameters][volume-parameters]  |

Volume encryption is not supported with PanAPI.

[volume-parameters]: ./charts/panfs-storageclass/Readme.md#panfs-specific-volume-parameters

## Compatibility

| PanFS CSI Version | Kubernetes Version | CSI Spec Version |
|:------------------|:-------------------|:-----------------|
| **1.0.0**         | 1.30.1+            | 1.7.0            |
| **1.0.1+**        | 1.30.1+            | 1.11.0           |
| **1.1.0**         | 1.30.1+            | 1.11.0           |
| **1.2.0**         | 1.30.1+            | 1.11.0           |
| **1.2.1**         | 1.30.1+            | 1.11.0           |
| **1.2.2**         | 1.30.1+            | 1.11.0           |
| **1.2.3**         | 1.30.1+            | 1.11.0           |
| **1.2.4**         | 1.30.1+            | 1.11.0           |
| **1.2.5**         | 1.30.1+            | 1.11.0           |
| **1.2.6**         | 1.30.1+            | 1.14.0           |
| **2.0.0**         | 1.30.1+            | 1.14.0           |

## Getting started

### Prerequisites

| Need               | Details                                                                                                                             |
|:-------------------|:------------------------------------------------------------------------------------------------------------------------------------|
| Kubernetes         | Version 1.30.1 or later, with cluster-admin rights                                                                                  |
| Tools              | [kubectl](https://kubernetes.io/docs/tasks/tools/), [Helm 4](https://helm.sh/docs/intro/install/), and `panctl` for the realm steps |
| `panctl`           | The command-line client of PanAPI. The PanFS realm publishes it                                                                     |
| Nodes              | A Linux kernel that the PanFS kernel module supports; containerd, CRI-O or Docker                                                   |
| Network            | The ports that PanFS uses are open between the nodes and the realm (see the PanFS docs)                                             |
| Container registry | Access to the registry that holds the PanFS DFC (kernel client) images                                                              |

### PanFS Realm Requirements

The driver talks to the realm through PanAPI over HTTPS (or HTTP, when the address starts with `http://`).
It does not use SSH.

- **Service account token:** a token of a PanAPI service account. The driver works inside the tenant of the token.
- **Storage set:** at least one storage set is assigned to the tenant.
- **Tenant network:** a volume of a tenant is reachable only from the network of that tenant. The
  [PanFS Tenant operator](./docs/Tenant-Guide.md) attaches the nodes that you label to that network.
- **Permissions of the token,** all for its own tenant:

| Permission                                       | Used for                                      |
|:-------------------------------------------------|:----------------------------------------------|
| Read the tenant and its storage set assignments  | Choosing the storage set of a new volume      |
| List, read, create, update and delete volumes    | Volume provisioning, expansion and deletion   |
| List subnets, read the mount recipe of a subnet  | Finding the address that the nodes mount from |
| List, read, create and delete subnet attachments | Attaching the nodes (tenant operator)         |

When the token may not read the subnets, the volume is still created, and the nodes mount from the host of the
PanAPI address.
The [Overview](./docs/Overview.md) lists the permissions per driver operation.

### Installation with Helm

This guide goes from an empty cluster to a pod that writes to a PanFS volume of a new tenant.
It sets up the realm side with `panctl` and the cluster side with Helm, from the root of this repository.
Run the steps in one shell: later steps use the variables of earlier ones.
Replace each `<PLACEHOLDER>`; the other values are examples.

`panctl` is the command-line client of PanAPI. The PanFS realm publishes it: download it from your realm.
The realm steps (4 to 9) need the platform administrator of the realm.

#### Step 1: Install cert-manager and the KMM engine

The PanFS kernel module of the DFC is loaded through KMM, and KMM needs cert-manager.

```bash
helm repo add jetstack https://charts.jetstack.io --force-update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --version v1.18.2 --set crds.enabled=true --wait
kubectl apply -k \
  https://github.com/kubernetes-sigs/kernel-module-management/config/default
```

#### Step 2: Deploy the CSI driver

Create the namespace of the driver and the Secret that pulls the DFC images, then install the driver chart.

```bash
REGISTRY="<REGISTRY>"                     # container registry that holds the DFC images
REGISTRY_USER="<REGISTRY_USER>"           # user of that registry
REGISTRY_PASSWORD="<REGISTRY_PASSWORD>"   # password of that user
PULL_SECRET="<PULL_SECRET_NAME>"          # name of the Secret that pulls the DFC images
DFC_REGISTRY="<DFC_REGISTRY>"             # registry path of the DFC images, for example <REGISTRY>/<PROJECT>
DFC_VERSION="<DFC_VERSION>"               # DFC release version

kubectl create namespace csi-panfs --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret docker-registry "${PULL_SECRET}" \
  --docker-server="${REGISTRY}" \
  --docker-username="${REGISTRY_USER}" \
  --docker-password="${REGISTRY_PASSWORD}" \
  --namespace=csi-panfs --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set dfc.version="${DFC_VERSION}" \
  --set dfc.privateRegistry="${DFC_REGISTRY}" \
  --set "imagePullSecrets[0]=${PULL_SECRET}"
```

#### Step 3: Deploy the PanFS Tenant operator

The operator serves the resources `PanfsNetwork` and `PanfsStorageClass`.

```bash
helm upgrade --install panfs-tenant-operator charts/panfs-tenant-operator \
  --namespace csi-panfs --wait
```

#### Step 4: Log in to the realm

Log in as the platform administrator. `panctl` asks for the password, or reads `PANCTL_PASSWORD`.

```bash
REALM="<REALM_API>"                       # PanAPI address: a host name, or a full https:// or http:// URL

panctl auth login "${REALM}" --username=platform/admin
```

#### Step 5: Create the tenant

```bash
TENANT="<TENANT_NAMESPACE>"               # name of the realm tenant, and the Kubernetes namespace of the tenant
TENANT_ADMIN_EMAIL="<TENANT_ADMIN_EMAIL>" # contact email address of the tenant

panctl tenants create --name="${TENANT}" --display-name="${TENANT}" \
  --email="${TENANT_ADMIN_EMAIL}"
```

#### Step 6: Assign a storage set to the tenant

The volumes of the tenant live on its storage sets. Without a storage set, the driver cannot create volumes.
Use a storage set and a quota of your realm.

```bash
STORAGESET_ID=1                           # realm storage set that holds the volumes of the tenant
TENANT_QUOTA=100GB                        # space of the tenant on that storage set

panctl tenants assign-storagesets --tenant="${TENANT}" \
  --storageset-id="${STORAGESET_ID}" --quota="${TENANT_QUOTA}"
```

#### Step 7: Create the subnet of the tenant

The tenant network of the nodes uses this subnet. Use addresses that are free in your realm, then wait until the
tenant is active.

```bash
SUBNET_CIDR=192.168.0.0/16                # address range of the tenant subnet
SUBNET_GATEWAY=192.168.0.1                # gateway of the tenant subnet
SUBNET_SEGMENT_ID="<VNI>"                 # network segment of the tenant subnet: a VXLAN VNI or a VLAN ID

panctl subnets create --tenant="${TENANT}" --name="subnet-${TENANT}" \
  --cidr="${SUBNET_CIDR}" --gateway="${SUBNET_GATEWAY}" \
  --segment-id="${SUBNET_SEGMENT_ID}"
panctl tenants get "${TENANT}" -o jsonpath='{.tenant.status}' \
  --wait-for=active --wait-timeout=600
```

#### Step 8: Create the service account of the driver

The service account lives in the tenant and has the realm role `csi-driver`.

```bash
panctl service-accounts create --as-tenant-admin="${TENANT}" \
  --name=csi-driver --display-name="PanFS CSI Driver"
panctl service-accounts set-roles --as-tenant-admin="${TENANT}" \
  --service-account=csi-driver --roles=csi-driver --yes
```

#### Step 9: Issue a token

The token is valid for 365 days. Before it expires, issue a new token for the same service account, with `panctl`
or in the realm UI, and put it in the Secret; see
[Token lifetime and rotation](./docs/Overview.md#token-lifetime-and-rotation).

```bash
REALM_TOKEN=$(panctl service-accounts tokens create --as-tenant-admin="${TENANT}" \
  --service-account=csi-driver --name=csi-driver-365d --expires-in-days=365 \
  -o jsonpath='{.token}')
```

#### Step 10: Deploy the tenant

Label the nodes of the tenant, then install the tenant chart. It creates the Secret with the realm connection and
the `PanfsNetwork`, which attaches the labelled nodes to the tenant network.

```bash
NODES="<NODE_1> <NODE_2>"                 # worker nodes that mount volumes of the tenant

# No quotes around ${NODES}: one argument per node
kubectl label nodes ${NODES} panfs.vdura.com/tenant="${TENANT}"
helm upgrade --install "${TENANT}-tenant" charts/panfs-tenant \
  --namespace "${TENANT}" --create-namespace \
  --set realm.api="${REALM}" --set realm.insecureSkipTLSVerify=true \
  --set realm.token="${REALM_TOKEN}" \
  --set "nodeSelector.panfs\.vdura\.com/tenant=${TENANT}" --wait
kubectl -n "${TENANT}" wait panfsnetwork/"${TENANT}-tenant" \
  --for=jsonpath='{.status.phase}'=Ready --timeout=5m
kubectl -n "${TENANT}" get panfsnetwork
```

- **Pod Security:** the node pods of the tenant network need the Pod Security level `privileged`.
  On a cluster that enforces Pod Security, label the namespace before the install:
  `kubectl label namespace "${TENANT}" pod-security.kubernetes.io/enforce=privileged`.
- **TLS:** `realm.insecureSkipTLSVerify=true` is for test realms only. The connection is still encrypted, but the
  identity of the realm is not checked: a host that poses as the realm can read the token. The normal way is to
  verify the realm certificate: leave out `realm.insecureSkipTLSVerify` when the cluster trusts the certificate, or
  add `--set-file realm.caCert=<CA_CERT_FILE>` for a certificate that a private CA signed.
  See [TLS to PanAPI](./docs/Overview.md#tls-to-panapi).
- **Token out of the Helm values:** Helm stores the values of a release in the cluster. To keep the token
  out of them, create the Secret yourself and name it with `existingSecret`:

  ```bash
  kubectl create namespace "${TENANT}" --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n "${TENANT}" create secret generic "${TENANT}-realm" \
    --from-literal=api="${REALM}" --from-literal=token="${REALM_TOKEN}"
  helm upgrade --install "${TENANT}-tenant" charts/panfs-tenant \
    --namespace "${TENANT}" \
    --set existingSecret="${TENANT}-realm" \
    --set "nodeSelector.panfs\.vdura\.com/tenant=${TENANT}" --wait
  ```

  Add the key `ca_cert` with the PEM certificate of the CA, or the key `insecure_skip_tls_verify` with the value
  `"true"` for a test realm, as the TLS note describes.

#### Step 11: Create the StorageClass

The chart creates a `PanfsStorageClass`, and the operator creates the StorageClass from it. The name of the release
is the name of the StorageClass. It uses the Secret of the `PanfsNetwork` in the same namespace.

```bash
helm upgrade --install csi-panfs-storage-class charts/panfs-storageclass \
  --namespace "${TENANT}" --set default=false --wait
kubectl get storageclass csi-panfs-storage-class
```

#### Step 12: Run a demo workload

A claim of `csi-panfs-storage-class` and a pod that mounts it, in the namespace `default`.

```bash
kubectl apply -f examples/k8s/dynamic-provisioning/single-pod.yaml
kubectl wait pod/single-pod --for=condition=Ready --timeout=5m
kubectl get pvc,pod -o wide
kubectl exec single-pod -- sh -c 'echo hello > /data-1/f && cat /data-1/f'
```

#### If a step fails

If the phase of the `PanfsNetwork` or the `PanfsStorageClass` does not become `Ready`, its status and its events say
why: `kubectl -n "${TENANT}" describe panfsnetwork` or `kubectl -n "${TENANT}" describe panfsstorageclass`.
The [Tenant Guide](./docs/Tenant-Guide.md) and the [StorageClass Guide](./docs/StorageClass-Guide.md) explain the checks
and the usual failures. [Troubleshooting](./docs/Troubleshooting.md) covers the driver and the mounts.

### Other ways to install

- **Plain manifests instead of Helm:** see [deploy/k8s/Readme.md](./deploy/k8s/Readme.md).
- **From a checkout, with the Makefile:** `make deploy-csi-all` checks the settings and deploys the whole stack,
  `make uninstall-csi-all` removes it in the reverse order, and `make status` shows what is deployed and ready.
  `make help` lists the targets and their variables; the [scripts](./scripts) do the work.
- **All values of the charts:** see the readmes of the [driver chart](./charts/panfs-csi-driver/Readme.md),
  the [operator chart](./charts/panfs-tenant-operator/Readme.md), the [tenant chart](./charts/panfs-tenant/Readme.md)
  and the [StorageClass chart](./charts/panfs-storageclass/Readme.md).
- **A realm without a tenant network:** leave out the tenant chart and name your own Secret in the StorageClass chart;
  see [Realm without a tenant network](./charts/panfs-storageclass/Readme.md#realm-without-a-tenant-network).

## Deploying Workloads

The [Usage Guide](./docs/Usage-Guide.md) shows how to run workloads with PanFS volumes, with the manifests in
[examples/k8s](./examples/k8s).

## Uninstallation

Remove the parts in the reverse order of the installation. The variables are the ones of the installation guide.

> **Warning:** when a claim is deleted, the driver deletes its PanFS volume and the data on it, if the reclaim policy
> of the StorageClass is `Delete` (the default). Back up the data first.

```bash
# 1. Find the volumes of the driver. Delete the workloads and the claims that use them.
kubectl get pv -o jsonpath='{.items[?(@.spec.csi.driver=="com.vdura.csi.panfs")].metadata.name}'

# 2. Remove the StorageClass and the tenant, while the operator still runs.
#    The tenant release waits until the nodes are off the tenant network.
helm uninstall csi-panfs-storage-class --namespace "${TENANT}" --wait
helm uninstall "${TENANT}-tenant" --namespace "${TENANT}" --wait
kubectl delete namespace "${TENANT}"

# 3. Remove the operator and its resource definitions (Helm does not delete them)
helm uninstall panfs-tenant-operator --namespace csi-panfs --wait
kubectl delete crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com

# 4. Remove the driver, the node label that the driver sets, and the namespace
helm uninstall csi-panfs --namespace csi-panfs --wait
kubectl label nodes --all node.kubernetes.io/csi-driver.panfs.ready-
kubectl delete namespace csi-panfs
```

You can then remove KMM and cert-manager, if nothing else uses them. The realm tenant, its subnet and the service
account stay on the realm; remove them with `panctl` when you no longer need them.
For an installation from plain manifests, delete the objects with the same manifests; see
[deploy/k8s/Readme.md](./deploy/k8s/Readme.md).

## Development

[CONTRIBUTING.md](./CONTRIBUTING.md) describes how to build and test a change.

**Go API documentation.** Browse the documentation of the Go packages with
[pkgsite](https://pkg.go.dev/golang.org/x/pkgsite/cmd/pkgsite):

```bash
go install golang.org/x/pkgsite/cmd/pkgsite@latest
pkgsite -open .
```

**CSI sanity tests.** [csi-sanity](https://github.com/kubernetes-csi/csi-test/tree/master/cmd/csi-sanity) checks the
controller and node services against the CSI specification. `tests/csi_sanity/docker-compose.yaml` starts the plugin
containers and runs the suite. Set `CSI_IMAGE` (the driver image) and `CSI_TEST_IMAGE` (built from
`tests/csi_sanity/Dockerfile`); the Secret and the parameters of the test are in `tests/csi_sanity/secrets.yaml` and
`tests/csi_sanity/parameters.yaml`.

```bash
export CSI_IMAGE=<REGISTRY>/panfs-csi-driver:<TAG>
export CSI_TEST_IMAGE=<REGISTRY>/panfs-csi-sanity:<TAG>
docker compose -f tests/csi_sanity/docker-compose.yaml up --build
```

**Kubernetes end-to-end tests.** `tests/e2e/test-driver.yaml` describes the driver to the external storage tests of
Kubernetes (`e2e.test --storage.testdriver=tests/e2e/test-driver.yaml`), and `tests/e2e/test-sc.yaml` is the
StorageClass that the tests use.
