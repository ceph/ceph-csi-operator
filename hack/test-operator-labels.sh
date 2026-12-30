#!/usr/bin/env bash
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)/deploy/charts/ceph-csi-operator"
rendered="$(helm template test "$chart" --show-only templates/deployment.yaml \
  --set-string 'controllerManager.deploymentLabels.team=deployment-team,controllerManager.podLabels.team=pod-team,controllerManager.podLabels.control-plane=invalid')"

grep -Fxq '    team: deployment-team' <<< "$rendered"
grep -Fxq '        team: pod-team' <<< "$rendered"
grep -Fxq '        control-plane: ceph-csi-op-controller-manager' <<< "$rendered"
if grep -q 'control-plane: invalid' <<< "$rendered"; then
  echo 'custom labels replaced a required selector' >&2
  exit 1
fi
