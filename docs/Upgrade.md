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

# PanFS CSI Driver Upgrade Guide

## In short

This page upgrades a 2.x installation to a newer 2.x release with Helm.
You upgrade the four charts in the order you installed them, check the result, and roll back with Helm if needed.
Running pods keep their mounted volumes during the upgrade, unless the PanFS kernel module changes.

Moving from 1.x (SSH backend) to 2.0.0 is not a plain `helm upgrade`: the realm Secret and the StorageClass
must be created again. See [Changes from 1.x (SSH)](./Overview.md#changes-from-1x-ssh).

```mermaid
flowchart LR
    A["1. panfs-csi-driver"] --> B["2. CRDs, then panfs-tenant-operator"]
    B --> C["3. panfs-tenant (each tenant)"] --> D["4. panfs-storageclass (each)"]
```

## Before you start

- Read the [CHANGELOG](../CHANGELOG.md) entries between your version and the target version.
- Check out the target release of this repository, so that `charts/` holds the new charts.
- Find your releases and their namespaces:

```bash
helm list -A | grep -E 'panfs|csi'
```

The examples below use the release names of the [README](../README.md) install:

- `csi-panfs` and `panfs-tenant-operator` in the namespace `csi-panfs`;
- `<TENANT_NAMESPACE>-tenant` and `csi-panfs-storage-class` in the namespace of the tenant, `<TENANT_NAMESPACE>`.

**PanFS kernel module (DFC) version:** if you change `dfc.version`, KMM loads a new `panfs.ko` and the CSI node pods
restart with the new DFC image. Stop the workloads that mount PanFS volumes first; see [KMM.md](./KMM.md).

## Upgrade

```bash
# 1. The CSI driver. All CSI node pods restart at once; mounted volumes stay mounted.
helm upgrade csi-panfs charts/panfs-csi-driver --namespace csi-panfs --reset-then-reuse-values --wait

# 2. The operator. Helm does not upgrade CRDs, so apply the new ones first.
kubectl apply -f charts/panfs-tenant-operator/crds/
helm upgrade panfs-tenant-operator charts/panfs-tenant-operator --namespace csi-panfs --reset-then-reuse-values --wait

# 3. Each tenant. Its tenant network pods restart one node at a time; a restart does not detach a node.
helm upgrade <TENANT_NAMESPACE>-tenant charts/panfs-tenant --namespace <TENANT_NAMESPACE> \
  --reset-then-reuse-values --wait

# 4. Each StorageClass
helm upgrade csi-panfs-storage-class charts/panfs-storageclass --namespace <TENANT_NAMESPACE> \
  --reset-then-reuse-values --wait
```

`--reset-then-reuse-values` keeps your values and takes the new defaults of the chart. Add `-f` or `--set`
to change values. The operator upgrade also restarts the tenant network pods, because they run the operator image.

## Check

```bash
# Pods of the driver and of the operator
kubectl -n csi-panfs rollout status deployment/csi-panfs-controller
kubectl -n csi-panfs rollout status daemonset/csi-panfs-node
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator

# The kernel module is loaded on every selected node (KMM)
kubectl -n csi-panfs get module panfs

# The operator, the tenant networks and the StorageClasses
helm test panfs-tenant-operator --namespace csi-panfs --logs
helm test <TENANT_NAMESPACE>-tenant --namespace <TENANT_NAMESPACE>
helm test csi-panfs-storage-class --namespace <TENANT_NAMESPACE>
kubectl get panfsnetwork,panfsstorageclass -A
```

Every `PanfsNetwork` and `PanfsStorageClass` must show the phase `Ready`. To check the whole path, create a claim
and a pod as in step 12 of the README install. If something fails, see [Troubleshooting](./Troubleshooting.md).

## Roll back

Roll back in the reverse order: StorageClasses, tenants, operator, driver. Find the revision first.

```bash
helm history csi-panfs --namespace csi-panfs
helm rollback csi-panfs <REVISION> --namespace csi-panfs --wait
```

Do the same for the other releases. Helm does not roll back CRDs: the newer CRDs stay in the cluster.
If the DFC version changed, stop the PanFS workloads before the rollback too.
