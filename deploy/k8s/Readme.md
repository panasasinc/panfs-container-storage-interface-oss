# Install with Plain Manifests

## In short

This folder holds plain Kubernetes manifests for clusters that do not use Helm.
They install the same objects as the Helm charts, for the namespace `csi-panfs`.
You replace the placeholders (`<UPPER_SNAKE>`) in a copy of each template, then apply it.
[Installation](../../docs/Installation.md) shows the whole install with these manifests, with Helm and with the Makefile.

| File                                                 | What it installs                                           |
|------------------------------------------------------|------------------------------------------------------------|
| `csi-driver/template-csi-panfs.yaml`                 | Driver with KMM and SELinux support: the default           |
| `csi-driver/template-csi-panfs-without-kmm.yaml`     | Driver without the KMM `Module`; you load the PanFS module |
| `csi-driver/template-csi-panfs-without-selinux.yaml` | Driver for nodes with SELinux off                          |
| `csi-driver/example-csi-panfs.yaml`                  | A filled-in example of the default template                |
| `tenant-operator/panfs-tenant-operator.yaml`         | PanFS Tenant operator and its resource definitions         |
| `tenant-operator/template-panfsnetwork.yaml`         | `PanfsNetwork`: the network of one tenant                  |
| `storage-class/template-panfsstorageclass.yaml`      | `PanfsStorageClass`: one StorageClass                      |

[Installation](../../docs/Installation.md) has the commands that fill in and apply each template:
[2.2.3](../../docs/Installation.md#22-install-the-driver-and-the-operator) for the driver and the operator,
[3.1.3](../../docs/Installation.md#31-install-the-tenant) for each tenant,
[3.2.3](../../docs/Installation.md#32-install-a-storageclass-of-the-tenant) for each StorageClass, and the
[uninstall](../../docs/Installation.md#uninstall) with the same files.

## Placeholders of the driver manifests

The default and the SELinux-off manifests need cert-manager and KMM in the cluster; see [KMM](../../docs/KMM.md).

| Placeholder                        | Value                                        |
|------------------------------------|----------------------------------------------|
| `<PANFS_DFC_KMM_PRIVATE_REGISTRY>` | Registry path of the DFC images              |
| `<DFC_RELEASE_VERSION>`            | DFC release version                          |
| `<IMAGE_PULL_SECRET_NAME>`         | Name of the Secret that pulls the DFC images |

The other placeholders are in comments. Also review `replicas`, `tolerations` and `nodeSelector` for your cluster.
The comments in `template-panfsnetwork.yaml` and `template-panfsstorageclass.yaml` describe their fields; the
[Tenant guide](../../docs/Tenant.md) and the [StorageClass guide](../../docs/StorageClass.md) explain them.

`make manifests` generates the files under `csi-driver/` and `panfs-tenant-operator.yaml` from the Helm charts.
Do not edit them by hand: change the charts.
