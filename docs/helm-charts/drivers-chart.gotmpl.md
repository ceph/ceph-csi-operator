---
title: Ceph-CSI Driver Helm Chart
---
{{ template "generatedDocsWarning" . }}

Creates ceph-csi-operator resources to configure a [ceph-csi](https://github.com/ceph/ceph-csi) drivers using the [Helm](https://helm.sh) package manager.
This chart is a simple packaging of templates that will optionally create ceph-csi-operator resources such as:

* Driver CRs (RBD, CephFS, NFS, NVMe-oF)
* CephConnection that contains the ceph details
* ClientProfile for the RBD/CephFS/NFS clusterID and corresponding configurations
* ClientProfileMapping for disaster recovery
* StorageClass for dynamic volume provisioning
* VolumeSnapshotClass for volume snapshots
* VolumeGroupSnapshotClass for volume group snapshots
* VolumeAttributesClass for volume attributes (QoS, MDS pinning, etc.)
* Secret for Ceph authentication credentials


## Prerequisites

* Kubernetes 1.32+
* Helm 3.x
* The Ceph-CSI operator, configured to watch the release namespace of this
  chart. By default the operator watches only its own namespace; Driver CRs
  created in any other namespace are not reconciled. When installing this
  chart into a namespace other than the operator's, set the operator's
  `controllerManager.manager.env.watchNamespace` value to that namespace (see
  the [operator chart documentation](./operator-chart.md#watching-namespaces)).

See the [Helm support matrix](https://helm.sh/docs/topics/version_skew/) for more details.

## Installing

The Ceph-CSI Drivers helm chart will install the basic components necessary to install [ceph-csi](https://github.com/ceph/ceph-csi) on Kubernetes cluster.

1. Install the Helm chart

The `helm install` command deploys ceph-csi-drivers on the Kubernetes cluster in the default configuration. The [configuration](#configuration) section lists the parameters that can be configured during installation.

ceph-csi-drivers currently publishes artifacts of the ceph-csi drivers to tagged versions.

### **Released version**


```console
helm repo add ceph-csi-operator https://ceph.github.io/ceph-csi-operator/
helm install ceph-csi-drivers --create-namespace --namespace ceph-csi-driver ceph-csi-operator/ceph-csi-drivers
```

For example settings, see the next section or [values.yaml](https://github.com/ceph/ceph-csi-operator/tree/main/deploy/charts/ceph-csi-drivers/values.yaml)

### **OpenShift Installation**

For OpenShift clusters, you must enable OpenShift support and configure the SCC ClusterRole name to match the operator installation:

```console
helm repo add ceph-csi-operator https://ceph.github.io/ceph-csi-operator/
helm install ceph-csi-drivers --create-namespace --namespace ceph-csi-driver \
  --set openshift.enabled=true \
  --set openshift.sccClusterRoleName=ceph-csi-operator-scc-user \
  ceph-csi-operator/ceph-csi-drivers
```

**Important:**
* The operator chart must be installed first with `openshift.enabled=true` to create the SCC and ClusterRole
* The `sccClusterRoleName` must match the ClusterRole created by the operator chart (format: `<operator-release-name>-scc-user`)
* If you used a custom release name for the operator (e.g., `my-operator`), set `sccClusterRoleName=my-operator-scc-user`

This will create ClusterRoleBindings in the driver namespace that bind the driver service accounts to the SCC ClusterRole created by the operator chart.

**Note:** The operator only reads the OperatorConfig from its own namespace.
This chart creates the OperatorConfig in `operatorConfig.namespace`; with the
default empty value it is created in the release namespace, where the operator
ignores it. Set the value to the operator's namespace explicitly.

## Configuration

### Driver defaults and overrides

Drivers inherit omitted settings from `OperatorConfig.spec.driverSpecDefaults`.
Set `operatorConfig.driverSpecDefaults` in the chart to configure shared defaults.
With `operatorConfig.create: false`, the operator reads inherited settings from
the existing OperatorConfig.

Use the commented examples in `values.yaml` to set a value for a specific
driver. For example, `drivers.rbd.deployCsiAddons: false` disables CSI Addons
for RBD even when the operator default is `true`.

NFS now inherits the snapshot policy too. Set
`drivers.nfs.snapshotPolicy: volumeSnapshot` to retain the previous chart behavior
when the operator default is `none`.

Set `drivers.<type>.log` to override log settings for a driver. Helm fills in
any unspecified log fields from the chart's `operatorConfig.driverSpecDefaults.log`
values. Use `rotation.enabled: false` to disable rotation and `verbosity: 0`
to select the default verbosity explicitly.

Set `drivers.<type>.nodePlugin.tolerations` or
`drivers.<type>.controllerPlugin.tolerations` to replace the corresponding
toleration list. Set either list to `[]` to override the default with an empty list.

### Chart values

The following table lists the configurable parameters of the ceph-csi-drivers chart and their default values.

{{ template "chart.valuesTable" . }}

### Troubleshooting log rotation on SELinux-enforcing hosts

If log rotation (`log.rotation.enabled`) uses a hostPath volume (`log.rotation.logHostPath`)
on hosts with SELinux in enforcing mode (for example, OpenShift), the controller plugin
containers need `controllerPlugin.privileged:true` to write the rotated log files, as
Kubernetes does not relabel hostPath volumes for SELinux. See [docs/design/logrotate.md](https://github.com/ceph/ceph-csi-operator/blob/main/docs/design/logrotate.md).

The operator does not automatically make the controller plugin privileged; set the field
explicitly per driver or via `operatorConfig.driverSpecDefaults`. The default
`controllerPlugin.privileged:false` is unchanged for non-SELinux clusters.

In mixed clusters with both SELinux-enforcing and non-SELinux nodes, note that
`controllerPlugin.privileged:true` applies to the controller plugin Deployment as a whole.
Use node affinity and tolerations (`controllerPlugin.affinity`,
`controllerPlugin.tolerations`) to place controller plugin pods on the intended nodes
if you need to restrict where privileged pods run.

### **Development Build**

To deploy from a local build from your development environment:

1. Install the helm chart:

```console
cd deploy/charts/ceph-csi-drivers
helm install ceph-csi-drivers --create-namespace --namespace ceph-csi-driver .
```

## Uninstalling the Chart

To see the currently installed ceph-csi-drivers chart:

```console
helm ls --namespace ceph-csi-driver
```

To uninstall/delete the `ceph-csi-drivers` deployment:

```console
helm delete --namespace ceph-csi-driver ceph-csi-drivers
```

The command removes all the Kubernetes components associated with the chart and deletes the release.
