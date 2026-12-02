# v1.2.0 Pending Release Notes

## Breaking Changes

## Features

- The `ceph-csi-drivers` chart can scope the CSI plugin Secret access to the
  namespaces that hold the Secrets (`rbac.secretNamespaces`) instead of granting
  cluster-wide access from the node and controller plugin ClusterRoles.

## NOTE

The default `csi-snapshot-metadata` sidecar image is updated to `v1.2.0`.
