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

# SELinux with the PanFS CSI Driver

## In short

SELinux (Security-Enhanced Linux) labels every file and process, and its policy decides who may access what.
On a node with SELinux on, a container can use a PanFS volume only when the files have a label it may access.
The driver does not set labels itself. It passes the SELinux mount options of Kubernetes and of the StorageClass
to the PanFS mount. The node OS, the container runtime and the kubelet do the rest.
This page lists what an operator sets on each layer, and why.

```mermaid
flowchart LR
    P["Pod seLinuxOptions"] --> K["kubelet"]
    S["StorageClass mountOptions"] --> K
    K --> D["CSI node pod (csi-panfs-plugin)"]
    D --> M["mount -t panfs -o context=..."]
    M --> F["Files labelled for the container"]
```

## What to set

| Layer             | Setting                                                               | Why                                                                                 |
|-------------------|-----------------------------------------------------------------------|-------------------------------------------------------------------------------------|
| Node OS           | SELinux `enforcing`, policy `targeted`, `container-selinux` installed | The container policy defines `container_t` and `container_file_t`                   |
| Container runtime | containerd: `enable_selinux = true`; CRI-O: `selinux = true`          | The runtime starts containers with their SELinux labels                             |
| Driver chart      | `seLinux: true` (default)                                             | Mounts `/sys/fs/selinux` and `/etc/selinux` of the host into the node pod           |
| Driver chart      | `csi.seLinuxMount: true` (default)                                    | Sets `seLinuxMount` in the `CSIDriver`, so the kubelet may mount with `-o context=` |
| StorageClass      | `mountOptions`, for example `defcontext=...`                          | Sets the default label of files on the volume                                       |
| Workload          | `securityContext.seLinuxOptions` of the pod                           | Gives the pod its label, for example a unique MCS level                             |

On nodes with SELinux off, set `seLinux: false`, or use the manifest
`deploy/k8s/csi-driver/template-csi-panfs-without-selinux.yaml`.

## Check the node

```bash
sestatus                          # must show "enforcing" and "targeted"
rpm -q container-selinux          # RHEL, CentOS, Fedora: install with "dnf install -y container-selinux"
ls -Z /var/lib/kubelet/           # the kubelet directories must have container labels
```

## Examples

The container runtime, in `/etc/containerd/config.toml`:

```toml
[plugins."io.containerd.grpc.v1.cri"]
  enable_selinux = true
```

A StorageClass made by the PanFS Tenant operator, with a default file label (see
[StorageClass Guide](./StorageClass.md)):

```yaml
apiVersion: panfs.vdura.com/v1alpha1
kind: PanfsStorageClass
metadata:
  name: selinux-panfs
  namespace: <TENANT_NAMESPACE>
spec:
  mountOptions:
    - "defcontext=system_u:object_r:container_file_t:s0"
```

`container_file_t` is an example. Choose the type that your policy allows for your workloads.

A pod with its own MCS level. Files it creates get the label `system_u:object_r:container_file_t:s0:c123`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: selinux-test
spec:
  securityContext:
    seLinuxOptions:
      level: "s0:c123"
  containers:
    - name: main
      image: busybox
      command: ["sh", "-c", "touch /mnt/panfs/f && ls -Z /mnt/panfs/f && sleep 3600"]
      volumeMounts:
        - name: data
          mountPath: /mnt/panfs
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: <PVC_NAME>
```

## Expert notes

- **Mount with `context=`.** With `seLinuxMount: true` in the `CSIDriver`, the kubelet can mount the volume with the
  label of the pod instead of relabelling every file. The kubelet needs the feature gates for this:
  `SELinuxMountReadWriteOncePod` for `ReadWriteOncePod` volumes and `SELinuxMount` for all volumes.
  Check which gates your Kubernetes version turns on by default.

  ```yaml
  # /var/lib/kubelet/config.yaml
  featureGates:
    SELinuxMountReadWriteOncePod: true
    SELinuxMount: true
  ```

- **Label of the node pod.** The chart sets no SELinux label on the node plugin. It runs privileged, and on containerd
  a privileged container runs as `spc_t` whatever label the pod asks for. On CRI-O an explicit `container_t` label would
  be applied, and it blocks the PanFS mounts.
- **Booleans.** Kubernetes on SELinux usually needs `setsebool -P container_manage_cgroup 1`.
- **Wrong labels on the node.** Restore them with `restorecon -R /var/lib/kubelet` only when `ls -Z` shows that they
  are wrong.
- **Scope of the driver.** The driver does not relabel files or enforce a policy. Investigate SELinux denials on the
  node, for example with `ausearch -m avc`, not in the driver.
