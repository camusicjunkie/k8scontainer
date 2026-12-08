# 04: Read the Istio version from the ResourceSet's inputs

**What to build:** camusicjunkie/Gitops fd0fddc ("discover components from their folders like apps") changed `clusters/management/resourcesets/istio.yaml` to pin Istio as an input, `version: "1.32.1" # {"$imagepolicy": "flux-system:istiod-chart:tag"}`, instead of as `tag: "..."` lines. `tests/kind/up.sh` still reads `tag:`, gets nothing, and stops before creating the cluster with a misleading "pins Istio ; TCPRoute v1 needs 1.31 or later". Read the version from where Gitops `main` keeps it now. The kind harness is local scaffolding, so keep the change to the read and its messages.

**Blocked by:** None (can start immediately). Queued behind the issue coming from the Gitops repository.

**Status:** resolved

**Memory:** the file checks need no containers. A kind rebuild and `tests/cluster-live.sh` need the `workload` kind cluster (about 6 GB) stopped first; ask before stopping it.

- [x] `tests/kind/up.sh` reads the Istio version from `clusters/management/resourcesets/istio.yaml`'s `version:` input and its preflight passes against an export of Gitops `origin/main` (reads 1.32.1)
- [x] An empty or ambiguous read says that the version could not be read from `istio.yaml`, not that Istio is older than 1.31
- [x] `tests/all.sh --files` passes
- [ ] **[unverified]** `tests/kind/up.sh` builds the cluster and `tests/cluster-live.sh` passes against Gitops `main`: not run, the `workload` kind cluster was using the memory (no `docs/e2e-checklist.md` section; kind is local scaffolding)

## Comments

**Found (2026-12-08):** while checking what follows the next Gitops issue. Every other Gitops path `up.sh` reads still exists (`clusters/management/gatewayapi/crds.yaml`), and `clusters/management/resourcesets/devcontainer.yaml` has changed only by the `HARBOR_HOST` rename (Gitops 28abff8), which `tests/kind/up.sh` and `tests/kind/flux.yaml` already follow.

**Built (2026-12-08):**

- `tests/kind/up.sh` reads `version: "..."` from `istio.yaml` instead of `tag: "..."`. The preflight, run on `git archive` exports (the checkout stays on its branch), reads 1.32.1 from Gitops `origin/main` and 1.32.0 from the commit before fd0fddc, whose file also carried a `version:` input.
- With no `version:` line, it now stops with `GITOPS_DIR's istio.yaml has no version: "..." input to read the Istio version from`, seen on a copy of `origin/main` edited back to `tag:`.
- `bash -n` and `tests/all.sh --files` pass.
- Not run: a kind build and `tests/cluster-live.sh`. They need the `workload` kind cluster (about 6 GB) stopped.
