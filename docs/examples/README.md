# Example CRs for manifest-based installs

Example custom resources for configuring the Ceph-CSI operator without
Helm.

## Prerequisites

- The Ceph-CSI operator is installed:
  ```console
  kubectl create -f deploy/all-in-one/install.yaml
  ```
- A running Ceph cluster.

## Apply the examples

1. In `cephconnection.yaml`, replace `REPLACE_WITH_MONITOR_IP` with the
   address of a Ceph monitor. `ceph mon dump` lists the monitors.
2. Apply the drivers you use, then the CephConnection and the
   ClientProfile. For RBD and CephFS:
   ```console
   kubectl apply -f docs/examples/rbd/driver.yaml
   kubectl apply -f docs/examples/cephfs/driver.yaml
   kubectl apply -f docs/examples/cephconnection.yaml
   kubectl apply -f docs/examples/clientprofile.yaml
   ```
   The NFS and NVMe-oF drivers, `nfs/driver.yaml` and
   `nvmeof/driver.yaml`, are optional.

The other files are optional. To set defaults for all drivers, apply
`operatorconfig.yaml` before the drivers. Apply `image-set.yaml` and
`encryption-kms-config.yaml` only if a Driver or the OperatorConfig refers
to them, and before that resource.

## Files

| File | Kind | Contents | Required |
|------|------|----------|----------|
| `{rbd,cephfs,nfs,nvmeof}/driver.yaml` | Driver | One CSI driver each | At least one |
| `cephconnection.yaml` | CephConnection | Ceph monitor addresses | Yes |
| `clientprofile.yaml` | ClientProfile | Client settings for one Ceph cluster | Yes |
| `operatorconfig.yaml` | OperatorConfig | Defaults for all drivers | Optional |
| `image-set.yaml` | ConfigMap | Container image overrides | Optional |
| `encryption-kms-config.yaml` | ConfigMap | KMS configuration for encrypted volumes | Optional |
| `rbd/addons-fencing.yaml` | Driver | RBD driver with CSI-Addons and fencing. Use it instead of `rbd/driver.yaml`. | Optional |

## Change settings

Optional fields are commented out in each file. Uncomment the ones you
want to set. To set a field for all drivers, use `operatorconfig.yaml`. A
value set in a driver's file overrides it for that driver.

## Notes

- Create the resources in the operator's namespace,
  `ceph-csi-operator-system` in these files. To use another namespace,
  change it in every file. The operator must watch that namespace.
- The OperatorConfig must be named `ceph-csi-operator-config`, unless the
  operator's `OPERATOR_CONFIG_NAME` environment variable is set.
- Use the ClientProfile name, `storage`, as the `clusterID` in
  StorageClasses and VolumeSnapshotClasses.
- For Secrets, StorageClasses, VolumeSnapshotClasses and PVCs, see the
  [ceph-csi examples](https://github.com/ceph/ceph-csi/tree/devel/examples).

## Rook

On Rook v1.20 and later:

- Do not apply `cephconnection.yaml` or `clientprofile.yaml`. Rook's code
  creates both, along with the CSI secrets.
- Do not apply `operatorconfig.yaml`. Rook's `operator.yaml` contains the
  OperatorConfig and the RBD and CephFS Drivers.
- Keep Rook's driver names, such as `rook-ceph.rbd.csi.ceph.com`, and
  Rook's ClientProfile name, which is the cluster namespace.
- To change a setting, edit Rook's Driver or OperatorConfig, in your copy
  of `operator.yaml` or with `kubectl edit`.
- Rook's image ConfigMap is `rook-csi-operator-image-set-configmap`.
