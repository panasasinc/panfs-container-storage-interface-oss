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
    op -. "tenant network (optional)" .-> node["Kubernetes node<br/>(PanFS client)"]
    drv -- "PanAPI: create, expand, delete" --> realm[("PanFS realm")]
    node -- "data: mount" --> realm
```

## Documentation

New to the driver? Read the [Overview](./docs/Overview.md), then follow [Installation](./docs/Installation.md).

### Start here

- **[Overview](./docs/Overview.md)** explains how the parts work together: the CSI controller and node plugin,
  the PanFS Tenant operator, the tenant network, what happens when a volume is created and mounted, the PanAPI
  permissions of the token, and what changed from the 1.x versions.
- **[Installation](./docs/Installation.md)** goes from an empty cluster to a pod that writes to a PanFS volume.
  It installs in three stages (the cluster prerequisites, the driver and the operator, then each tenant), with Helm,
  with the Makefile or with kubectl and plain manifests. It also lists the prerequisites, what the realm must
  provide, the TLS options and the uninstall.
- **[Usage guide](./docs/Readme.md)** shows how workloads use PanFS volumes: shared (RWX) and one-node (RWO)
  volumes, StatefulSets, and static volumes that already exist in the realm, each with a ready example under
  [examples/k8s](./examples/k8s).
- **[Claims and volumes](./docs/Volumes.md)** says what each field of a claim does with PanFS (size and quota,
  access modes), how to grow a volume, and when a volume and its data are deleted, with how to keep them.

### Operate and fix

- **[Tenant](./docs/Tenant.md)** covers the PanFS Tenant operator and the `PanfsTenant`, which describes a tenant and,
  with `network.enabled`, puts its nodes on the tenant network: the requirements, the Secret, the topology, the fields,
  the status, the events and the usual failures.
- **[Single-tenant mode](./docs/SingleTenantMode.md)** sets up the driver on a realm without multi-tenancy: the realm
  setting for its mounts, the service account, its role, and a `PanfsTenant` and a StorageClass without a tenant network.
- **[StorageClass](./docs/StorageClass.md)** covers the `PanfsStorageClass`, from which the operator creates a
  StorageClass: the fields, the checks, changes and the usual failures.
- **[KMM](./docs/KMM.md)** explains how Kernel Module Management loads the PanFS kernel module (DFC) on the nodes,
  and how to check it.
- **[SELinux](./docs/SELinux.md)** explains how to run the driver on nodes with SELinux.
- **[Troubleshooting](./docs/Troubleshooting.md)** finds the cause of a problem from the symptom, and collects data
  for VDURA Technical Support with a [script](./docs/scripts/collect-csi-diagnostics.sh).

### Reference

- **[Helm charts](./charts/Readme.md)** says what each of the three charts installs and in which order. The readme
  of each chart lists all its values: [driver](./charts/panfs-csi-driver/Readme.md),
  [tenant](./charts/panfs-tenant/Readme.md) and [StorageClass](./charts/panfs-storageclass/Readme.md) (with the PanFS volume parameters).
- **[Plain manifests](./deploy/k8s/Readme.md)** lists the manifests for clusters without Helm, and their placeholders.
- **[CHANGELOG](./CHANGELOG.md)** lists the changes of each release.

## Capabilities

| Area                    | What the driver does                                                                     |
|:------------------------|:-----------------------------------------------------------------------------------------|
| CSI services            | Identity, Controller (`CreateVolume`, `DeleteVolume`, `ControllerExpandVolume`) and Node |
| Volume expansion        | Grows a volume while a pod uses it                                                       |
| Quotas and layouts      | Soft and hard quotas; PanFS layouts such as `raid6+`, `raid5+`, `raid10+`                |
| Static provisioning     | A PersistentVolume can name an existing PanFS volume, or a directory inside it           |
| Topology                | The pods of a tenant volume run only on nodes of the tenant (its labels, its network)    |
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
