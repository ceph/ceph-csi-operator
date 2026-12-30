# v1.2.0 Pending Release Notes

## Breaking Changes

- The `csi-snapshot-metadata` sidecar `v1.2.0` authenticates client tokens
  against its `--audience` flag, which the operator sets to the RBD Driver CR
  name. In `v1.1.0` and earlier the flag had no effect and the sidecar used
  `spec.audience` of the `SnapshotMetadataService` CR. A `SnapshotMetadataService`
  CR whose `spec.audience` differs from the Driver CR name (including any
  prefix) now fails every call with `Unauthenticated`. Verify that
  `spec.audience` matches the Driver CR name before upgrading. See
  [RBD snapshot metadata](docs/features/rbd-snapshot-metadata.md).
  If `spec.audience` cannot be changed, either keep the previous sidecar image
  through an image override, or add `--audience=<spec.audience value>` to
  `spec.controllerPlugin.containerExtraArgs["csi-snapshot-metadata"]` of the
  Driver CR. Extra arguments are appended after the operator's arguments, and
  the last `--audience` flag takes effect.

- The `ceph-csi-drivers` chart now inherits unset driver settings from
  `OperatorConfig.spec.driverSpecDefaults`. Set
  `drivers.nfs.snapshotPolicy: volumeSnapshot` to retain the previous NFS chart
  behavior when the operator default is `none`.

## Features

- The `ceph-csi-drivers` chart can scope the CSI plugin Secret access to the
  namespaces that hold the Secrets (`rbac.secretNamespaces`) instead of granting
  cluster-wide access from the node and controller plugin ClusterRoles.
- Support pod-level resource requests and limits for driver pods through the
  `podResources` field of the `nodePlugin` and `controllerPlugin` specs, and
  the corresponding `ceph-csi-drivers` Helm chart values.

## NOTE

The default `csi-snapshot-metadata` sidecar image is updated to `v1.2.0`.
