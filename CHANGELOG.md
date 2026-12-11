# Changelog

All notable changes to the PanFS CSI Driver are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The entry of the next release is marked `Unreleased`.
The [Create Release](.github/workflows/create-release.yaml) workflow replaces that word with the release date,
and it stops when the release has no entry in this file.

This file covers every release published in this repository, starting with 1.2.1.
Versions 1.0.0 to 1.2.0 were released before the driver became open source;
the [compatibility matrix](README.md#compatibility) lists them, but this repository has no history for them.

## [2.0.0] - Unreleased

### Changed

- **Breaking:** every chart directory has the name of its chart, and the driver chart is named after its image.
  `charts/panfs` (chart `csi-panfs`) is now `charts/panfs-csi-driver` (chart `panfs-csi-driver`), and
  `charts/storageclass` is now `charts/panfs-storageclass`.
- **Breaking:** the driver manages volumes through PanAPI, the REST API of the PanFS realm, with a service account token.
  It no longer sends `pancli` commands over SSH. The realm must provide PanAPI.
- **Breaking:** the StorageClass Secret has the keys `api` and `token`, and an optional `ca_cert`.
  The keys of the SSH backend are not read, and a Secret without the new keys is refused.
  Create the Secret and the StorageClass again; see [Changes from 1.x (SSH)](docs/Overview.md#changes-from-1x-ssh).
- **Breaking:** the chart in `charts/panfs-storageclass` (now `panfs-storageclass`, was `csi-panfs-storageclass`) creates
  a `PanfsStorageClass` resource, and the PanFS Tenant operator creates the StorageClass from it. The chart no longer
  creates the StorageClass, the Secret, the `Role` and the `RoleBinding` itself, and its values changed: the `realm.*`,
  `csiPanFSDriver.namespace`, `allowedTopologies`, `setAsDefaultStorageClass` and `volumeReclaimPolicy` values are gone.
  The Secret comes from the `PanfsTenant` of the namespace (chart `charts/panfs-tenant`) or, in a namespace without
  one, from the Secret that you create and name with `realmSecretName`.
  A StorageClass of an earlier version keeps working; see [Changes from 1.x (SSH)](docs/Overview.md#changes-from-1x-ssh).
- **Breaking:** the `Makefile` variables `REALM_API`, `REALM_TOKEN`, `REALM_CA_CERT` and `STORAGESET`, and the inputs
  `realm_api`, `realm_token` and `storageset` of the deploy workflow, replace the SSH ones.
  `make deploy-storageclass` creates the realm Secret and a `PanfsStorageClass`,
  so it needs `make deploy-csi-driver` first.
- **Breaking:** the `Makefile` targets `deploy-csi`, `deploy-driver`, `uninstall` and `uninstall-driver` are renamed
  `deploy-csi-all`, `deploy-csi-driver`, `uninstall-csi-all` and `uninstall-csi-driver`. `make help` shows the steps
  of `deploy-csi-all` and `uninstall-csi-all` as a tree under them.
- `make build` also builds the PanFS Tenant operator image (`build-tenant-operator-image`).
- `make verify` no longer needs `DFC_VERSION` and `DFC_REGISTRY`. It checks the health of the driver and of the PanFS
  Tenant operator (its pods and its two resource definitions), and compares the images only when `CSI_IMAGE`,
  `TENANT_OPERATOR_IMAGE`, `DFC_REGISTRY` and `DFC_VERSION` are set. A missing operator is a warning, not an error.
  Every `PanfsTenant` must be Ready on all its nodes; `make verify` prints the description of each one, with the
  overlay address and state of every node and the events of the operator and the node pods. Every `PanfsStorageClass`
  must be Ready, and its StorageClass must exist and use the driver; `make verify` lists the StorageClasses of the
  driver and prints the description of each `PanfsStorageClass`, with its parameters and its `PanfsTenant`.
- `make status` shows what is deployed in the cluster: cert-manager, the KMM engine, the driver, the DFC kernel
  module, the PanFS Tenant operator, every `PanfsTenant` and `PanfsStorageClass`, and the volumes of the driver.
- The `Makefile` targets `deploy-k8s-prereq` (Certificate Manager, then the KMM engine) and `uninstall-k8s-prereq`
  (in the reverse order).
- `make uninstall-csi-driver` uses `helm uninstall` when the driver has a Helm release. It no longer deletes every Helm
  release record in the namespace `csi-panfs`, which also removed the records of other releases.
- The CSI volume ID of a new volume is the PanAPI volume id. The volume name goes to the node in the volume context.
  A PersistentVolume of an earlier version, whose volume ID is the volume name, still works.
- `panfs.csi.vdura.com/storageset` is optional. A number is the id of the storageset and other text is its name.
  Without the parameter, the driver uses the first storageset that is assigned to the tenant of the token.
- `panfs.csi.vdura.com/user` and `panfs.csi.vdura.com/group` accept numeric ids only.
- `kmm.encryptionSupport` defaults to `false` in `charts/panfs-csi-driver`.
- **Breaking:** the driver reports topology (the plugin capability `VOLUME_ACCESSIBILITY_CONSTRAINTS`).
  A StorageClass with `volumeBindingMode: WaitForFirstConsumer` and with `allowedTopologies` on a label that the
  CSI node plugin does not report, for example the ready label of the tenant network, no longer provisions volumes.
  Use a `PanfsStorageClass`, or `volumeBindingMode: Immediate`. A StorageClass without `allowedTopologies`,
  or with the label `node.kubernetes.io/csi-driver.panfs.ready`, works as before.
- The manifest check in CI, and so `make manifests`, uses Helm v4.3.2 (was v3.22.1).

### Added

- PanFS Tenant operator: the image `panfs-tenant-operator`. The driver chart `charts/panfs-csi-driver` and every
  manifest in `deploy/k8s/csi-driver/` install it with the driver, in the namespace of the driver, and with the two
  new resource definitions of the group `panfs.vdura.com/v1alpha1`. It is one workload that serves both resources.
  The chart values `tenantOperator.*` configure it, and `tenantOperator.enabled=false` leaves it out.
  See the [chart documentation](charts/panfs-csi-driver/Readme.md).
  - `PanfsTenant` (short name `ptenant`) describes one tenant in its namespace: it names the Secret, selects the
    nodes and, with `spec.network.enabled`, asks for the tenant network. The operator reads the tenant of the token
    from PanAPI. With the network, it runs a pod on every selected node. A pod attaches its node to the subnet of
    the tenant through PanAPI, builds the tenant interface, sets the firewalld zone, and sets the node label
    `panfs.vdura.com/tenant-network=<namespace>` while a director of the realm answers. When a node no longer
    matches the selector, or the `PanfsTenant` is deleted, the pod removes the interface and detaches the node.
    A ready label that the pods could not remove, for example because the whole namespace was deleted, is removed
    by the operator. The pod builds a VXLAN or a VLAN interface, as the realm reports the segment type of the subnet.
    Without the network, the operator starts no pods, and the nodes reach the realm over their own network
    (single-tenant mode). With a node selector, the status then lists the selected nodes, and with no matching node
    the phase is `Pending`. Turning the network off on an existing `PanfsTenant` stops it: the operator deletes
    the DaemonSet, removes the labels that are left, and serves the tenant without a network.
    The status lists the nodes and the topology, and the operator and the pods report changes as events on it.
    The `kubectl get` columns are Tenant, Nodes, Ready, Phase, Network, Age and, with `-o wide`, Message.
    The template is `deploy/k8s/tenant/template-panfstenant.yaml`.
  - The topology of a tenant, `status.topology`, is a list of node labels: those of `spec.nodeSelector`, sorted by key,
    and, with the network, `panfs.vdura.com/tenant-network=<namespace>`. A StorageClass of the namespace has them as one
    term of `allowedTopologies`, so a node needs all of them. With a network and a node label, a node needs both;
    without a network, only the node label; without both, the StorageClass has no `allowedTopologies`, and volumes
    mount on every node with the CSI node plugin. The KMM ready label and `node.kubernetes.io/csi-driver.panfs.ready`
    are not part of it: the node affinity of a PersistentVolume cannot change, and those labels depend on the
    driver install.
  - `PanfsStorageClass` asks for a StorageClass. From a name alone, in the namespace of a `PanfsTenant`,
    the operator creates the StorageClass: it finds the `PanfsTenant`, fills in the provisioner, the Secret
    references and `allowedTopologies`, and it lets the CSI controller read the Secret.
    In a namespace without a `PanfsTenant`, `spec.realmSecretName` is required and names the Secret.
    The default `volumeBindingMode` is `Immediate` when the tenant binds its volumes to nodes (a network or a node
    selector) and `WaitForFirstConsumer` otherwise; `WaitForFirstConsumer` is refused when it does.
    The template is `deploy/k8s/storage-class/template-panfsstorageclass.yaml`.
- The charts check the cluster before they create anything, and the install stops with a message otherwise:
  - StorageClass chart: the `PanfsTenant` of the namespace is there and `Ready`, or the namespace has none and
    `realmSecretName` names an existing Secret; the Secret has the keys `api` and `token`;
    no other StorageClass has the name of the release.
  - Tenant chart: the namespace has no `PanfsTenant` of another release; the Secret of `existingSecret` exists
    with the keys `api` and `token`.

  The chart value `checkNamespace=false` switches the checks off.
- `helm test <release>` for the StorageClass chart and the tenant chart: a test pod waits until the
  `PanfsStorageClass` or the `PanfsTenant` of the release is `Ready`, and the command fails when it is not.
  The chart values `test.*` set the image and the timeout.
- `helm test <release> --logs` for the driver chart: an operator health check that can run at any time. It reports
  whether the operator is available, its resource definitions are established and every resource is processed,
  and it lists the resources that are not ready. The operator program runs it with the new flag `--check`.
- PersistentVolume node affinity: the controller returns the `allowedTopologies` of the StorageClass as the
  topology of a new volume. Every pod of a volume of a tenant is placed on a node with the labels of the topology of
  the tenant, without a node selector in the workload.
- Single-tenant mode: the driver works on a realm without multi-tenancy, with no tenant network; see the
  [Single-tenant mode](./docs/Overview.md#single-tenant-mode).
- PanFS Tenant chart (`charts/panfs-tenant`): one Helm release per tenant with the Secret of the realm connection
  (named after the release, unless `existingSecret`) and the `PanfsTenant`.
  It checks that the PanFS Tenant operator is installed before it creates anything.
- The value `network.enabled` of the tenant chart (default `false`): with `true`, the nodes of the tenant join the
  tenant network. Without it, the operator starts no pods, for a realm that the nodes reach over their own network.
  `make deploy-tenant` sets it to `true`.
- The value `tenant` of the tenant chart: `tenant=<value>` is the short form of the `nodeSelector`
  `panfs.vdura.com/tenant: <value>`. It is the value of the node label, not the name of the realm tenant.
  Setting both `tenant` and `nodeSelector` stops the install. `nodeSelector` works with or without the network.
- A `PanfsStorageClass` in the namespace of a `PanfsTenant` needs no credentials, with or without a tenant network:
  the StorageClass chart takes the Secret from the `PanfsTenant`.
- The `Makefile` target `build-tenant-operator-image` and the variable `TENANT_OPERATOR_IMAGE`.
  `make deploy-csi-driver` deploys the operator with the driver, and `make uninstall-csi-driver` deletes the
  `PanfsStorageClass` and `PanfsTenant` resources, the driver, and then the two resource definitions.
- The `Makefile` targets `deploy-tenant` and `uninstall-tenant`, and the variables `TENANT_NAMESPACE` and
  `TENANT_NODE_SELECTOR`: a namespace, a realm Secret and a `PanfsTenant` for one tenant. With `TENANT_NAMESPACE`,
  `make deploy-storageclass` puts the `PanfsStorageClass` into the namespace of the tenant.
- `make deploy-csi-all` deploys the driver with the operator, the tenant and the StorageClass, in this order,
  and waits for each one. `make uninstall-csi-all` removes them in the reverse order.
  The uninstall targets use `helm uninstall` for a part that has a Helm release,
  delete the `PanfsStorageClass` and `PanfsTenant` resources while the operator still runs, and succeed when a part is already absent.
- The deploy and uninstall logic of the `Makefile` is in the scripts `scripts/driver.sh`, `scripts/tenant.sh`
  and `scripts/storageclass.sh`, with the commands `info`, `check`, `deploy` and `uninstall`.
  Every deploy target prints and checks its settings before it changes the cluster.
- The GitHub workflows build, scan, release and clean up the image `panfs-tenant-operator` next to the driver image,
  and the deploy workflow installs the operator with the driver, before it creates the StorageClass.
- The controller reads the mount address (`rmlist`) of the tenant network from PanAPI and passes it to the node.
  The node mounts `panfs://<first address>/<volume>` with the mount option `rmlist=(...)`.
  Without a mount address, it mounts from the host of the `api` address.
- Static provisioning by name: `volumeHandle` of a PersistentVolume is the name of a volume, or a path inside it.
  The optional volume attribute `panfs.csi.vdura.com/rmlist` sets its mount address.
- The optional Secret key `insecure_skip_tls_verify` (chart value `realm.insecureSkipTLSVerify`, `Makefile` variable
  `REALM_INSECURE_SKIP_TLS_VERIFY`) turns the verification of the realm certificate off, for test realms.
- The token permissions and the network requirements are documented in [Installation](docs/Installation.md#2-prepare-the-realm).

### Removed

- The `Makefile` targets `deploy-driver-info`, `deploy-storageclass-info`, `deploy-driver-ns-prereq`,
  `deploy-driver-with-helm`, `deploy-driver-with-manifest`, `deploy-storageclass-with-helm`,
  and `deploy-storageclass-with-manifest`. `deploy-csi-driver` and `deploy-storageclass`
  choose Helm or the manifest with `USE_HELM`, and print their settings themselves.
- The `Makefile` targets `info`, which printed only the settings, and `validate`, which was another name for `verify`.
  Use `make status` to see what is deployed, and `make verify` to check the health of the driver.
- **Breaking:** volume encryption. The parameter `panfs.csi.vdura.com/encryption`, the Secret key `kmip_config_data`
  and the encryption guide are removed, because PanAPI has no encryption setting for a volume.
- The parameters `panfs.csi.vdura.com/description` and `panfs.csi.vdura.com/recovery`. The driver rejects them;
  use `panfs.csi.vdura.com/recoverypriority` in place of `recovery`.
- The SSH client of the driver, and `openssh-client` in the sanity test image.
- **Breaking:** the plain StorageClass manifests `deploy/k8s/storage-class/example-csi-panfs-storage-class.yaml`,
  `template-secret-in-dedicated-ns.yaml` and `template-secret-in-driver-ns.yaml`, and the `Makefile` target
  `manifest-storageclass`. Use `deploy/k8s/storage-class/template-panfsstorageclass.yaml`.

## [1.2.6] - 2026-11-18

### Changed

- The driver is built with Go 1.27 (was Go 1.25).
- The driver image and the stub DFC image are based on Alpine 3.24 (was 3.22).
- All four CSI sidecars are pulled from `registry.k8s.io` instead of `k8s.gcr.io` and `gcr.io/k8s-staging-sig-storage`.
  If your cluster mirrors images or restricts registries, allow `registry.k8s.io` before you upgrade.
- `csi-attacher` v4.9.0 to v4.13.0, `csi-resizer` v1.13.2 to v1.14.0, `csi-node-driver-registrar` v2.5.0 to v2.18.0.
  `csi-provisioner` stays at v5.3.0, because v6 requires Kubernetes 1.34.
- CSI specification v1.11.0 to v1.14.0.
- All direct Go dependencies are updated; the Kubernetes modules are aligned on v0.37.2.
- The manifests in `deploy/k8s` and `examples/k8s` use the 1.2.6 driver image (they were left at 1.2.3 and 1.2.2).
- The default `CSI_IMAGE` in the `Makefile` uses the published image name `panfs-csi-driver`.
- GitHub Actions are updated, and `aquasecurity/trivy-action` is pinned to a release instead of the `master` branch.

- A driver image that is built without `APP_VERSION` reports the version `dev`, not a release number.
  Release builds and `make build-driver-image` always pass the version.
- `make manifests` passes the chart readme file names (`Readme.md`, `Readme.md.gotmpl`) to `helm-docs`,
  so it works on a case-sensitive file system. CI regenerates the manifests and fails when the result differs.

### Fixed

- `NodePublishVolume` rejects a volume with the `SINGLE_NODE_SINGLE_WRITER` access mode that is already published
  at another target path on the node (`FailedPrecondition`). Before, the second publish succeeded.
- The removal of the node label during shutdown is limited to 10 seconds, so a slow API server cannot block the exit.

### Removed

- `deploy/k8s/csi-driver/template-csi-panfs-with-e2ee.yaml`. It was the same as the standard template:
  encryption support is enabled by default, and the file was generated with `dfc.encryptionSupport`,
  which is not a chart value. Use `template-csi-panfs.yaml`.
- The unused `internal/jsonlog` package.
- The Go Report Card badge in `README.md`; the service is retired.

### Added

- `SECURITY.md`, `CHANGELOG.md`, `.dockerignore` and a golangci-lint configuration (`.golangci.yml`).
- Unit tests for `pkg/utils`.
- `make check-version` checks that the charts, the manifests, the `Makefile` and the documentation use one driver version.
  CI runs it on every push, and the Create Release workflow runs it first and stops on a mismatch.
- The Create Release workflow no longer asks for a version: it releases the `appVersion` of `charts/panfs/Chart.yaml`.
  Set the next version in a pull request (charts, `make manifests`, `Makefile`, changelog, compatibility matrix) first.

## [1.2.5] - 2026-07-07

### Fixed

- The KMM `Module` listed the kernel module `wolfssl` in `modulesLoadingOrder`, but the module name is `libwolfssl`.
  Loading worked, but unloading failed with `Module wolfssl not found` and blocked KMM on that node,
  for example after a short `NotReady` period. The chart and all manifests in `deploy/k8s` now use `libwolfssl` (#10).
- Typos, broken links and wrong comments in the documentation and in the manifests (#12).

### Security

- `golang.org/x/crypto` updated to v0.52.0 and `golang.org/x/net` to v0.55.0 (#11).

### Changed

- The Trivy scan in CI uses a pinned `aquasecurity/trivy-action` release (#13, #14).
- A `Create Release` workflow sets the chart versions, creates the tag and publishes the GitHub release (#15).
- Helm chart versions set to 1.2.5 (#16).

## [1.2.4] - 2026-05-25

### Changed

- **Breaking:** the StorageClass parameter `panfs.csi.vdura.com/bladeset` is renamed to
  `panfs.csi.vdura.com/storageset`, to follow the current PanFS vocabulary (#9).
  The driver sends `storageset "<name>"` to the realm and reads `<storagesetName>` from its output.
  Update every StorageClass that uses the old key; a StorageClass is immutable, so delete it and create it again.
  The realm must run a PanFS release that accepts the `storageset` keyword.
- The `Makefile` is reworked: clearer `make help`, documented environment variables,
  and status messages for the build, deploy and uninstall targets (#8).

### Added

- A guide to end-to-end encryption with the driver: `docs/Encryption.md` (removed later, with volume encryption).

## [1.2.3] - 2025-12-23

### Added

- Encrypted volumes (#7). The StorageClass parameter `panfs.csi.vdura.com/encryption` creates an encrypted PanFS volume,
  and the node plugin mounts it with a KMIP configuration that it takes from the StorageClass secret (`kmip_config_data`).
- KMM loads the encryption kernel module with `panfs` when `kmm.encryptionSupport` is enabled in the chart.
- The driver logs the SSH commands that it sends to the realm, and reports realm errors more precisely.

### Changed

- The driver image is built with the full Go image and runs on Alpine.

### Fixed

- The driver sends the encryption option to the realm only when the parameter is `on`.
  A StorageClass without the parameter, or with another value, still works with realms that do not support encryption.

## [1.2.2] - 2025-10-06

### Added

- The node plugin sets the node label `node.kubernetes.io/csi-driver.panfs.ready` when the driver is ready on a node,
  and removes it on shutdown. Use the label as a `nodeSelector` for workloads that mount PanFS volumes (#4).
- The node DaemonSet runs only on nodes where KMM has loaded the PanFS kernel module (#1).
- The `storageclass` chart can create the realm secret in the driver namespace or in a dedicated namespace,
  and supports mount options and allowed topologies (#5).
- Labels and annotations on the driver components, and a Role and RoleBinding that let the controller read
  the StorageClass secret (#4, #5).
- Manifests in `deploy/k8s` for the common deployment variants (with and without KMM, with and without SELinux).
- The pull request workflow deploys the driver to a kind cluster (#2).

### Changed

- Installation documentation and examples updated for the node label and the new StorageClass options.

## [1.2.1] - 2025-09-18

First open source release of the PanFS CSI Driver.

### Added

- The CSI driver: identity, controller and node services, with dynamic provisioning and volume expansion.
- Helm charts for the driver (`charts/panfs`) and for the StorageClass with its secret (`charts/storageclass`),
  and plain Kubernetes manifests in `deploy/k8s`.
- Kernel Module Management (KMM) integration to load the PanFS DirectFlow kernel module on worker nodes.
- Example workloads in `examples/k8s`.
- csi-sanity and Kubernetes end-to-end test configuration, unit tests, and GitHub Actions workflows
  for build, test, vulnerability scan and release.
- Documentation: overview, usage, upgrade, SELinux, KMM, troubleshooting, and a script that collects diagnostics.

[1.2.6]: https://github.com/panasasinc/panfs-container-storage-interface-oss/compare/1.2.5...1.2.6
[1.2.5]: https://github.com/panasasinc/panfs-container-storage-interface-oss/compare/1.2.4...1.2.5
[1.2.4]: https://github.com/panasasinc/panfs-container-storage-interface-oss/compare/1.2.3...1.2.4
[1.2.3]: https://github.com/panasasinc/panfs-container-storage-interface-oss/compare/1.2.2...1.2.3
[1.2.2]: https://github.com/panasasinc/panfs-container-storage-interface-oss/compare/1.2.1...1.2.2
[1.2.1]: https://github.com/panasasinc/panfs-container-storage-interface-oss/releases/tag/1.2.1
