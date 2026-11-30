## VDURA PanFS Container Storage Interface Driver

The official CSI Driver for integrating **PanFS** storage with Container Orchestration Systems like Kubernetes.

[![Driver deployment](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/main.yaml/badge.svg)](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/main.yaml)
[![Vulnerability Scan](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/vulnerability.yaml/badge.svg)](https://github.com/panasasinc/panfs-container-storage-interface-oss/actions/workflows/vulnerability.yaml)

## Documentation

For more details on specific topics, refer to the following documents:

| Document                                                    | Description                                                                                                                            |
|:------------------------------------------------------------|:---------------------------------------------------------------------------------------------------------------------------------------|
| [Overview](./docs/Overview.md)                              | Architecture of the driver: controller and node services, sidecars, KMM integration, and operational workflow                          |
| [Usage Guide](./docs/Usage-Guide.md)                        | Deploying workloads with PanFS volumes: RWX/RWO deployments, StatefulSets, and static provisioning examples                            |
| [Tenant Operator Guide](./docs/Tenant-Operator-Guide.md)    | Installing, checking and troubleshooting the PanFS Tenant operator, with diagrams of how the charts fit together                       |
| [Tenant Guide](./docs/Tenant-Guide.md)                      | Putting nodes on the network of a PanFS tenant: deployment, checks, and troubleshooting of `PanfsNetwork`                              |
| [StorageClass Guide](./docs/StorageClass-Guide.md)          | Creating a StorageClass with `PanfsStorageClass`: deployment, checks, and troubleshooting from the claim to the mount                  |
| [Tenant Operator](./charts/panfs-tenant-operator/Readme.md) | The operator of the `PanfsNetwork` and `PanfsStorageClass` resources: tenant networks (VXLAN, VLAN), StorageClasses, status and events |
| [Tenant Chart](./charts/panfs-tenant/Readme.md)             | Setting up one PanFS tenant with Helm: the Secret with the realm connection and the `PanfsNetwork` in one release                      |
| [StorageClass Chart](./charts/panfs-storageclass/Readme.md) | Creating a StorageClass with Helm: one `PanfsStorageClass` per release, and the PanFS volume parameters                                |
| [KMM](./docs/KMM.md)                                        | Installing and configuring the Kernel Module Management (KMM) engine to load the PanFS kernel module on worker nodes                   |
| [SELinux](./docs/SELinux.md)                                | Configuring SELinux across the OS, container runtime, Kubernetes, and CSI driver layers                                                |
| [Upgrade](./docs/Upgrade.md)                                | Upgrading the CSI driver, KMM module, and StorageClass, including validation and rollback procedures                                   |
| [Troubleshooting](./docs/Troubleshooting.md)                | Diagnosing and resolving common issues: installation, volume mounting, KMM, authentication, and networking                             |
| [Diagnostic](./docs/Diagnostic.md)                          | Collecting diagnostic data to submit to VDURA Technical Support                                                                        |

## Contents

* [Documentation](#documentation)
* [Overview](#overview)
* [Capabilities](#capabilities)
  * [CSI Services](#csi-services)
  * [Volume Features](#volume-features)
  * [PanFS mount options](#panfs-mount-options)
  * [Storage class customization](#storage-class-customization-eg-volume-create-parameters)
* [Compatibility](#compatibility)
* [Getting started](#getting-started)
  * [Prerequisites](#prerequisites)
    * [Software Requirements](#software-requirements)
    * [System Requirements](#system-requirements)
    * [Access Requirements](#access-requirements)
    * [PanFS Realm Requirements](#panfs-realm-requirements)
  * [Installation with Helm](#installation-with-helm)
  * [Other ways to install](#other-ways-to-install)
* [Deploying Workloads](#deploying-workloads)
* [CSI Driver Uninstallation](#csi-driver-uninstallation)
* [API Documentation](#api-documentation)
  * [How to Use pkgsite](#how-to-use-pkgsite)
* [Testing](#testing)
  * [Kubernetes CSI Sanity tests](#kubernetes-csi-sanity-tests)
    * [Running CSI Sanity Tests with Docker Compose](#running-csi-sanity-tests-with-docker-compose)
    * [Notes](#notes)
  * [Kubernetes CSI E2E tests](#kubernetes-csi-e2e-tests)
    * [Provided E2E Test Setup](#provided-e2e-test-setup)
    * [Running E2E Tests](#running-e2e-tests)
    * [Notes](#notes-1)

## Overview

The Container Storage Interface (CSI) is a standard for exposing arbitrary block and file storage systems to containerized workloads on Container Orchestration Systems like Kubernetes. Using CSI, third-party storage providers can write and deploy plugins exposing new storage systems in Kubernetes without ever having to touch the core Kubernetes code. The Container Storage Interface was designed to help Container Orchestrators replace their existing in-tree storage driver mechanisms - especially vendor-specific plugins.

The PanFS CSI driver allows you to use PanFS volumes in a Kubernetes cluster. It is possible to use volumes from multiple realms within a single CSI driver instance. See the [Deploying Workloads](#deploying-workloads) section for usage examples.

For more details, please see the [Overview documentation](./docs/Overview.md).

## Capabilities

### CSI Services

The driver implements the core CSI services for lifecycle management:

  * **Identity Service**: Used for plugin discovery (`GetPluginInfo`) and health checks (`Probe`).
  * **Controller Service**: Provides full lifecycle management, including:
      * `CreateVolume`
      * `DeleteVolume`
      * `ControllerExpandVolume`
  * **Node Service**: Handles volume attachment, mount, and unmount operations.
  * **Online Volume Expansion**: Supports **resizing volumes** while they are attached and in use by a pod.

### Volume Features

The driver exposes advanced PanFS features through CSI:

  * **Volume Quota Management**: Supports configurable **soft and hard quotas** for PanFS volumes.
  * **Multiple Volume Layouts**: Provisioning support for various PanFS layouts (e.g., `raid6+`, `raid5+`, `raid10+`).
  * **Robust Operation**: Includes extensive parameter validation, unit conversion (e.g., GB/bytes), and mapping of PanAPI errors to CSI-compliant error codes.
  * **Static Provisioning**: A PersistentVolume can name an existing PanFS volume, or a directory inside it.
  * **Volume Topology**: A new volume gets the `allowedTopologies` of its StorageClass as node affinity, so the pods of a tenant volume run only on nodes of the tenant network.

The driver manages volumes through **PanAPI**, the REST API of the PanFS realm, with a service account token.
Volume encryption is not supported with PanAPI.

### PanFS mount options
The PanFS CSI driver supports custom mount options for PanFS volumes. You can specify mount options in the PersistentVolume manifest using the `mountOptions` field. This allows you to customize the mount behavior according to your requirements.

#### Storage class customization (e.g. volume create parameters)
The PanFS CSI driver supports custom parameters for volume creation in the StorageClass manifest. You can specify parameters such as `storageset`, `layout`, etc., to customize the behavior of the created volumes.
For the full list of supported parameters, see [PanFS Specific Volume Parameters](./charts/panfs-storageclass/Readme.md#panfs-specific-volume-parameters).

## Compatibility

This matrix defines the supported versions of Kubernetes and the CSI Specification for each PanFS CSI Driver release:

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

- Deploy using the kubectl and Helm CLI tools
- PanFS CSI driver requires the panfs kernel module to be installed and configured on the host nodes
- Ensure that all required ports are open to allow PanFS to perform mounts (see details in the user guide)


#### Software Requirements

- **Kubernetes Cluster**: Version 1.30.1+ with cluster-admin privileges
- **kubectl**: Compatible with your Kubernetes cluster version. See [Kubernetes docs](https://kubernetes.io/docs/tasks/tools/)
- **Helm**: Version 3. See [Helm docs](https://helm.sh/docs/intro/install/)
- **panctl**: The command-line client of PanAPI, for the realm steps. The PanFS realm publishes it.

#### System Requirements

- **Linux Kernel**: Compatible with PanFS kernel module (see compatibility matrix below)
- **Container Runtime**: Docker, containerd, or CRI-O
- **Network**: Ensure required ports are open for PanFS communication (refer to PanFS documentation)

#### Access Requirements

- **Container Registry Access**: Credentials for pulling/pushing driver images
- **PanFS Realm Access**: A PanAPI service account token and network connectivity to the PanFS realm
  (see [PanFS Realm Requirements](#panfs-realm-requirements))

#### PanFS Realm Requirements

The driver talks to the realm through PanAPI. It does not use SSH.

- **PanAPI address**: The CSI controller must reach PanAPI over HTTPS (or HTTP, when the address starts with `http://`).
- **Service account token**: A token of a PanAPI service account. The driver works inside the tenant of this token.
- **Storageset**: At least one storageset must be assigned to the tenant.
- **Token permissions**, all for its own tenant:

| Permission                                      | Used for                                      |
|:------------------------------------------------|:----------------------------------------------|
| Read the tenant and its storageset assignments  | Choosing the storageset of a new volume       |
| List, read, create, update and delete volumes   | Volume provisioning, expansion and deletion   |
| List subnets, read the mount recipe of a subnet | Finding the address that the nodes mount from |

  When the token may not read the subnets, the volume is still created, and the nodes mount from the host of the PanAPI address.
- **Tenant network**: A volume of a tenant is reachable only from the network of that tenant.
  Every worker node must be attached to that network before it mounts a volume.
  The driver finds the mount address of the network, but it does not attach the nodes.
  The [PanFS Tenant operator](./charts/panfs-tenant-operator/Readme.md) attaches the nodes that you label for the tenant,
  and it marks the nodes that are ready; see the [Tenant Guide](./docs/Tenant-Guide.md).
  It needs these permissions too: list, read, create and delete attachments of a subnet.

### Installation with Helm

This guide goes from an empty cluster to a pod that writes to a PanFS volume of a new tenant.
It sets up the realm side with `panctl` and the cluster side with Helm, from the root of this repository.

`panctl` is the command-line client of PanAPI. The PanFS realm publishes it: download it from your realm.
The realm steps (3 to 6) need the platform administrator of the realm.

```bash
# Variables used below
REALM=<REALM_API>       # PanAPI address of the realm
TENANT=acmecsi          # name of the realm tenant, and the Kubernetes namespace of the tenant

# 0. Install cert-manager and the KMM engine (the PanFS kernel module of the DFC is loaded through KMM)
helm repo add jetstack https://charts.jetstack.io --force-update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace --version v1.18.2 --set crds.enabled=true --wait
kubectl apply -k https://github.com/kubernetes-sigs/kernel-module-management/config/default

# 1. Create the namespace of the driver, the Secret to pull the DFC images, and deploy the CSI driver
kubectl create namespace csi-panfs --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret docker-registry <PULL_SECRET_NAME> \
  --docker-server=<REGISTRY> --docker-username=<REGISTRY_USER> --docker-password="${REGISTRY_PASSWORD}" \
  --namespace=csi-panfs --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install csi-panfs charts/panfs-csi-driver \
  --namespace csi-panfs --wait \
  --set dfc.version=<DFC_VERSION> \
  --set dfc.privateRegistry=<DFC_REGISTRY> \
  --set 'imagePullSecrets[0]=<PULL_SECRET_NAME>'

# 2. Deploy the PanFS Tenant operator (it serves PanfsNetwork and PanfsStorageClass)
helm upgrade --install panfs-tenant-operator charts/panfs-tenant-operator --namespace csi-panfs --wait

# 3. Log in to the realm as the platform administrator (panctl asks for the password, or reads PANCTL_PASSWORD)
panctl auth login "${REALM}" --username=platform/admin

# 4. Create the realm tenant, give it storage, and create its subnet
panctl tenants create --name="${TENANT}" --display-name="${TENANT}" --email=<TENANT_ADMIN_EMAIL>
panctl tenants assign-storagesets --tenant="${TENANT}" --storageset-id=1 --quota=100GB
panctl subnets create --tenant="${TENANT}" --name="subnet-${TENANT}" \
  --cidr=192.168.0.0/16 --gateway=192.168.0.1 --segment-id=<VNI>
panctl tenants get "${TENANT}" -o jsonpath='{.tenant.status}' --wait-for=active --wait-timeout=600

# 5. Create the service account of the CSI driver in the tenant, with the role csi-driver
panctl service-accounts create --as-tenant-admin="${TENANT}" --name=csi-driver --display-name="PanFS CSI Driver"
panctl service-accounts set-roles --service-account=csi-driver --as-tenant-admin="${TENANT}" \
  --roles=csi-driver --yes

# 6. Issue a token for the service account, valid for 30 days
REALM_TOKEN=$(panctl service-accounts tokens create --service-account=csi-driver --as-tenant-admin="${TENANT}" \
  --name=csi-driver-30d --expires-in-days=30 -o jsonpath='{.token}')

# 7. Deploy the tenant: the Secret with the realm connection and the PanfsNetwork, for the labelled nodes.
#    realm.insecureSkipTLSVerify=true is for test realms only; see the note below for the normal way.
kubectl label nodes <NODE_1> <NODE_2> panfs.vdura.com/tenant="${TENANT}"
helm upgrade --install "${TENANT}-tenant" charts/panfs-tenant \
  --namespace "${TENANT}" --create-namespace \
  --set realm.api="${REALM}" --set realm.insecureSkipTLSVerify=true \
  --set realm.token="${REALM_TOKEN}" \
  --set "nodeSelector.panfs\.vdura\.com/tenant=${TENANT}" --wait
kubectl -n "${TENANT}" wait panfsnetwork/"${TENANT}-tenant" --for=jsonpath='{.status.phase}'=Ready --timeout=5m
kubectl -n "${TENANT}" get panfsnetwork

# 8. Create the StorageClass with a PanfsStorageClass. The name of the release is the name of the StorageClass.
#    It uses the Secret of the PanfsNetwork in the same namespace.
helm upgrade --install csi-panfs-storage-class charts/panfs-storageclass \
  --namespace "${TENANT}" --set default=false --wait
kubectl get storageclass csi-panfs-storage-class

# 9. Run a demo workload in the default namespace: a claim of csi-panfs-storage-class and a pod that mounts it
kubectl apply -f examples/k8s/dynamic-provisioning/single-pod.yaml
kubectl wait pod/single-pod --for=condition=Ready --timeout=5m
kubectl get pvc,pod -o wide
kubectl exec single-pod -- sh -c 'echo hello > /data-1/f && cat /data-1/f'
```

The placeholders:

| Placeholder            | Value                                                                           |
|:-----------------------|:--------------------------------------------------------------------------------|
| `<REALM_API>`          | PanAPI address of the realm: a host name, or a full `https://` or `http://` URL |
| `<REGISTRY>`           | Container registry that holds the DFC images                                    |
| `<REGISTRY_USER>`      | User of that registry; put its password in `REGISTRY_PASSWORD`                  |
| `<PULL_SECRET_NAME>`   | Name of the Secret that pulls the DFC images                                    |
| `<DFC_REGISTRY>`       | Registry path of the DFC images, for example `<REGISTRY>/<PROJECT>`             |
| `<DFC_VERSION>`        | DFC release version                                                             |
| `<TENANT_ADMIN_EMAIL>` | Contact email address of the tenant                                             |
| `<VNI>`                | Network segment of the tenant subnet: a VXLAN VNI or a VLAN ID                  |
| `<NODE_1> <NODE_2>`    | Worker nodes that mount volumes of the tenant                                   |

Notes on the steps:

- **Step 4:** `--storageset-id`, `--quota`, `--cidr` and `--gateway` are examples. Use the values of your realm.
- **Step 7, Pod Security:** the node pods of the tenant network need the Pod Security level `privileged`.
  On a cluster that enforces Pod Security, label the namespace before the install:
  `kubectl label namespace "${TENANT}" pod-security.kubernetes.io/enforce=privileged`.
- **Step 7, TLS:** the normal way is to verify the realm certificate. Leave out `realm.insecureSkipTLSVerify` when
  the cluster trusts the certificate, or add `--set-file realm.caCert=<CA_CERT_FILE>` for a certificate that a private
  CA signed. With `realm.insecureSkipTLSVerify=true` the connection is still encrypted, but the identity of the realm
  is not checked: a host that poses as the realm can read the token. See
  [Realm with a certificate that the cluster does not trust](./charts/panfs-tenant/Readme.md#realm-with-a-certificate-that-the-cluster-does-not-trust).
- **Step 7, token out of the Helm values:** Helm stores the values of a release in the cluster. To keep the token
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
  `"true"` for a test realm, as the TLS note above describes.
- **Step 6, token lifetime:** the token expires after 30 days. Issue a new token before then and update the Secret.

If the phase of the `PanfsNetwork` or the `PanfsStorageClass` does not become `Ready`, its status and its events say
why: `kubectl -n "${TENANT}" describe panfsnetwork` or `kubectl -n "${TENANT}" describe panfsstorageclass`.
The [Tenant Guide](./docs/Tenant-Guide.md) and the [StorageClass Guide](./docs/StorageClass-Guide.md) explain the checks
and the usual failures.

### Other ways to install

- **Plain manifests instead of Helm:** see [deploy/k8s/Readme.md](./deploy/k8s/Readme.md).
- **All values of the charts:** see the readmes of the [driver chart](./charts/panfs-csi-driver/Readme.md),
  the [operator chart](./charts/panfs-tenant-operator/Readme.md), the [tenant chart](./charts/panfs-tenant/Readme.md)
  and the [StorageClass chart](./charts/panfs-storageclass/Readme.md).
- **A realm without a tenant network:** leave out the tenant chart and name your own Secret in the StorageClass chart;
  see [Realm without a tenant network](./charts/panfs-storageclass/Readme.md#realm-without-a-tenant-network).

## Deploying Workloads

Refer to [Usage-Guide.md](./docs/Usage-Guide.md) for YAML manifests and examples of deploying workloads with the PanFS CSI Driver.

---

## CSI Driver Uninstallation

A complete uninstallation ensures that all associated resources—workloads, PersistentVolumes, the StorageClass, driver components, and kernel modules—are cleanly removed from the Kubernetes cluster.

### Identify and Terminate Dependent Workloads

Before deleting the driver, you must ensure no running applications are actively using PanFS volumes.

1.  **Identify all PanFS PersistentVolumes (PVs):**
    This command lists the names of all PVs provisioned by the PanFS CSI driver.

    ```bash
    kubectl get pv -o jsonpath='{.items[?(@.spec.csi.driver=="com.vdura.csi.panfs")].metadata.name}'
    ```

2.  **Delete PVCs and Workloads:**
    **Manually delete** all **PersistentVolumeClaims (PVCs)** and the **workloads** (Pods, Deployments, StatefulSets) that rely on the identified PVs.

    > ⚠️ **Important:** Deleting the PVCs will trigger the deletion of the associated **PersistentVolumes (PVs)**, which in turn will cause the CSI Controller to delete the corresponding volume data on the backend PanFS storage, based on the `reclaimPolicy` defined in your StorageClass (typically **`Delete`**).

### Remove the StorageClasses, the Tenant Networks and the Operator

Delete every `PanfsStorageClass` and every `PanfsNetwork` while the operator runs, and a `PanfsNetwork` before
the Secret that it names. The delete of a `PanfsNetwork` waits until the pods have taken the nodes off the tenant
network: the ready label and the tenant interface are removed, and the nodes are detached from the subnet in the realm.

```bash
# Per namespace: the StorageClasses first, then the network, then the Secret with the realm credentials
kubectl -n <NAMESPACE> delete panfsstorageclass --all
kubectl -n <NAMESPACE> delete panfsnetwork --all
kubectl -n <NAMESPACE> delete secret <SECRET_NAME>

# After the last one: the operator and the two resource definitions
kubectl delete -f deploy/k8s/tenant-operator/panfs-tenant-operator.yaml
```

With Helm, uninstall the StorageClass releases and the tenant releases first, then the operator release, and delete
the resource definitions, which Helm does not remove:
`kubectl delete crd panfsnetworks.panfs.vdura.com panfsstorageclasses.panfs.vdura.com`.

A StorageClass that was created without the operator, from a plain manifest of an earlier version, is deleted
with that manifest: `kubectl delete -f <your-storage-class-manifest>.yaml`.

### Uninstall CSI Driver Components and KMM Module

Use the original deployment manifest to remove the Controller, Node DaemonSet, KMM Module, and all associated RBAC and custom resources.

```bash
# Delete the CSI driver Deployment, DaemonSet, CSIDriver object, and KMM Module.
# Replace 'panfs-csi-driver.yaml' with the actual file name you used.
kubectl delete -f panfs-csi-driver.yaml
```

**Remove Node Labels:**

The KMM deployment sets labels on worker nodes. These labels must be removed to signal a complete cleanup.

```bash
# Removes the panfs readiness label from all nodes.
kubectl label node -l node-role.kubernetes.io/worker= node.kubernetes.io/csi-driver.panfs.ready- --overwrite
```

**Verify Label Removal:**

Ensure no nodes still have the `node.kubernetes.io/csi-driver.panfs.ready` label set. The count should be **0**.

```bash
kubectl get nodes --show-labels | grep node.kubernetes.io/csi-driver.panfs.ready | wc -l
0
```

### Clean Up Cluster Resources

Remove the namespace and any labels or secrets created during the prerequisite steps.

1.  **Remove the CSI Driver Namespace:**

    ```bash
    kubectl delete namespace csi-panfs
    ```

2.  **Remove Registry Secret (if it was created in a separate namespace):**
    If you created the private registry secret in a different namespace, delete it now.

    ```bash
    kubectl delete secret <your-secret-name> --namespace=<your-namespace>
    ```

### Remove Dependencies (Optional)

If the cluster was solely dedicated to running the PanFS CSI driver, you may optionally uninstall the dependencies that were installed as prerequisites.

  * **Uninstall KMM (Kernel Module Manager)**: Refer to the [KMM documentation](https://kmm.sigs.k8s.io/documentation/install/).
  * **Uninstall cert-manager**: Refer to the [cert-manager documentation](https://cert-manager.io/docs/installation/).

---

## API Documentation

You can generate and view Go API documentation for this project using the [pkgsite](https://pkg.go.dev/golang.org/x/pkgsite/cmd/pkgsite) tool.

### How to Use pkgsite

1. Install pkgsite:
  ```bash
  go install golang.org/x/pkgsite/cmd/pkgsite@latest
  ```

2. Run pkgsite in the project root:
  ```bash
  pkgsite -open .
  ```

3. Your browser will open automatically; otherwise, navigate to [http://localhost:8080](http://localhost:8080) to view the generated documentation for all Go packages in the repository.

This will provide a browsable interface for all exported types, functions, and documentation comments in your codebase.

## Testing

### Kubernetes CSI Sanity tests

The PanFS CSI driver includes a ready-to-use Docker Compose setup for running CSI Sanity tests, located in `tests/csi_sanity/docker-compose.yaml`.

#### Running CSI Sanity Tests with Docker Compose

1. Build the CSI driver and sanity test images:
   - Set the environment variables `CSI_IMAGE` (your built PanFS CSI driver image) and `CSI_TEST_IMAGE` (the prebuilt test image, see `tests/csi_sanity/Dockerfile`).
   - Example:
     ```bash
     export CSI_IMAGE=your-registry/panfs-csi-driver:latest
     export CSI_TEST_IMAGE=your-registry/panfs-csi-sanity:latest
     docker compose -f tests/csi_sanity/docker-compose.yaml up --build
     ```

2. The compose file will start controller and node plugin containers, then run the sanity test suite in a dedicated container. Results will be shown in the output.

3. You can customize secrets and test parameters by editing `tests/csi_sanity/secrets.yaml` and environment variables in the compose file.

#### Notes

- The sanity test container uses the `csi-sanity` tool and runs tests against the controller and node endpoints exposed by the plugin containers.
- Healthchecks ensure the plugins are ready before tests start.
- You can inspect logs for detailed test output and troubleshooting.
- For more details on CSI Sanity, see the [CSI Sanity documentation](https://github.com/kubernetes-csi/csi-test/tree/master/cmd/csi-sanity).

### Kubernetes CSI E2E tests

End-to-end (E2E) tests validate the PanFS CSI driver in a real Kubernetes cluster, covering full volume lifecycle operations, dynamic provisioning, expansion, and workload integration.

#### Provided E2E Test Setup

- All manifests and configuration are in `tests/e2e/`:
  - `e2e-runner.yaml`: Deploys Namespace, ServiceAccount, RBAC, ConfigMap, and a CronJob to run E2E tests.
  - `test-driver.yaml`: CSI test driver configuration (capabilities, access modes, stress/performance options).
  - `test-sc.yaml`: StorageClass definition for E2E tests.

#### Running E2E Tests

1. Deploy the E2E test environment:
  ```bash
  kubectl apply -f tests/e2e/e2e-runner.yaml
  ```
  This creates the namespace, RBAC, config, and a CronJob that runs daily at 2:00 AM.

2. To run the E2E test job immediately:
  ```bash
  kubectl create job --from=cronjob/tests -n e2e tests-manual
  ```

3. You can customize the test driver and StorageClass by editing `test-driver.yaml` and `test-sc.yaml` in the `tests/e2e/` folder. The ConfigMap in `e2e-runner.yaml` references these files.

4. Review job logs for test results and troubleshooting:
  ```bash
  kubectl logs job/tests-manual -n e2e
  ```

#### Notes

- E2E tests require a working Kubernetes cluster and sufficient permissions.
- The CronJob uses a prebuilt test image and runs tests with the configuration from the ConfigMap.
- For more details, see `tests/e2e/Readme.md` in this repository.