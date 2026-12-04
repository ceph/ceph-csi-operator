#!/usr/bin/env bash
#
# Verify the opt-in Secret RBAC scoping of the ceph-csi-drivers chart:
#   1. default: cluster-wide Secret rules, no namespaced Secret Roles
#   2. rbac.secretNamespaces: no cluster-wide Secret rules (ServiceAccount rules
#      are unaffected), one Role with the ClusterRole verbs (get, list, watch)
#      and one RoleBinding per driver plugin and namespace
#   3. rbac.grantServiceAccountAccess=false: cluster-wide ServiceAccount rules
#      are dropped
#
# Usage: hack/verify-drivers-chart-secret-rbac.sh [chart-dir]

set -euo pipefail

CHART_DIR="${1:-deploy/charts/ceph-csi-drivers}"
HELM="${HELM:-helm}"

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Count the rules of a ClusterRole document that reference a resource.
cluster_role_rule_count() {
  local file="$1" resource="$2"
  awk '/^kind: ClusterRole$/,/^---$/' "${file}" | grep -c "^  - ${resource}$" || true
}

count_kind() {
  grep -c "^kind: $2$" "$1" || true
}

echo "Rendering the chart with the default values"
"${HELM}" template test "${CHART_DIR}" > "${tmpdir}/default.yaml"

default_secret_rules="$(cluster_role_rule_count "${tmpdir}/default.yaml" secrets)"
default_sa_rules="$(cluster_role_rule_count "${tmpdir}/default.yaml" serviceaccounts)"

[[ "${default_secret_rules}" -gt 0 ]] || fail "default values do not render any Secret rule"
[[ "${default_sa_rules}" -gt 0 ]] || fail "default values do not render any ServiceAccount rule"
if grep -q '^  name: .*-secrets-r$' "${tmpdir}/default.yaml"; then
  fail "default values render namespaced Secret Roles"
fi

echo "Rendering the chart with rbac.secretNamespaces set"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets,tenant-a}' > "${tmpdir}/scoped.yaml"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets,tenant-a}' \
  --show-only templates/secret-rbac.yaml > "${tmpdir}/scoped-secret-rbac.yaml"

scoped_secret_rules="$(cluster_role_rule_count "${tmpdir}/scoped.yaml" secrets)"
scoped_sa_rules="$(cluster_role_rule_count "${tmpdir}/scoped.yaml" serviceaccounts)"

[[ "${scoped_secret_rules}" -eq 0 ]] || fail "ClusterRoles still grant access to Secrets: ${scoped_secret_rules}"
[[ "${scoped_sa_rules}" -eq "${default_sa_rules}" ]] ||
  fail "ServiceAccount rules are affected by Secret scoping: ${scoped_sa_rules} != ${default_sa_rules}"

secret_roles="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" Role)"
secret_bindings="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" RoleBinding)"
secret_watch_verbs="$(grep -c '^  - watch$' "${tmpdir}/scoped-secret-rbac.yaml" || true)"

[[ "${secret_roles}" -gt 0 ]] || fail "no namespaced Secret Role was rendered"
[[ "${secret_roles}" -eq "${secret_bindings}" ]] ||
  fail "rendered ${secret_roles} Secret Roles but ${secret_bindings} RoleBindings"
[[ "${secret_watch_verbs}" -eq "${secret_roles}" ]] ||
  fail "Secret Roles do not grant the ClusterRole verbs (get, list, watch)"

echo "Rendering the chart with rbac.grantServiceAccountAccess=false"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets}' \
  --set rbac.grantServiceAccountAccess=false > "${tmpdir}/no-sa.yaml"

no_sa_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" serviceaccounts)"
no_secret_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" secrets)"

[[ "${no_sa_rules}" -eq 0 ]] || fail "ServiceAccount rules are still granted: ${no_sa_rules}"
[[ "${no_secret_rules}" -eq 0 ]] || fail "Secret rules are still cluster-wide: ${no_secret_rules}"

echo "PASS: ${secret_roles} namespaced Secret Roles/RoleBindings, no cluster-wide Secret access"
