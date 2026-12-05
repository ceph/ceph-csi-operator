#!/usr/bin/env bash
#
# Verify the opt-in Secret RBAC scoping of the ceph-csi-drivers chart:
#   1. default: cluster-wide Secret rules, no namespaced Secret Roles
#   2. rbac.secretNamespaces: no cluster-wide Secret rules (ServiceAccount rules
#      are unaffected), one Role and one RoleBinding per plugin and namespace,
#      with the same Secret verbs as that plugin's ClusterRole
#   3. rbac.grantServiceAccountAccess=false: cluster-wide ServiceAccount rules
#      are dropped
#   4. rbac=null: a missing rbac key (what "helm upgrade --reuse-values" reuses
#      from a release installed before this option existed) keeps the rules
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

# Print the verbs of a Role document, space separated.
role_verbs() {
  python3 - "$1" "$2" <<'PY'
import sys

path, name = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as handle:
    docs = handle.read().split("\n---\n")

for doc in docs:
    lines = doc.splitlines()
    if not any(line == "kind: Role" for line in lines):
        continue
    if f"  name: {name}" not in lines:
        continue
    verbs = []
    in_verbs = False
    for line in lines:
        if line == "  verbs:":
            in_verbs = True
            continue
        if in_verbs and line.startswith("  - "):
            verbs.append(line[len("  - "):])
            continue
        if in_verbs:
            break
    print(" ".join(verbs))
    sys.exit(0)

print("")
PY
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

# Seven plugins grant Secret access (six with get, list and watch plus the NFS
# controller plugin with get only), so two namespaces yield fourteen Roles. The
# NFS node plugin has no Secrets rule in its ClusterRole and gets no Role.
expected_roles=14
secret_roles="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" Role)"
secret_bindings="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" RoleBinding)"
secret_get_verbs="$(grep -c '^  - get$' "${tmpdir}/scoped-secret-rbac.yaml" || true)"
secret_watch_verbs="$(grep -c '^  - watch$' "${tmpdir}/scoped-secret-rbac.yaml" || true)"

[[ "${secret_roles}" -eq "${expected_roles}" ]] ||
  fail "rendered ${secret_roles} Secret Roles, expected ${expected_roles}"
[[ "${secret_roles}" -eq "${secret_bindings}" ]] ||
  fail "rendered ${secret_roles} Secret Roles but ${secret_bindings} RoleBindings"
[[ "${secret_get_verbs}" -eq "${secret_roles}" ]] ||
  fail "not every Secret Role grants get: ${secret_get_verbs} != ${secret_roles}"
[[ "${secret_watch_verbs}" -eq $((secret_roles - 2)) ]] ||
  fail "only the NFS controller Roles should lack watch: ${secret_watch_verbs} != $((secret_roles - 2))"

if grep -q '^  name: nfs-.*-nodeplugin-secrets-r$' "${tmpdir}/scoped-secret-rbac.yaml"; then
  fail "a Secret Role is rendered for the NFS node plugin, which has no Secrets rule"
fi

nfs_ctrl_verbs="$(role_verbs "${tmpdir}/scoped-secret-rbac.yaml" nfs-csi-ceph-com-ctrlplugin-secrets-r)"
[[ "${nfs_ctrl_verbs}" == "get" ]] ||
  fail "the NFS controller Secret Role grants '${nfs_ctrl_verbs}', expected 'get'"

rbd_ctrl_verbs="$(role_verbs "${tmpdir}/scoped-secret-rbac.yaml" rbd-csi-ceph-com-ctrlplugin-secrets-r)"
[[ "${rbd_ctrl_verbs}" == "get list watch" ]] ||
  fail "the RBD controller Secret Role grants '${rbd_ctrl_verbs}', expected 'get list watch'"

echo "Rendering the chart with rbac.grantServiceAccountAccess=false"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets}' \
  --set rbac.grantServiceAccountAccess=false > "${tmpdir}/no-sa.yaml"

no_sa_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" serviceaccounts)"
no_secret_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" secrets)"

[[ "${no_sa_rules}" -eq 0 ]] || fail "ServiceAccount rules are still granted: ${no_sa_rules}"
[[ "${no_secret_rules}" -eq 0 ]] || fail "Secret rules are still cluster-wide: ${no_secret_rules}"

echo "Rendering the chart with rbac=null, as an upgrade --reuse-values does"
"${HELM}" template test "${CHART_DIR}" --set rbac=null > "${tmpdir}/nil-rbac.yaml"

nil_sa_rules="$(cluster_role_rule_count "${tmpdir}/nil-rbac.yaml" serviceaccounts)"
nil_secret_rules="$(cluster_role_rule_count "${tmpdir}/nil-rbac.yaml" secrets)"

[[ "${nil_sa_rules}" -eq "${default_sa_rules}" ]] ||
  fail "a missing rbac key drops the ServiceAccount rules: ${nil_sa_rules} != ${default_sa_rules}"
[[ "${nil_secret_rules}" -eq "${default_secret_rules}" ]] ||
  fail "a missing rbac key drops the cluster-wide Secret rules: ${nil_secret_rules} != ${default_secret_rules}"
if grep -q '^  name: .*-secrets-r$' "${tmpdir}/nil-rbac.yaml"; then
  fail "a missing rbac key renders namespaced Secret Roles"
fi

echo "PASS: ${secret_roles} namespaced Secret Roles/RoleBindings, no cluster-wide Secret access"
