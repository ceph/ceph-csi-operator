#!/usr/bin/env bash
# Verify that optional RBD and NVMe-oF settings render as objects in ClientProfiles.
set -euo pipefail

chart="${1:-deploy/charts/ceph-csi-drivers}"
helm="${HELM:-helm}"

for driver in rbd nvmeof; do
  values=$(printf '{"clientProfiles":[{"name":"test","cephConnection":{"name":"connection"},"%s":{"radosNamespace":"","cephCsiSecrets":{"controllerPublishSecret":{"name":"","namespace":""}}}}]}' "$driver")
  rendered=$(printf '%s' "$values" | "$helm" template test "$chart" -f - --show-only templates/clientProfiles.yaml)
  if ! grep -Fqx "  $driver: {}" <<< "$rendered"; then
    echo "Expected an empty object for $driver" >&2
    exit 1
  fi

  values=$(printf '{"clientProfiles":[{"name":"test","cephConnection":{"name":"connection"},"%s":{"radosNamespace":"tenant","cephCsiSecrets":{"controllerPublishSecret":{"name":"secret","namespace":"storage"}}}}]}' "$driver")
  rendered=$(printf '%s' "$values" | "$helm" template test "$chart" -f - --show-only templates/clientProfiles.yaml)
  for expected in "  $driver:" "    radosNamespace: tenant" "      controllerPublishSecret:" "        name: secret" "        namespace: storage"; do
    if ! grep -Fqx "$expected" <<< "$rendered"; then
      echo "Missing rendered field for $driver: $expected" >&2
      exit 1
    fi
  done
done

echo "ClientProfile Helm rendering verified"
