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
PanAPI address and the token of the tenant, and a `PanfsTenant` that describes the tenant for the
PanFS Tenant operator. Install one release per tenant, each in its own namespace.

With `network.enabled=true`, the operator puts the nodes of the tenant on the network of the tenant.
Without it (the default), the operator starts no pods, and the nodes reach the realm over their own network,
as in [single-tenant mode](../../docs/Overview.md#single-tenant-mode).

The concepts, the requirements of the tenant network and troubleshooting are in the
[Tenant Guide](../../docs/Tenant.md). The fields and the status of `PanfsTenant` are in the
[PanfsTenant reference](../../docs/Tenant.md#panfstenant-reference).

> **Note:** Installation into the `default` namespace is not permitted. Pass `--namespace <namespace>`.

## Resources created by the chart

- A `Secret` named after the release, with the keys `api` and `token`, and optionally `ca_cert`.
  It is not created when you name your own Secret with `existingSecret`.
- A `PanfsTenant` named after the release, which names that Secret, selects the nodes of the tenant
  and, with `network.enabled=true`, asks for the tenant network.
- A `ServiceAccount`, a `Role` and a `RoleBinding` named `<release>-test`, for the pod of `helm test`.

With `network.enabled=true`, the operator then creates the DaemonSet of the node pods and its permissions
in the same namespace.

## Select the nodes

The value `tenant=<VALUE>` is the short form of the `nodeSelector` `panfs.vdura.com/tenant: <VALUE>`.
It is the value of the node label, not the name of the tenant in the realm; the operator reads that name from the token.
Use `nodeSelector` for nodes that carry other labels. Set `tenant` or `nodeSelector`, not both: the install stops.

The selection works with or without the tenant network. Without `tenant` and `nodeSelector`, all nodes of the cluster
are nodes of the tenant. The labels of the selection, and with the tenant network the label
`panfs.vdura.com/tenant-network=<NAMESPACE>`, are the topology of the StorageClasses of the namespace;
see [Topology](../../docs/Tenant.md#topology).

## Requirements

- **The PanFS Tenant operator is installed**: the [PanFS CSI driver chart](../panfs-csi-driver/Readme.md) is installed
  with `tenantOperator.enabled=true` (the default). The chart checks that the resource kind `PanfsTenant` exists
  and stops otherwise. This proves that the CRDs are installed, not that the operator pod runs.
- **One release per namespace.** The chart stops when the namespace has a `PanfsTenant` of another release.
- **With `existingSecret`, the Secret exists** and has the keys `api` and `token`. The chart checks this too.
- The tenant network itself needs more: a privileged namespace, token permissions, and Calico pinned to the node
  address; see the requirements in the [Tenant Guide](../../docs/Tenant.md).
  Without `network.enabled`, none of this is needed.

Helm reads the `PanfsTenant` resources and the Secret with your permissions. Set `checkNamespace=false` to skip
these checks and let the operator report the state in the status of the resource.

## Install

For a tenant with a network, label the nodes of the tenant, and give the chart the same label value:

```bash
kubectl label node <NODE_NAME> panfs.vdura.com/tenant=<TENANT>

helm install <TENANT> ./ \
    --namespace <TENANT> --create-namespace \
    --set realm.api=<REALM_API> \
    --set realm.token="$(cat <TOKEN_FILE>)" \
    --set network.enabled=true \
    --set tenant=<TENANT>
```

For single-tenant mode, where the nodes reach the realm over their own network, leave out the network and the
node selection. All nodes are nodes of the tenant:

```bash
helm install platform ./ \
    --namespace csi-platform --create-namespace \
    --set realm.api=<REALM_API> \
    --set realm.token="$(cat <TOKEN_FILE>)"
```

[Deploy a tenant](../../docs/Tenant.md#deploy-a-tenant) explains the node selector, a Secret created by hand
(`existingSecret`) and the TLS values `realm.caCert` and `realm.insecureSkipTLSVerify`.

`helm template` has no cluster to ask, so the operator check fails there. Pass
`--api-versions panfs.vdura.com/v1alpha1/PanfsTenant`, or, for `helm lint`, `--set checkOperator=false`.

## Test

The install does not wait for the operator. `helm test` runs a pod that waits until the `PanfsTenant` has the
phase `Ready`, and fails after `test.timeout` (300 seconds):

```bash
helm test <RELEASE> --namespace <NAMESPACE>
kubectl -n <NAMESPACE> describe panfstenant <RELEASE>   # why, when the test fails
```

The test pod uses `test.image`, which must have `kubectl`. Its `Role` may only read the `PanfsTenant` of the
release. A failed test pod stays so that its log can be read; `helm uninstall` does not remove it:
`kubectl -n <NAMESPACE> delete pod <RELEASE>-test`.

With the tenant network, a ready node has the label `panfs.vdura.com/tenant-network=<NAMESPACE>`.
Then create the StorageClass of the tenant with the chart [`panfs-storageclass`](../panfs-storageclass/Readme.md)
in the same namespace. It needs no credentials: the operator takes the Secret from the `PanfsTenant`.

## Upgrade

Run the install command again with the new chart, and pass all the values of the install again, the token too.
With `existingSecret`, the token stays in the Secret and you do not pass it.

## Uninstall

Remove the StorageClasses and the workloads that use volumes of the tenant first. Then:

```bash
helm uninstall <TENANT_NAMESPACE> --namespace <TENANT_NAMESPACE> --wait
```

With the tenant network, the operator then takes the nodes off it; see
[Change or remove a tenant](../../docs/Tenant.md#change-or-remove-a-tenant).

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| checkNamespace | bool | `true` | Check the namespace before anything is created: it has no other `PanfsTenant`, and the Secret that `existingSecret` names exists with the keys `api` and `token`. The install stops with a message otherwise. Helm reads these objects with the permissions of the user who runs it. Set it to `false` to install first and let the operator report the state in the status of the resource. |
| checkOperator | bool | `true` | Stop the install when the PanFS Tenant operator is not installed in the cluster. Set it to `false` for tools that render the chart without a cluster and cannot pass `--api-versions panfs.vdura.com/v1alpha1/PanfsTenant`, for example `helm lint`. |
| detachOnRemoval | string | `null` | Whether a pod removes the tenant interface and detaches its node from the subnet when the node leaves the tenant. Leave it unset (`null`) to use the default of the operator. |
| existingSecret | string | `""` | Name of an existing Secret in the release namespace with the keys `api` and `token`, and optionally `ca_cert` and `insecure_skip_tls_verify`. When it is set, the chart creates no Secret and `realm` is not used. Use it to keep the token out of the Helm values. |
| firewalldZone | string | `null` | firewalld zone of the tenant interface on nodes that run firewalld; an empty string leaves firewalld alone. Leave it unset (`null`) to use the default of the operator. |
| interval | string | `""` | Time between two checks of the tenant network on a node, for example `30s`. Leave it empty to use the default of the operator. |
| network.enabled | bool | `false` | Put the nodes of the tenant on the tenant network (VLAN or VXLAN): the operator runs a pod on every node of the tenant, and the volumes of the tenant are bound to the nodes where the network works. Leave it `false` for a realm that the nodes reach over their own network, for example the platform tenant in single-tenant mode: the operator then starts no pods, and the values `vlanParentInterface`, `interval`, `firewalldZone` and `detachOnRemoval` are not used. |
| nodeSelector | object | `{}` | The nodes of the tenant, by any labels: the long form of `tenant`, for nodes that carry other labels. Set `tenant` or `nodeSelector`, not both. |
| realm.api | string | `""` | PanAPI address of the PanFS realm: a host name or IP address (HTTPS is used), or a full `https://` or `http://` URL. Required unless `existingSecret` is set. |
| realm.caCert | string | `""` | Optional PEM certificate of the CA that signed the realm certificate. Leave empty to use the system trust store. |
| realm.insecureSkipTLSVerify | bool | `false` | Do not verify the realm certificate. Use it for a realm whose certificate cannot be verified, for example because it has no subject alternative name. The connection stays encrypted, but the identity of the realm is not checked: a host that poses as the realm can read the token. Prefer `realm.caCert` where it works. |
| realm.token | string | `""` | PanAPI service account token of the tenant. Required unless `existingSecret` is set. |
| tenant | string | `""` | The nodes of the tenant, as the value of the node label `panfs.vdura.com/tenant`: `tenant=acme` selects the nodes with the label `panfs.vdura.com/tenant=acme`. It is the value of the node label, not the name of the realm tenant, which the operator reads from the token. The volumes of the tenant are bound to these nodes, with or without a tenant network. Without `tenant` and `nodeSelector`, all nodes of the cluster are nodes of the tenant. |
| test.enabled | bool | `true` | Create the ServiceAccount, the Role and the RoleBinding of the test pod with the release. The Role allows reading the PanfsTenant of the release only. With `false`, `helm test` has no test. |
| test.image | string | `"registry.k8s.io/kubectl:v1.33.1"` | Image of the test pod. It must have `kubectl` |
| test.imagePullSecrets | list | `[]` | List of image pull secrets of the test pod, for an image in a private registry |
| test.timeout | string | `"300s"` | How long the test waits for the phase `Ready`. The node pods must start and reach the realm first |
| vlanParentInterface | string | `""` | Only for a realm that places subnets on VLAN segments: the interface of the nodes that carries the VLAN. Leave it empty to use the default of the operator: the interface with the underlay address of the node. |
