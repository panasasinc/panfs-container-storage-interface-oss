# Install with Plain Manifests

## In short

This folder holds plain Kubernetes manifests for clusters that do not use Helm.
They install the same objects as the Helm charts, for the namespace `csi-panfs`.
You replace the placeholders (`<UPPER_SNAKE>`) in a copy of each template, then apply it.
Helm is the main way to install; the [README](../../README.md) shows it.

```mermaid
flowchart LR
    D["1. CSI driver"] --> O["2. Tenant operator"]
    O --> N["3. PanfsNetwork (per tenant)"]
    N --> S["4. PanfsStorageClass"]
    S --> P["5. PVC and pod"]
```

| File                                                 | What it installs                                           |
|------------------------------------------------------|------------------------------------------------------------|
| `csi-driver/template-csi-panfs.yaml`                 | Driver with KMM and SELinux support: the default           |
| `csi-driver/template-csi-panfs-without-kmm.yaml`     | Driver without the KMM `Module`; you load the PanFS module |
| `csi-driver/template-csi-panfs-without-selinux.yaml` | Driver for nodes with SELinux off                          |
| `csi-driver/example-csi-panfs.yaml`                  | A filled-in example of the default template                |
| `tenant-operator/panfs-tenant-operator.yaml`         | PanFS Tenant operator and its resource definitions         |
| `tenant-operator/template-panfsnetwork.yaml`         | `PanfsNetwork`: the network of one tenant                  |
| `storage-class/template-panfsstorageclass.yaml`      | `PanfsStorageClass`: one StorageClass                      |

Run the commands below from this folder.

## 1. Deploying the CSI Driver

The default and the SELinux-off manifests need cert-manager and KMM in the cluster; see [KMM](../../docs/KMM.md).
In the driver manifest, replace:

| Placeholder                        | Value                                        |
|------------------------------------|----------------------------------------------|
| `<PANFS_DFC_KMM_PRIVATE_REGISTRY>` | Registry path of the DFC images              |
| `<DFC_RELEASE_VERSION>`            | DFC release version                          |
| `<IMAGE_PULL_SECRET_NAME>`         | Name of the Secret that pulls the DFC images |

The other placeholders are in comments. Also review `replicas`, `tolerations` and `nodeSelector` for your cluster.

```bash
kubectl create namespace csi-panfs
kubectl -n csi-panfs create secret docker-registry <IMAGE_PULL_SECRET_NAME> \
  --docker-server=<REGISTRY> --docker-username=<REGISTRY_USER> --docker-password="${REGISTRY_PASSWORD}"
DFC_REGISTRY=<DFC_REGISTRY> DFC_VERSION=<DFC_VERSION> PULL_SECRET=<IMAGE_PULL_SECRET_NAME>
sed -e "s|<PANFS_DFC_KMM_PRIVATE_REGISTRY>|${DFC_REGISTRY}|g" \
    -e "s|<DFC_RELEASE_VERSION>|${DFC_VERSION}|g" \
    -e "s|<IMAGE_PULL_SECRET_NAME>|${PULL_SECRET}|g" \
    csi-driver/template-csi-panfs.yaml > csi-panfs.yaml
kubectl apply -f csi-panfs.yaml
kubectl -n csi-panfs get pods -o wide
```

## 2. Deploying the PanFS Tenant Operator

The operator serves `PanfsNetwork` and `PanfsStorageClass`. Deploy it once per cluster, after the driver.

```bash
kubectl apply --server-side -f tenant-operator/panfs-tenant-operator.yaml
kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator
```

## 3. Deploying the Tenant Network

A volume of a tenant is reachable only from the network of that tenant. A `PanfsNetwork` attaches the labelled nodes
to it. Create one per tenant, in a namespace of the tenant, with a Secret that holds the PanAPI address and the token.

```bash
kubectl create namespace <TENANT_NAMESPACE>
kubectl label namespace <TENANT_NAMESPACE> pod-security.kubernetes.io/enforce=privileged
kubectl -n <TENANT_NAMESPACE> create secret generic <TENANT_NAMESPACE>-realm \
  --from-literal=api=<REALM_API> --from-literal=token="${REALM_TOKEN}"
kubectl label node <NODE_NAME> panfs.vdura.com/tenant=<TENANT_NAMESPACE>
```

In a copy of `tenant-operator/template-panfsnetwork.yaml`, replace `<NAME>`, `<TENANT_NAMESPACE>`,
`<SECRET_NAME>` (`<TENANT_NAMESPACE>-realm`),
and `<LABEL_KEY>: <LABEL_VALUE>` (`panfs.vdura.com/tenant: <TENANT_NAMESPACE>`).

```bash
kubectl apply -f panfsnetwork.yaml
kubectl -n <TENANT_NAMESPACE> get panfsnetwork      # the phase must become Ready
```

The [Tenant Guide](../../docs/Tenant-Guide.md) explains the Secret keys, TLS, the requirements and the troubleshooting.
Skip this step only when the nodes reach the realm without a tenant network.

## 4. Deploying the StorageClass

A `PanfsStorageClass` makes a StorageClass with the name of the resource. In a copy of
`storage-class/template-panfsstorageclass.yaml`, replace `<STORAGE_CLASS_NAME>` and set `<NAMESPACE>` to the namespace
of the `PanfsNetwork` (`<TENANT_NAMESPACE>`). The comments in the file describe the optional fields.

```bash
kubectl apply -f panfsstorageclass.yaml
kubectl -n <TENANT_NAMESPACE> get panfsstorageclass   # the phase must become Ready
kubectl get storageclass <STORAGE_CLASS_NAME>
```

The [StorageClass Guide](../../docs/StorageClass-Guide.md) has the details and the troubleshooting.

## 5. Creating a PersistentVolumeClaim

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: csi-panfs-sample
spec:
  storageClassName: <STORAGE_CLASS_NAME>
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 10Gi
```

```bash
kubectl apply -f pvc.yaml
kubectl get pvc csi-panfs-sample      # the claim must become Bound
```

More workloads are in the [Usage Guide](../../docs/Usage-Guide.md).

## Removing

Delete in the reverse order, with the same files: the workloads, the `PanfsStorageClass`, the `PanfsNetwork`
(while the operator runs, so that it cleans up the nodes), the operator, and the driver.

```bash
kubectl delete -f panfsstorageclass.yaml
kubectl delete -f panfsnetwork.yaml
kubectl delete -f tenant-operator/panfs-tenant-operator.yaml
kubectl delete -f csi-panfs.yaml
```

When something fails, start at [Troubleshooting](../../docs/Troubleshooting.md).
