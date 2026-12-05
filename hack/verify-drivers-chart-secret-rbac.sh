#!/usr/bin/env bash
#
# Verify the opt-in Secret RBAC scoping of the ceph-csi-drivers chart:
#   1. default: cluster-wide Secret rules, no namespaced Secret Roles
#   2. rbac.secretNamespaces: no cluster-wide Secret rules (ServiceAccount rules
#      are unaffected), one Role and one RoleBinding per plugin and namespace,
#      with the same Secret verbs as that plugin's ClusterRole
#   3. rbac.grantServiceAccountAccess=false: cluster-wide ServiceAccount rules
#      are dropped, also when the value is handed over as the string "false"
#   4. rbac=null: a missing rbac key (what "helm upgrade --reuse-values" reuses
#      from a release installed before this option existed) keeps the rules
#   5. rbac.secretNamespaces given as a comma separated string, empty list and
#      repeated namespaces: same result, no duplicate or empty-namespace Role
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

# Seven plugins grant Secret access (six with get, list and watch plus the NFS
# controller plugin with get only), so two namespaces yield fourteen Roles. The
# NFS node plugin has no Secrets rule in its ClusterRole and gets no Role.
expected_plugins=7
expected_namespaces=2
expected_roles=$((expected_plugins * expected_namespaces))
secret_roles="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" Role)"
secret_bindings="$(count_kind "${tmpdir}/scoped-secret-rbac.yaml" RoleBinding)"

[[ "${secret_roles}" -eq "${expected_roles}" ]] ||
  fail "rendered ${secret_roles} Secret Roles, expected ${expected_roles}"
[[ "${secret_roles}" -eq "${secret_bindings}" ]] ||
  fail "rendered ${secret_roles} Secret Roles but ${secret_bindings} RoleBindings"

# Compare the verbs of every rendered Role with the Secrets rule of the
# ClusterRole it replaces, taken from the default render. A change to one of the
# *plugin-cr-rbac.yaml templates without the matching entry in secret-rbac.yaml,
# or the other way around, fails here.
python3 - "${tmpdir}/default.yaml" "${tmpdir}/scoped-secret-rbac.yaml" \
  "csi-secrets,tenant-a" <<'PY'
import sys

import yaml

default_path, scoped_path, namespaces_arg = sys.argv[1], sys.argv[2], sys.argv[3]
namespaces = namespaces_arg.split(",")


def documents(path):
    with open(path, encoding="utf-8") as handle:
        return [doc for doc in yaml.safe_load_all(handle) if doc]


def secrets_verbs(doc):
    for rule in doc.get("rules") or []:
        if rule.get("resources") == ["secrets"]:
            return rule.get("verbs")
    return None


expected = {}
for doc in documents(default_path):
    if doc["kind"] != "ClusterRole":
        continue
    verbs = secrets_verbs(doc)
    if not verbs:
        continue
    name = doc["metadata"]["name"]
    if not name.endswith("-cr"):
        raise SystemExit(f"unexpected ClusterRole name {name}")
    expected[name[: -len("-cr")] + "-secrets-r"] = verbs

actual = {}
for doc in documents(scoped_path):
    if doc["kind"] != "Role":
        continue
    actual.setdefault(doc["metadata"]["name"], []).append(
        (doc["metadata"].get("namespace"), secrets_verbs(doc))
    )

errors = []
for name, verbs in expected.items():
    if name not in actual:
        errors.append(f"{name}: no Secret Role rendered")
        continue
    rendered_namespaces = [namespace for namespace, _ in actual[name]]
    if sorted(rendered_namespaces) != sorted(namespaces):
        errors.append(f"{name}: namespaces {rendered_namespaces} != {namespaces}")
    for namespace, rendered_verbs in actual[name]:
        if rendered_verbs != verbs:
            errors.append(
                f"{name} in {namespace}: verbs {rendered_verbs} != ClusterRole {verbs}"
            )
for name in actual:
    if name not in expected:
        errors.append(f"{name}: rendered, but no ClusterRole grants a Secrets rule")
if len(expected) != 7:
    errors.append(f"expected a Secrets rule on 7 ClusterRoles, found {len(expected)}")
if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"the verbs of {len(expected)} plugins match their ClusterRoles")
PY

echo "Rendering the chart with rbac.grantServiceAccountAccess=false"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets}' \
  --set rbac.grantServiceAccountAccess=false > "${tmpdir}/no-sa.yaml"

no_sa_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" serviceaccounts)"
no_secret_rules="$(cluster_role_rule_count "${tmpdir}/no-sa.yaml" secrets)"

[[ "${no_sa_rules}" -eq 0 ]] || fail "ServiceAccount rules are still granted: ${no_sa_rules}"
[[ "${no_secret_rules}" -eq 0 ]] || fail "Secret rules are still cluster-wide: ${no_secret_rules}"

echo "Rendering the chart with the string \"false\" for rbac.grantServiceAccountAccess"
"${HELM}" template test "${CHART_DIR}" \
  --set-string rbac.grantServiceAccountAccess=false > "${tmpdir}/string-false.yaml"

string_false_sa_rules="$(cluster_role_rule_count "${tmpdir}/string-false.yaml" serviceaccounts)"
[[ "${string_false_sa_rules}" -eq 0 ]] ||
  fail "the string \"false\" keeps the ServiceAccount rules: ${string_false_sa_rules}"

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

echo "Rendering the chart with rbac.secretNamespaces as a comma separated string"
"${HELM}" template test "${CHART_DIR}" \
  --set rbac.secretNamespaces=csi-secrets \
  --show-only templates/secret-rbac.yaml > "${tmpdir}/string-ns.yaml"

string_ns_roles="$(count_kind "${tmpdir}/string-ns.yaml" Role)"
# One namespace in metadata for each of the Roles and the RoleBindings.
string_ns_scoped="$(grep -c '^  namespace: "csi-secrets"$' "${tmpdir}/string-ns.yaml" || true)"

[[ "${string_ns_roles}" -eq "${expected_plugins}" ]] ||
  fail "a comma separated string renders ${string_ns_roles} Secret Roles, expected ${expected_plugins}"
[[ "${string_ns_scoped}" -eq $((expected_plugins * 2)) ]] ||
  fail "a comma separated string scopes ${string_ns_scoped} objects, expected $((expected_plugins * 2))"

echo "Rendering the chart with an empty list, which keeps the cluster-wide rules"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={}' > "${tmpdir}/empty-list.yaml"

empty_list_secret_rules="$(cluster_role_rule_count "${tmpdir}/empty-list.yaml" secrets)"

[[ "${empty_list_secret_rules}" -eq "${default_secret_rules}" ]] ||
  fail "an empty list drops the cluster-wide Secret rules: ${empty_list_secret_rules} != ${default_secret_rules}"
if grep -q '^  name: .*-secrets-r$' "${tmpdir}/empty-list.yaml"; then
  fail "an empty list renders namespaced Secret Roles"
fi

echo "Rendering the chart with a repeated namespace, which is de-duplicated"
"${HELM}" template test "${CHART_DIR}" \
  --set 'rbac.secretNamespaces={csi-secrets,csi-secrets}' \
  --show-only templates/secret-rbac.yaml > "${tmpdir}/repeated-ns.yaml"

repeated_ns_roles="$(count_kind "${tmpdir}/repeated-ns.yaml" Role)"
[[ "${repeated_ns_roles}" -eq "${expected_plugins}" ]] ||
  fail "a repeated namespace renders ${repeated_ns_roles} Secret Roles, expected ${expected_plugins}"

echo "PASS: ${secret_roles} namespaced Secret Roles/RoleBindings, no cluster-wide Secret access"
