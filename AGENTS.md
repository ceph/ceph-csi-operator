# AGENTS.md

Instructions for AI coding agents working in this repository.

## Project Overview

The ceph-csi-operator is a Kubernetes operator that manages [ceph-csi](https://github.com/ceph/ceph-csi) CSI driver deployments. Instead of manually deploying CSI driver DaemonSets, Deployments, and RBAC, users create declarative Custom Resources (CRs) and the operator reconciles the desired state. It supports four storage drivers: RBD, CephFS, NFS, and NVMe-oF.

## Build and Development Commands

```bash
make build                    # Build operator binary (runs manifests, generate, fmt, vet)
make test                     # Run unit tests with envtest
make docker-build             # Build container image
make lint                     # Run golangci-lint + markdownlint
make manifests                # Generate CRDs, RBAC, webhook manifests via controller-gen
make generate                 # Generate DeepCopy methods
make fmt                      # go fmt
make vet                      # go vet
```

### Helm Charts

```bash
make generate-helm-docs       # Regenerate docs/helm-charts/*.md from values.yaml comments
make build-helm-installer     # Generate operator Helm chart via helmify (preserves maintained values.yaml)
make verify-helm-values       # Verify generated values.yaml is subset of maintained values.yaml
helm lint deploy/charts/ceph-csi-operator
helm lint deploy/charts/ceph-csi-drivers
helm template test deploy/charts/ceph-csi-drivers   # Render templates without installing
```

### Installer Generation

```bash
make build-installer          # Generate deploy/all-in-one/install.yaml (CRDs + operator + RBAC)
make build-openshift-installer # Same with OpenShift SCC support
```

### Running a Single Test

```bash
go test ./internal/controller/ -run TestDriverReconciler -v
go test ./internal/utils/ -run TestCoreFunctions -v
```

## Architecture

### Custom Resource Types (api/v1/)

- **Driver** — Main CR. Defines a CSI driver deployment (rbd/cephfs/nfs/nvmeof). The operator creates the CSIDriver object, controller Deployment, node DaemonSet, and supporting ConfigMaps.
- **CephConnection** — Ceph cluster connection details (monitor addresses, read affinity, RBD mirror daemon count).
- **ClientProfile** — Per-driver-type configuration (RADOS namespace, CephFS mount options, secret references). References a CephConnection. The controller generates a `csi-config` ConfigMap consumed by the CSI drivers.
- **ClientProfileMapping** / **ClientProfileReplication** — Maps local/remote client profiles for RBD mirroring disaster recovery.
- **OperatorConfig** — Cluster-wide defaults for driver specs. Only one per namespace. The Driver controller merges these defaults with per-driver overrides.

### Controller Flow

The operator runs four controllers in `internal/controller/`:

1. **DriverReconciler** (`driver_controller.go`) — The largest controller. On a Driver CR change:
   - Reads OperatorConfig defaults and merges with the Driver spec
   - Creates/updates: CSIDriver, controller Deployment, node DaemonSet, NetworkPolicy, ConfigMaps for csi-config/encryption, and leader-election resources
   - The driver name determines the driver type (rbd/cephfs/nfs/nvmeof) via regex matching on `[prefix.]<type>.csi.ceph.com`
   - Container specs for all sidecars (provisioner, attacher, resizer, snapshotter, registrar, liveness, addons, log-rotator, omap-generator) are built from `defaults.go`

2. **ClientProfileReconciler** (`clientprofile_controller.go`) — Watches ClientProfile + CephConnection CRs. Generates/updates the `csi-config` ConfigMap that all CSI driver pods mount. Uses a mutex to serialize ConfigMap updates across concurrent reconciles.

3. **ClientProfileMappingReconciler** / **ClientProfileReplicationReconciler** — Handle DR pool mapping for RBD mirroring.

### Two Helm Charts (deploy/charts/)

- **ceph-csi-operator** — Deploys the operator itself (generated via `helmify` from kustomize, then patched by `hack/patch-csi-operator-helm-chart.sh`). The `values.yaml` is manually maintained with helm-docs comments; `make verify-helm-values` ensures it stays in sync with the generated output.

- **ceph-csi-drivers** — Deploys driver-level resources: Driver CRs, CephConnection, ClientProfile, RBAC, ServiceAccounts, StorageClass, VolumeSnapshotClass, VolumeGroupSnapshotClass, VolumeAttributesClass, and Secrets. This chart is fully hand-maintained (not generated).

### Key Design Decisions

- **Opaque parameters** — StorageClass/SnapshotClass templates use an opaque `parameters` map rendered with `range $key, $value`. No driver-type-specific logic in templates.
- **Secret auto-injection** — `provisionerSecretName`/`nodeSecretName` on StorageClass entries auto-inject all `csi.storage.k8s.io/*` secret keys. `snapshotterSecretName`/`groupSnapshotterSecretName` do the same for snapshot classes. Users can override individual keys via `parameters`.
- **CRD capability guards** — VolumeSnapshotClass, VolumeGroupSnapshotClass, and VolumeAttributesClass templates check `.Capabilities.APIVersions.Has` before rendering.
- **Driver name convention** — Must match `[<prefix>.](rbd|cephfs|nfs|nvmeof).csi.ceph.com`. The type is extracted to determine which sidecars to deploy.

## Coding Conventions

Follow these (see `docs/coding.md`):

- Recommended reading: [Go proverbs](https://go-proverbs.github.io/), [CodeReviewComments](https://github.com/golang/go/wiki/CodeReviewComments), [Effective Go](https://golang.org/doc/effective_go.html), [How to Write a Git Commit Message](https://chris.beams.io/posts/git-commit/).
- Keep variable names short for function-local variables.
- Do not export a function or variable until there is an external consumer for it.

### Imports

Group imports in three blocks, separated by blank lines:

```text
<standard library packages>

<ceph-csi-operator packages>

<third-party packages>
```

### Error Handling

- Use variable name `err` for error variables; localize error vars to the deepest scope possible (no `errWrite`/`errRead`).
- Do not `panic()` for errors that can be bubbled up; panic only for fatal errors which shouldn't occur.
- Do not ignore errors with `_` unless you know what you're doing.
- Error strings must not start with a capital letter.
- If an error requires extra information, define a new type; error types end with `Error`; reuse existing error types where possible.

### Logging

- Utility functions never log; logging is done by the caller on receiving an `error`.
- `DEBUG` — diagnostic information for developers/sysadmins.
- `INFO` — information for users/sysadmins; what you'd want logged out-of-the-box in the happy scenario.
- `WARN` — something failed but there is a workaround/fallback/retry, or it is fully recoverable.
- `ERROR` — something fatal to the operation, but not to the service.

### Line Length

- Maximum 120 characters per line (the `lll` linter limit enforced in CI).

### Markdown Rules

- MD014 — no dollar signs before commands without showing output. Use plain commands; prefix with `$` (dollar+space) only to differentiate a command from the output that follows it.

## Development Guide

See `docs/development-guide.md` for the full guide.

### Workflow

- Go project; install Go, fork the repo, add your fork as a remote (`git remote add fork https://github.com/<you>/ceph-csi-operator`), branch from an up-to-date `main`.
- Build locally with `make`; binary lands in `bin/`. Build in a container with `make docker-build`.
- Run `make test` before pushing — it runs unit tests, YAML/Markdown/shell checks, linting and static analysis. PRs trigger CI on creation.

### Commit Messages and Sign-off

- Follow the Developer Certificate of Origin (DCO). Every commit needs a `Signed-off-by:` line (`git commit -s`); the DCO bot enforces this. Use `git commit --amend -s` to fix a missing sign-off.
- Format: `<subject>` (≤70 chars), blank line, wrapped body (80 cols) explaining the *why*, blank line, sign-off.

```text
fix bug in configmap

fix clusterID bug in the configmap where the clusterID is
not set to the expected value.

Signed-off-by: Random J Developer <random@developer.example.org>
```

### Pull Requests

- Fork & pull workflow on GitHub. CI runs on every PR; a maintainer merges once criteria are met.
- For large or architectural changes, build consensus in an issue or an initial design-doc PR before implementing.
- Labels: `ready-to-merge` (no second review needed), `do-not-merge` (Mergify will not merge), `ok-to-test` (ready for e2e testing).
- Backports: open the PR to `main` first, add a `backport-to-release-vX.Y.Z` label, and the mergify bot opens the backport PR after merge (resolve conflicts manually if any; bot auto-merges once CI is green).

## Design and Feature Docs

- `docs/design/` — design docs (operator architecture, host network, logrotate, network policy, replication).
- `docs/features/` — feature docs (podmonitor, rbd-snapshot-metadata, selinux-host-mount).
- `docs/helm-charts/` — chart documentation (auto-generated; see Conventions).
- `PendingReleaseNotes.md` — release notes for unreleased changes; update it when changing user-facing behavior.

## CI Workflows

- **test-charts.yaml** — Helm-based e2e tests. Uses `deploy-charts` composite action + `run-e2e-tests` composite action. Tests per driver (cephfs, rbd, nfs matrix).
- **test-operator.yaml** — YAML-based e2e tests. Installs operator via `install.yaml`, deploys drivers via `helm template | kubectl apply`, applies storage resources from `test/scripts/k8s-storage/kubectl/`.
- **upgrade-test-helm.yaml** / **upgrade-test-yaml.yaml** — Upgrade tests for both deployment methods. Installs release version, upgrades to PR version, runs e2e.
- **build.yaml** — Runs `make build-helm-installer`, `make verify-helm-values`, `make generate-helm-docs`.
- **lint.yaml** — Runs golangci-lint and markdownlint.

### Composite Actions (.github/actions/)

- **deploy-charts** — Sets up minikube, deploys Rook Ceph, installs operator + driver Helm charts. Accepts optional `valuesFile` for StorageClass/VolumeSnapshotClass resources.
- **deploy-kubectl-driver** — Installs operator via `install.yaml`, renders driver resources via `helm template | kubectl apply`, applies storage resources from `kubectl/` directory.
- **run-e2e-tests** — Downloads Kubernetes e2e binary, runs ginkgo external storage tests, collects/uploads logs on failure.

### Test Resources (test/scripts/k8s-storage/)

- `driver-*.yaml` — Kubernetes e2e test framework configs (not K8s resources). Shared by both helm and kubectl test paths.
- `helm/values-*.yaml` — Helm values files for StorageClass/VolumeSnapshotClass resources per driver.
- `kubectl/*.yaml` — Raw YAML for CephConnection, ClientProfile, StorageClass, VolumeSnapshotClass for non-helm testing.

## Conventions

- Go code follows standard `controller-runtime` patterns with kubebuilder markers for RBAC generation.
- Helm chart docs are auto-generated from `values.yaml` `# --` comments via `helm-docs`. Edit `*.gotmpl.md` templates, not `*.md` directly (the generated file has a "DO NOT EDIT" header).
- Markdown must pass `markdownlint-cli2` with the `.markdownlint.yaml` config (many rules disabled — notably MD034/no-bare-urls is enforced, so wrap URLs in angle brackets in `values.yaml` comments).
- After modifying `values.yaml`, always run `make generate-helm-docs` and include the regenerated `drivers-chart.md` in the commit.
- After modifying API types in `api/v1/`, run `make manifests generate` to regenerate CRDs and DeepCopy methods.
- The operator chart's `values.yaml` is manually maintained but must remain a superset of the helmify-generated output. Run `make verify-helm-values` to check.

## Agent Guidelines

- Keep changes minimal and scoped; do not refactor unrelated code.
- After changing API types in `api/v1/`, always run `make manifests generate` and commit the regenerated CRDs and DeepCopy methods.
- After changing `values.yaml` in either chart, run `make generate-helm-docs` (and `make verify-helm-values` for the operator chart) before committing.
- Generated files (`zz_generated.deepcopy.go`, `deploy/crds/`, helm-docs output, `deploy/all-in-one/install.yaml`) are regenerated, not hand-edited.
- Run `make lint` and the relevant unit tests before considering work complete.
- Do not commit secrets, credentials, or cluster-specific kubeconfigs.
