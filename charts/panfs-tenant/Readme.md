<!--
  # Copyright 2025 VDURA Inc.
  #
  # Licensed under the Apache License, Version 2.0 (the "License");
  # you may not use this file except in compliance with the License.
  # You may obtain a copy of the License at
  #
  #     http://www.apache.org/licenses/LICENSE-2.0
  #
  # Unless required by applicable law or agreed to in writing, software
  # distributed under the License is distributed on an "AS IS" BASIS,
  # WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
  # See the License for the specific language governing permissions and
  # limitations under the License.
-->

# panfs-tenant

PanFS Tenant Chart

![Version: 2.0.0](https://img.shields.io/badge/Version-2.0.0-informational?style=flat-square) ![AppVersion: 2.0.0](https://img.shields.io/badge/AppVersion-2.0.0-informational?style=flat-square)

## In short

This chart holds what one PanFS tenant needs in a Kubernetes cluster, in one Helm release: a Secret with the
PanAPI address and the token of the tenant, and a `PanfsNetwork` that asks the PanFS Tenant operator to put the
selected nodes on the network of the tenant. Install one release per tenant, each in its own namespace.

The concepts, the requirements of the tenant network and troubleshooting are in the
[Tenant Guide](../../docs/Tenant-Guide.md). The fields and the status of `PanfsNetwork` are in the
[operator chart readme](../panfs-tenant-operator/Readme.md).

> **Note:** Installation into the `default` namespace is not permitted. Pass `--namespace <namespace>`.

## Resources created by the chart

- A `Secret` named after the release, with the keys `api` and `token`, and optionally `ca_cert`.
  It is not created when you name your own Secret with `existingSecret`.
- A `PanfsNetwork` named after the release, which names that Secret.
- A `ServiceAccount`, a `Role` and a `RoleBinding` named `<release>-test`, for the pod of `helm test`.

The operator then creates the DaemonSet of the node pods and its permissions in the same namespace.

## Requirements

- **The PanFS Tenant operator is installed** (chart [`panfs-tenant-operator`](../panfs-tenant-operator/Readme.md)).
  The chart checks that the resource kind `PanfsNetwork` exists and stops otherwise. This proves that the operator
  chart is installed, not that the operator pod runs.
- **One release per namespace.** The chart stops when the namespace has a `PanfsNetwork` of another release.
- **With `existingSecret`, the Secret exists** and has the keys `api` and `token`. The chart checks this too.
- The tenant network itself needs more: a privileged namespace, token permissions, and Calico pinned to the node
  address; see the requirements in the [Tenant Guide](../../docs/Tenant-Guide.md).

Helm reads the `PanfsNetwork` resources and the Secret with your permissions. Set `checkNamespace=false` to skip
these checks and let the operator report the state in the status of the resource.

## Install

Label the nodes of the tenant with a label of your choice, and give the chart the same label:

```bash
kubectl label node <NODE_NAME> panfs.vdura.com/tenant=<TENANT_NAMESPACE>

helm upgrade --install <TENANT_NAMESPACE> ./ \
    --namespace <TENANT_NAMESPACE> --create-namespace \
    --set realm.api=<PANAPI_ADDRESS> \
    --set realm.token=<TOKEN> \
    --set 'nodeSelector.panfs\.vdura\.com/tenant=<TENANT_NAMESPACE>'
```

Without `nodeSelector`, all nodes of the cluster are used, the control plane nodes included.
A label key with dots needs a backslash before each dot on the command line; a values file needs none.

To keep the token out of the Helm values, create the Secret yourself and name it with `existingSecret`:

```bash
kubectl create namespace <TENANT_NAMESPACE>
kubectl -n <TENANT_NAMESPACE> create secret generic <TENANT_NAMESPACE>-credentials \
    --from-literal=api=<PANAPI_ADDRESS> \
    --from-literal=token=<TOKEN>

helm upgrade --install <TENANT_NAMESPACE> ./ --namespace <TENANT_NAMESPACE> \
    --set existingSecret=<TENANT_NAMESPACE>-credentials \
    --set 'nodeSelector.panfs\.vdura\.com/tenant=<TENANT_NAMESPACE>'
```

For a realm certificate signed by a private CA, add `--set-file realm.caCert=ca.pem`.
For a test realm whose certificate cannot be verified, add `--set realm.insecureSkipTLSVerify=true`;
the connection stays encrypted, but a host that poses as the realm can then read the token.

`helm template` has no cluster to ask, so the operator check fails there. Pass
`--api-versions panfs.vdura.com/v1alpha1/PanfsNetwork`, or, for `helm lint`, `--set checkOperator=false`.

## Test

The install does not wait for the node pods. `helm test` runs a pod that waits until the `PanfsNetwork` has the
phase `Ready`, and fails after `test.timeout` (300 seconds):

```bash
helm test <TENANT_NAMESPACE> --namespace <TENANT_NAMESPACE>
kubectl -n <TENANT_NAMESPACE> describe panfsnetwork <TENANT_NAMESPACE>   # why, when the test fails
```

The test pod uses `test.image`, which must have `kubectl`. Its `Role` may only read the `PanfsNetwork` of the
release. A failed test pod stays so that its log can be read; `helm uninstall` does not remove it:
`kubectl -n <TENANT_NAMESPACE> delete pod <TENANT_NAMESPACE>-test`.

A ready node has the label `panfs.vdura.com/tenant-network=<TENANT_NAMESPACE>`.
Then create the StorageClass of the tenant with the chart [`panfs-storageclass`](../panfs-storageclass/Readme.md)
in the same namespace.

## Uninstall

Remove the StorageClasses and the workloads that use volumes of the tenant first. Then:

```bash
helm uninstall <TENANT_NAMESPACE> --namespace <TENANT_NAMESPACE> --wait
```

The operator takes the nodes off the tenant network: every node pod removes the ready label and the tenant
interface, and detaches its node in the realm. Until that is done, the `PanfsNetwork` shows the phase `Removing`.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| checkNamespace | bool | `true` | Check the namespace before anything is created: it has no other `PanfsNetwork`, and the Secret that `existingSecret` names exists with the keys `api` and `token`. The install stops with a message otherwise. Helm reads these objects with your permissions. Set it to `false` to install first and let the operator report the state in the status of the resource. |
| checkOperator | bool | `true` | Stop the install when the PanFS Tenant operator is not installed in the cluster. Set it to `false` for tools that render the chart without a cluster and cannot pass `--api-versions panfs.vdura.com/v1alpha1/PanfsNetwork`, for example `helm lint`. |
| detachOnRemoval | string | `null` | Whether a pod removes the tenant interface and detaches its node from the subnet when the node leaves the tenant. Leave it unset (`null`) to use the default of the operator. |
| existingSecret | string | `""` | Name of an existing Secret in the release namespace with the keys `api` and `token`, and optionally `ca_cert`. When it is set, the chart creates no Secret and `realm` is not used. Use it to keep the token out of the Helm values. |
| firewalldZone | string | `null` | firewalld zone of the tenant interface on nodes that run firewalld; an empty string leaves firewalld alone. Leave it unset (`null`) to use the default of the operator. |
| interval | string | `""` | Time between two checks of the tenant network on a node, for example `30s`. Leave it empty to use the default of the operator. |
| nodeSelector | object | `{}` | Labels that select the nodes of the tenant. Without them, all nodes of the cluster are put on the tenant network. |
| realm.api | string | `""` | PanAPI address of the PanFS realm: a host name or IP address (HTTPS is used), or a full `https://` or `http://` URL. |
| realm.caCert | string | `""` | Optional PEM certificate of the CA that signed the realm certificate. Leave empty to use the system trust store. |
| realm.insecureSkipTLSVerify | bool | `false` | Do not verify the realm certificate. Use it for a realm whose certificate cannot be verified, for example because it has no subject alternative name. The connection stays encrypted, but the identity of the realm is not checked: a host that poses as the realm can read the token. Prefer `realm.caCert` where it works. |
| realm.token | string | `""` | PanAPI service account token of the tenant |
| test.enabled | bool | `true` | Create the ServiceAccount, the Role and the RoleBinding of the test pod with the release. The Role allows reading the PanfsNetwork of the release only. With `false`, `helm test` has no test. |
| test.image | string | `"registry.k8s.io/kubectl:v1.33.1"` | Image of the test pod. It must have `kubectl` |
| test.imagePullSecrets | list | `[]` | List of image pull secrets of the test pod, for an image in a private registry |
| test.timeout | string | `"300s"` | How long the test waits for the phase `Ready`. The node pods must start and reach the realm first |
| vlanParentInterface | string | `""` | Only for a realm that places subnets on VLAN segments: the interface of the nodes that carries the VLAN. Leave it empty to use the default of the operator: the interface with the underlay address of the node. |
