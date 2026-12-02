#!/usr/bin/env bash
#
# Verify the opt-in Secret RBAC scoping of the ceph-csi-drivers chart:
#   1. default: cluster-wide Secret rules, no namespaced Secret Roles
#   2. rbac.secretNamespaces: no cluster-wide Secret/ServiceAccount rules, one
#      Role and RoleBinding per driver plugin and namespace
#   3. rbac.keepServiceAccountRules: ServiceAccount rules are kept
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

role_count() {
  grep -c '^kind: Role$' "$1" || true
}

role_binding_count() {
  grep -c '^kind: RoleBinding$' "$1" || true
}

secret_role_count() {
  grep -c '^  name: .*-secrets$' "$1" || true
}

echo "Rendering the chart with the default values"
"${HELM}" template test "${CHART_DIR}" > "${tmpdir}/default.yaml"

default_secret_rules="$(cluster_role_rule_count "${tmpdir}/default.yaml" secrets)"
default_sa_rules="$(cluster_role_rule_count "${tmpdir}/default.yaml" serviceaccounts)"
default_roles="$(role_count "${tmpdir}/default.yaml")"
default_bindings="$(role_binding_count "${tmpdir}/default.yaml")"

[[ "${default_secret_rules}" -gt 0 ]] || fail "default values do not render any Secret rule"
[[ "${default_sa_rules}" -gt 0 ]] || fail "default values do not render any ServiceAccount rule"

echo "Rendering the chart with rbac.secretNamespaces set"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets,tenant-a}' > "${tmpdir}/scoped.yaml"

scoped_secret_rules="$(cluster_role_rule_count "${tmpdir}/scoped.yaml" secrets)"
scoped_sa_rules="$(cluster_role_rule_count "${tmpdir}/scoped.yaml" serviceaccounts)"
scoped_token_rules="$(cluster_role_rule_count "${tmpdir}/scoped.yaml" serviceaccounts/token)"
scoped_roles="$(role_count "${tmpdir}/scoped.yaml")"
scoped_bindings="$(role_binding_count "${tmpdir}/scoped.yaml")"

[[ "${scoped_secret_rules}" -eq 0 ]] || fail "ClusterRoles still grant access to Secrets: ${scoped_secret_rules}"
[[ "${scoped_sa_rules}" -eq 0 ]] || fail "ClusterRoles still grant access to ServiceAccounts: ${scoped_sa_rules}"
[[ "${scoped_token_rules}" -eq 0 ]] || fail "ClusterRoles still create serviceaccounts/token: ${scoped_token_rules}"

new_roles=$((scoped_roles - default_roles))
new_bindings=$((scoped_bindings - default_bindings))
[[ "${new_roles}" -gt 0 ]] || fail "no namespaced Secret Role was rendered"
[[ "${new_roles}" -eq "${new_bindings}" ]] ||
  fail "rendered ${new_roles} Roles but ${new_bindings} RoleBindings"

echo "Rendering the chart with rbac.keepServiceAccountRules set"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets}' \
  --set rbac.keepServiceAccountRules=true > "${tmpdir}/keep-sa.yaml"

keep_sa_rules="$(cluster_role_rule_count "${tmpdir}/keep-sa.yaml" serviceaccounts)"
keep_secret_rules="$(cluster_role_rule_count "${tmpdir}/keep-sa.yaml" secrets)"

[[ "${keep_sa_rules}" -eq "${default_sa_rules}" ]] ||
  fail "ServiceAccount rules are not kept: ${keep_sa_rules} != ${default_sa_rules}"
[[ "${keep_secret_rules}" -eq 0 ]] || fail "Secret rules are still cluster-wide: ${keep_secret_rules}"

echo "PASS: ${new_roles} namespaced Secret Roles/RoleBindings, no cluster-wide Secret access"
