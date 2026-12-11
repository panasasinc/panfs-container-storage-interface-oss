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

# Troubleshooting the PanFS CSI Driver

## In short

Start here when a PanFS volume does not work.
The flowchart below finds the area of the problem. Each area has a table: symptom, cause, fix.
The tenant network and the StorageClass have their own guides; this page links to them.
[Node labels](#node-labels) lists the labels that decide where the PanFS pods and the pods of PanFS volumes run.
[Known limitations](#known-limitations) lists behaviours that look like faults but are not.
When you cannot fix the problem, [collect data for support](#collect-data-for-support).

The driver talks to the realm only through PanAPI, the REST API of the realm, with a service account token.
The examples use `csi-panfs`, the namespace of the driver.

## Where is the problem?

```mermaid
flowchart TD
    A["Driver pods Running?"] -- no --> B["Driver pods"]
    A -- yes --> C["A csi-panfs-node pod on every worker?"]
    C -- no --> D["KMM module"]
    C -- yes --> E["PanfsTenant Ready?"]
    E -- no --> F["Tenant network"]
    E -- yes --> G["PanfsStorageClass Ready?"]
    G -- no --> H["StorageClass"]
    G -- yes --> I["Claim Bound?"]
    I -- no --> J["Claim stays Pending"]
    J -- "HTTP 401/403 or TLS error" --> L["Auth and TLS to PanAPI"]
    I -- yes --> K["Pod mount fails"]
```

Check each step with these commands:

```bash
kubectl -n csi-panfs get pods -o wide                              # driver pods
kubectl get nodes -l kmm.node.kubernetes.io/csi-panfs.panfs.ready  # nodes with the PanFS module
kubectl get panfstenants,panfsstorageclasses -A                   # tenant networks and StorageClasses
kubectl -n <NAMESPACE> get pvc,pod                                 # the workload
```

| Area                                                           | Go to                                             |
|----------------------------------------------------------------|---------------------------------------------------|
| Driver pods do not start                                       | [Driver pods](#driver-pods)                       |
| No node pod on a worker, the PanFS module is missing           | [KMM module](#kmm-module)                         |
| `PanfsTenant` is not `Ready`                                   | [Tenant network](#tenant-network)                 |
| `PanfsStorageClass` is not `Ready`                             | [StorageClass](#storageclass)                     |
| The claim stays `Pending`                                      | [Claim stays Pending](#claim-stays-pending)       |
| The log shows HTTP 401, 403 or a certificate error             | [Auth and TLS to PanAPI](#auth-and-tls-to-panapi) |
| The claim is `Bound`, but the pod stays in `ContainerCreating` | [Pod mount fails](#pod-mount-fails)               |

## Node labels

Five node labels decide where the PanFS parts run and where the pods of a PanFS volume can be scheduled.
The cluster administrator sets two of them; the other components set the rest.

| Label                                          | Set by                                                               | Value                | Used for                                                                                                                     |
|:-----------------------------------------------|:---------------------------------------------------------------------|:---------------------|:-----------------------------------------------------------------------------------------------------------------------------|
| `node-role.kubernetes.io/worker`               | Cluster administrator or the cluster installer                       | `""`                 | `kmm.selector` of the driver chart: the nodes on which KMM loads the PanFS kernel module. Without KMM, `nodeServer.selector` |
| `kmm.node.kubernetes.io/csi-panfs.panfs.ready` | KMM, after it loads the module                                       | `""`                 | Node selector of the CSI node DaemonSet: the CSI node pods run only on these nodes                                           |
| `node.kubernetes.io/csi-driver.panfs.ready`    | CSI node plugin: `true` at start, `""` at shutdown                   | `true`               | Topology that the node plugin reports. It does not decide where pods run                                                     |
| `panfs.vdura.com/tenant`                       | Cluster administrator                                                | `<TENANT>`           | `nodeSelector` of the `PanfsTenant` (chart value `tenant`): node pods run only on these nodes; part of the topology          |
| `panfs.vdura.com/tenant-network`               | Tenant network pod, while a director answers on the tenant interface | `<TENANT_NAMESPACE>` | `allowedTopologies` of the StorageClass, with a tenant network: the node affinity of every volume of the tenant              |

The labels form two independent chains:

| Chain  | Labels, in order                                                                                     | Result                                     |
|:-------|:-----------------------------------------------------------------------------------------------------|:-------------------------------------------|
| Driver | `node-role.kubernetes.io/worker` → `kmm...panfs.ready` → `node.kubernetes.io/csi-driver.panfs.ready` | A CSI node pod can mount PanFS volumes     |
| Tenant | `panfs.vdura.com/tenant` → `panfs.vdura.com/tenant-network` (the second only with a tenant network)  | The pods of a tenant volume go to the node |

The scheduler follows only the tenant chain. A node with `panfs.vdura.com/tenant` but without the KMM ready label
is a node of the tenant (with a tenant network, it joins the network and gets the ready label), so pods of tenant
volumes are scheduled on it, but no CSI node pod runs there and their mounts fail. So the `panfs.vdura.com/tenant` label belongs only on nodes in `kmm.selector`.
The PanFS Tenant operator reports such a node: the condition `CSIDriverReady` of the `PanfsTenant` turns `False`
and a `CSIDriverMissing` warning names the node; see the [Tenant Guide](Tenant.md#phase-ready-but-mounts-fail-on-some-nodes).
It does not stop the scheduling. Check both chains with:

```bash
kubectl get nodes -l kmm.node.kubernetes.io/csi-panfs.panfs.ready          # nodes with the PanFS module
kubectl get nodes -L panfs.vdura.com/tenant,panfs.vdura.com/tenant-network  # tenant nodes and ready nodes
```

Some clusters do not set `node-role.kubernetes.io/worker`. There, KMM loads the module on no node and no CSI node
pod starts: set `kmm.selector` to a label that the nodes have.

Two keys look like node labels but are not:

| Key                                                                         | Where                                                                                                           | Purpose                                |
|:----------------------------------------------------------------------------|:----------------------------------------------------------------------------------------------------------------|:---------------------------------------|
| `panfs.vdura.com/tenant-network-name`                                       | Label on the objects that the operator creates for a `PanfsTenant`, such as its DaemonSet; not on pods or nodes | Links them to the `PanfsTenant`        |
| `panfs.vdura.com/tenant-network-overlay-ip`, `...-interface`, `...-message` | Annotations on the node                                                                                         | Information about the tenant interface |

## Known limitations

These behaviours are by design or come from Kubernetes. They are not faults, but they often look like faults.

| Limitation                                                                                                            | What to do                                                                                                                | Details                                              |
|:----------------------------------------------------------------------------------------------------------------------|:--------------------------------------------------------------------------------------------------------------------------|:-----------------------------------------------------|
| Pods of tenant volumes are still scheduled to a tenant node without a CSI node pod; the operator only reports it      | Put the tenant label only on nodes in `kmm.selector`; watch the condition `CSIDriverReady`                                | [Node labels](#node-labels)                          |
| The KMM ready label has an empty value, so `kubectl get nodes -L <label>` shows a blank column                        | Filter with `-l <label>`                                                                                                  | [KMM](./KMM.md)                                      |
| `ReadWriteOnce` does not stop a second node from mounting the volume: the driver has no attach step                   | Use `ReadWriteOncePod` when exactly one pod may use the volume                                                            | [Usage guide](./Readme.md#one-node-volume-rwo)       |
| `WaitForFirstConsumer` cannot be used when the `PanfsTenant` binds volumes to nodes (network or node selector)        | Use the default `Immediate`                                                                                               | [StorageClass, Limits](./StorageClass.md#limits)     |
| One `PanfsTenant` per namespace; with more, the `PanfsStorageClass` shows `PanfsTenantUnclear`                        | Use one namespace per tenant                                                                                              | [StorageClass, Limits](./StorageClass.md#limits)     |
| A StorageClass name is unique in the cluster; a second `PanfsStorageClass` with the name shows `StorageClassConflict` | Give each `PanfsStorageClass` a name of its own                                                                           | [StorageClass, Limits](./StorageClass.md#limits)     |
| A tenant with volumes cannot move to another namespace: the volumes keep their node affinity                          | Keep the namespace for the life of the volumes                                                                            | [StorageClass, Limits](./StorageClass.md#limits)     |
| Operator failures are events of the type `Error`, not `Warning`; Kubernetes keeps events for about one hour           | List them with `--field-selector type=Error`; the status shows the current state                                          | [Tenant guide](./Tenant.md#troubleshooting)          |
| Helm installs the CRDs of the operator only once; it never upgrades or deletes them                                   | After a chart upgrade, `kubectl apply --server-side -f charts/panfs-csi-driver/crds/`; delete them by hand at uninstall   | [Driver chart](../charts/panfs-csi-driver/Readme.md) |
| A static volume gets no mount address from the CSI controller                                                         | Set the attribute `panfs.csi.vdura.com/rmlist` when the realm serves the volume from another address than the PanAPI host | [Usage guide](./Readme.md#static-volume)             |
| Volume encryption is not supported with PanAPI                                                                        | Keep `kmm.encryptionSupport=false`                                                                                        | [Driver chart](../charts/panfs-csi-driver/Readme.md) |

## Driver pods

The chart creates the Deployment `csi-panfs-controller` and the DaemonSet `csi-panfs-node`.
Their main container is `csi-panfs-plugin`.

```bash
kubectl -n csi-panfs get pods -o wide
kubectl -n csi-panfs describe pod <POD_NAME>
kubectl -n csi-panfs logs <POD_NAME> -c csi-panfs-plugin --previous
```

The plugin logs at level 2 by default: each volume operation and its result. Level 4 adds the capability and probe
calls. To also see each PanAPI request and the mount command, raise `csi.logLevel` to 5, and set it back after the
debugging: level 5 is verbose.

```bash
helm upgrade csi-panfs charts/panfs-csi-driver -n csi-panfs --reset-then-reuse-values --set csi.logLevel=5 --wait
```

| Symptom                                         | Cause                                                       | Fix                                                                 |
|-------------------------------------------------|-------------------------------------------------------------|---------------------------------------------------------------------|
| `ImagePullBackOff` on a node pod                | Wrong DFC registry or tag, or no pull Secret                | Check `dfc.privateRegistry`, `dfc.version`, `imagePullSecrets`      |
| The pods are rejected by Pod Security admission | The node pod is privileged and mounts host paths            | Label the namespace `pod-security.kubernetes.io/enforce=privileged` |
| No `csi-panfs-node` pod on a worker, KMM is on  | The node pod runs only on nodes where KMM loaded the module | See [KMM module](#kmm-module)                                       |
| No `csi-panfs-node` pod on a worker, KMM is off | The node does not match `nodeServer.selector`               | Label the node, or change `nodeServer.selector`                     |
| `CrashLoopBackOff`                              | The plugin exits at start                                   | Read the log of `csi-panfs-plugin` with `--previous`                |

## KMM module

Kernel Module Management (KMM) loads the PanFS kernel module on the nodes and labels each node where the module is
loaded. The causes and fixes are in the troubleshooting part of [KMM](./KMM.md#troubleshooting).

```bash
kubectl -n csi-panfs describe module panfs
kubectl get nodes -l kmm.node.kubernetes.io/csi-panfs.panfs.ready   # nodes with the module loaded
```

## Tenant network

A `PanfsTenant` describes a tenant. With `network.enabled=true`, the PanFS Tenant operator attaches the labelled nodes
to the network of the tenant. Without it, the operator starts no pods, and the phase shows whether the tenant and its
selected nodes are in order. The causes and fixes are in the troubleshooting part of the [Tenant Guide](./Tenant.md).

```bash
kubectl get panfstenants -A -o wide
kubectl -n <TENANT_NAMESPACE> describe panfstenant <NAME>
```

## StorageClass

A `PanfsStorageClass` makes the StorageClass for a tenant. The causes and fixes are in the troubleshooting part of
the [StorageClass Guide](./StorageClass.md).

```bash
kubectl get panfsstorageclasses -A -o wide
kubectl -n <NAMESPACE> describe panfsstorageclass <NAME>
```

## Claim stays Pending

The CSI controller creates the volume through PanAPI. Its log shows the error and the reply of PanAPI.

```bash
kubectl -n <NAMESPACE> describe pvc <PVC_NAME>
kubectl -n csi-panfs logs -l app=csi-panfs-controller -c csi-panfs-plugin --tail=200
kubectl -n csi-panfs logs -l app=csi-panfs-controller -c csi-provisioner --tail=200
```

| Symptom                                                                            | Cause                                                                                     | Fix                                                                                                                                     |
|------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------|
| No event on the claim                                                              | No StorageClass, or its provisioner is not `com.vdura.csi.panfs`                          | Check `kubectl get storageclass <NAME> -o yaml`                                                                                         |
| `missing api in secrets` or `missing token in secrets`                             | The Secret lacks the key `api` or `token`                                                 | Create the Secret again with the keys `api` and `token`                                                                                 |
| `no storageset is assigned to the tenant of the token`                             | The tenant has no storageset                                                              | Assign a storageset to the tenant in the realm                                                                                          |
| `no storageset named "..." is assigned to the tenant`                              | The `storageset` parameter names a storageset the tenant lacks                            | Fix the parameter, or remove it to use the first assigned one                                                                           |
| `HTTP 404: Storageset assignment <N> not found`                                    | The `storageset` parameter names a storageset that is not assigned to the platform tenant | Assign that storageset, as [Storage set](./Installation.md#21-storage-set) shows, or change the parameter                               |
| `Requested hard quota ... exceeds the 0 bytes available on storageset ...`         | The hard quotas of the volumes of the tenant use up its quota on the storageset           | Delete volumes that are not needed, or raise the quota of the tenant in the realm                                                       |
| `parameter ... is not supported`                                                   | The StorageClass has `description`, `encryption` or `recovery`                            | Remove it; `recovery` is now `recoverypriority`                                                                                         |
| `panfs.csi.vdura.com/... must be one of`, `... is not integer`, `... is not valid` | A parameter value is not allowed                                                          | Create a StorageClass with a valid value; see the [parameters](../charts/panfs-storageclass/Readme.md#panfs-specific-volume-parameters) |
| HTTP 401, 403 or a certificate error                                               | PanAPI rejects the token or the connection                                                | See [Auth and TLS to PanAPI](#auth-and-tls-to-panapi)                                                                                   |

## Auth and TLS to PanAPI

The Secret of the realm has the keys `api` (the PanAPI address), `token`, and optionally `ca_cert` and
`insecure_skip_tls_verify`. Check that the keys exist. Do not print the values: the token is a password.

```bash
kubectl -n <NAMESPACE> get secret <SECRET_NAME> -o jsonpath='{.data}' | jq 'keys'
kubectl -n csi-panfs logs -l app=csi-panfs-controller -c csi-panfs-plugin | grep -i -E 'HTTP 40|x509|certificate'
```

| Symptom                                                | Cause                                                             | Fix                                                                                                                                              |
|--------------------------------------------------------|-------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------|
| HTTP 401                                               | The token is wrong, expired or revoked                            | Put a valid service account token in the Secret                                                                                                  |
| HTTP 403                                               | The service account lacks a permission                            | Grant the permissions of [Permissions per operation](./Overview.md#permissions-per-operation); for the platform tenant, the role `storage-admin` |
| `invalid header field value for "Authorization"`       | The `token` key of the Secret ends with a newline                 | Install the tenant again with `--set realm.token="$(cat <TOKEN_FILE>)"`, not `--set-file`                                                        |
| `x509: certificate signed by unknown authority`        | The realm certificate is signed by a private CA                   | Add the PEM certificate of the CA to the Secret key `ca_cert` (tenant chart: `realm.caCert`)                                                     |
| A certificate error that names a host                  | The certificate does not name the address in `api`                | Use an address that the certificate names                                                                                                        |
| `x509: certificate relies on legacy Common Name field` | The certificate has no subject alternative name                   | Get a certificate with a subject alternative name; `ca_cert` does not help                                                                       |
| Timeout or `connection refused`                        | The controller does not reach PanAPI (HTTPS, port 443 by default) | Open the path from the controller nodes to PanAPI                                                                                                |

For a test realm only, the Secret key `insecure_skip_tls_verify: "true"` turns the certificate check off.
A host that poses as the realm can then read the token.

## Pod mount fails

The claim is `Bound`, but the pod does not start. The node pod mounts the volume with the PanFS kernel client.

```bash
kubectl -n <NAMESPACE> describe pod <POD_NAME>
kubectl -n csi-panfs logs <NODE_POD_ON_THAT_NODE> -c csi-panfs-plugin --tail=200
kubectl get pv <PV_NAME> -o jsonpath='{.spec.csi.volumeAttributes.panfs\.csi\.vdura\.com/rmlist}'
```

The last command shows the mount addresses of the tenant network that the controller passed to the node.

| Symptom                                                    | Cause                                                                                        | Fix                                                                                         |
|------------------------------------------------------------|----------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------|
| `driver name com.vdura.csi.panfs not found`                | No CSI node pod runs on that node, for example a tenant node outside `kmm.selector`          | See [Driver pods](#driver-pods) and [Node labels](#node-labels)                             |
| The mount times out                                        | With a tenant network, the node is not on the network of the tenant                          | Label the node for the tenant; see [Tenant network](#tenant-network)                        |
| The PV has no `rmlist` attribute                           | The token may not read the subnets, or the tenant has no subnet                              | Grant the subnet permissions, or create the subnet of the tenant                            |
| The mount is refused                                       | Without `rmlist`, the node mounts from the PanAPI host                                       | Fix the cause of the missing `rmlist`                                                       |
| `the realm holds more than the default tenant ... refused` | With the platform tenant, the realm also holds tenants and refuses mounts on its own network | Allow mounts from the platform tenant, as [Network](./Installation.md#22-network) shows     |
| `Permission denied` inside the container on SELinux        | The files have the wrong SELinux label                                                       | See [SELinux.md](./SELinux.md)                                                              |
| `Permission denied` inside the container                   | Owner and permissions of the volume                                                          | Set `panfs.csi.vdura.com/user`, `group` and the `*perm` parameters, or `fsGroup` in the pod |
| The pod runs on a node outside the tenant                  | The workload has no node rule                                                                | Use a StorageClass from a `PanfsStorageClass`                                               |

Test from the node that it reaches a mount address. PanFS also needs its client ports open between the nodes and
the realm (typically 106, 988 and 7406).

```bash
kubectl debug node/<NODE_NAME> -it --image=nicolaka/netshoot -- ping -c 3 <MOUNT_ADDRESS>
```

## Collect data for support

The script [collect-csi-diagnostics.sh](./scripts/collect-csi-diagnostics.sh) collects the data below and more
into a directory `panfs-csi-diagnostics-<TIMESTAMP>` and the archive `panfs-csi-diagnostics-<TIMESTAMP>.tar.gz`.
It needs `kubectl` with read access to the whole cluster; `helm` is optional. Of a Secret it reads only the names
of the keys, never the values. Set `DRIVER_NAMESPACE` when the driver is not in `csi-panfs`.

```bash
bash docs/scripts/collect-csi-diagnostics.sh
```

Read the files before you send them: logs can hold addresses of your realm.
To collect by hand, use these commands. Never print the values of a Secret.

```bash
# Cluster and nodes
kubectl version
kubectl get nodes -o wide --show-labels

# Driver
kubectl -n csi-panfs get all -o wide
kubectl -n csi-panfs describe pods
kubectl -n csi-panfs logs -l app=csi-panfs-controller --all-containers --prefix --tail=1000
kubectl -n csi-panfs logs -l app=csi-panfs-node --all-containers --prefix --tail=1000
kubectl get csidriver com.vdura.csi.panfs -o yaml
kubectl get csinode

# KMM
kubectl -n kmm-operator-system get pods
kubectl -n csi-panfs get module panfs -o yaml
kubectl get nodemodulesconfigs -o yaml

# Tenant operator, tenant networks, StorageClasses
kubectl -n csi-panfs logs deployment/panfs-tenant-operator --tail=2000   # the operator is part of the driver chart
kubectl get panfstenants,panfsstorageclasses -A -o wide
kubectl -n <TENANT_NAMESPACE> describe panfstenant <NAME>
kubectl -n <TENANT_NAMESPACE> logs -l app=panfs-tenant-network-<NAME> --prefix --tail=300
kubectl -n <TENANT_NAMESPACE> get events --sort-by=.lastTimestamp
kubectl get nodes -L panfs.vdura.com/tenant,panfs.vdura.com/tenant-network
kubectl get storageclass -o yaml

# Workload
kubectl get pv
kubectl -n <NAMESPACE> describe pvc,pod
kubectl get events -A --sort-by=.lastTimestamp | tail -200
```

Send the archive with a short description of the problem and the steps that cause it.
