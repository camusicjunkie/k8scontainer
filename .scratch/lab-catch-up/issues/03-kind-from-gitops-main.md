# 03: Rebuild kind from Gitops main and re-run the live cluster test

**What to build:** The kind cluster was built on 2026-11-20 from the Gitops checkout's `feat/management-devcontainer` branch (camusicjunkie/Gitops#3), ten commits behind Gitops `main`. Gitops #4 and #5 (runtime facts substituted, audit fixes, ResourceSets moved) were never tried on it. Rebuild it from Gitops `main` and run `tests/cluster-live.sh` on fresh throwaway branches. Where `tests/kind/flux.yaml` or `tests/kind/up.sh` mirror `clusters/management/resourcesets/devcontainer.yaml` and `istio.yaml`, bring the mirror in line with `main` first.

**Blocked by:** 01, 02

**Status:** resolved

**Memory:** needs `gitlab-local` (Flux syncs from it), the kind node and `k8sc-registry`; stop `gitlab-local-runner` unless a pipeline is running. Check `docker stats` before and after `up.sh`.

- [x] `tests/kind/up.sh` builds the cluster from Gitops `main` (a checkout or `GITOPS_DIR` at `origin/main`), with a fresh pair of throwaway branches on the lab GitLab
- [x] Every difference between `tests/kind/flux.yaml` and Gitops `main`'s devcontainer ResourceSet is either brought in line or recorded as a decision here
- [x] `tests/cluster-live.sh` passes

## Comments

**Found (2026-11-28), `tests/kind/flux.yaml` and `up.sh` against Gitops `main`'s `resourcesets/devcontainer.yaml` and `flux-system/instance.yaml`:**

- **Push source's namespace.** Gitops puts the push GitRepository (`devcontainer-push`) in `flux-system`, and the ImageUpdateAutomation in `devcontainer` reaches it across namespaces (`multitenant: false` allows it). The kind mirror keeps its push source beside the automation, so the cross-namespace reference is never tested.
- **Strict substitution.** Gitops runs kustomize-controller with `StrictPostBuildSubstitutions=true` (and `CancelHealthCheckOnNewRevision=true`), so a missing runtime fact fails the sync. The kind FluxInstance sets no feature gates, so a fact missing from the substitutions would pass on kind.
- **Runtime facts' source.** Gitops substitutes from the `flux-runtime-info` ConfigMap (`substituteFrom`); kind lists them inline (`substitute`).
- **`wait`.** Gitops's Kustomization has no `wait: true` (on purpose, per its comment); kind's has it. Check what `tests/cluster-live.sh` relies on before changing it.
- **Names and message.** Gitops: GitRepositories `devcontainer`/`devcontainer-push`, commit message `chore(images): update the Standard Image tag [skip ci]`. Kind: `k8scontainer`/`k8scontainer-push`, `chore(images): update automated image tags [skip ci]`. `tests/cluster-live.sh` names `gitrepository/k8scontainer-push`.
- **Not mirrored, expected:** `harbor-ca` (the kind registry is plain HTTP), the `istiod` HelmRelease dependency (up.sh installs Istio from rendered charts), branches `main`/`image-updates` (kind uses throwaway branches).

**Built (2026-11-28):**

- `tests/kind/flux.yaml` now carries the ResourceSet's Flux objects by its names and namespaces: GitRepositories `devcontainer` and `devcontainer-push` in `flux-system` (secrets `devcontainer-git`, `devcontainer-git-push`), the ImageUpdateAutomation in `devcontainer` reaching its source in `flux-system`, the Kustomization substituting from `flux-runtime-info` without `wait`, and the Gitops commit message. `tests/cluster-live.sh` follows the names.
- `tests/kind/up.sh`: kustomize-controller runs with `CancelHealthCheckOnNewRevision` and `StrictPostBuildSubstitutions`, as the Management Cluster's FluxInstance sets them, and `networkPolicy: true`; `flux-runtime-info` is written from every fact in `tests/site/facts.env` with kind's values (an unset one empty, as bootstrap writes it); objects under the old names are deleted when it repairs an older cluster.
- **Decisions (test-only departures, listed at the top of `tests/kind/flux.yaml`):** throwaway branches for `main` and `image-updates`; 1m intervals for 5m and 10m; the patches for the plain-HTTP registry and the test's key. The kind FluxInstance stays `size: small` and leaves out helm-controller and notification-controller, which nothing on kind uses, to spare memory. `harbor-ca` and the `istiod` HelmRelease dependency stay unmirrored (see Found).
- Two bugs the rebuild found in `up.sh`: on a new cluster, reading the Gateway CRD's channel failed under `set -e` and stopped the script silently (repairs of an existing cluster never hit it); and the first `flux-runtime-info` draft matched keys with `[A-Z_]+`, dropping the two `*_B64` facts. Strict substitution caught the second on the first sync (`variable not set (strict mode): "DEVCONTAINER_SITE_CA_B64"`), where the old inline substitution would have let it through.
- **Run (2026-11-28):** kind deleted in ticket 02, rebuilt by `up.sh` against an export of Gitops `origin/main` (21bcaea), syncing the lab branch `kind/gitops-main` (18ddd34, pushed with `ci.skip`). The image is pipeline 347's candidate from `main` (23c7733), published in the kind registry as `0.1.0`. `tests/cluster-live.sh`: all 22 checks pass, including the automation's commit through the cross-namespace source and its merge.
- Memory: `gitlab-local-runner` stopped for the run and started again after. Peak: kind node 2.4 GB, `gitlab-local` 2.8 GB, registry 0.4 GB; WSL had 6.6 GB available mid-run. The kind cluster is left running.
- `README.md`'s kind paragraph says `flux.yaml` mirrors the ResourceSet with `flux-runtime-info` and strict substitution.
