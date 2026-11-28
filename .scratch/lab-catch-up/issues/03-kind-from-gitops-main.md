# 03: Rebuild kind from Gitops main and re-run the live cluster test

**What to build:** The kind cluster was built on 2026-11-20 from the Gitops checkout's `feat/management-devcontainer` branch (camusicjunkie/Gitops#3), ten commits behind Gitops `main`. Gitops #4 and #5 (runtime facts substituted, audit fixes, ResourceSets moved) were never tried on it. Rebuild it from Gitops `main` and run `tests/cluster-live.sh` on fresh throwaway branches. Where `tests/kind/flux.yaml` or `tests/kind/up.sh` mirror `clusters/management/resourcesets/devcontainer.yaml` and `istio.yaml`, bring the mirror in line with `main` first.

**Blocked by:** 01, 02

**Status:** ready-for-agent

**Memory:** needs `gitlab-local` (Flux syncs from it), the kind node and `k8sc-registry`; stop `gitlab-local-runner` unless a pipeline is running. Check `docker stats` before and after `up.sh`.

- [ ] `tests/kind/up.sh` builds the cluster from Gitops `main` (a checkout or `GITOPS_DIR` at `origin/main`), with a fresh pair of throwaway branches on the lab GitLab
- [ ] Every difference between `tests/kind/flux.yaml` and Gitops `main`'s devcontainer ResourceSet is either brought in line or recorded as a decision here
- [ ] `tests/cluster-live.sh` passes

## Comments

**Found (2026-11-28), `tests/kind/flux.yaml` and `up.sh` against Gitops `main`'s `resourcesets/devcontainer.yaml` and `flux-system/instance.yaml`:**

- **Push source's namespace.** Gitops puts the push GitRepository (`devcontainer-push`) in `flux-system`, and the ImageUpdateAutomation in `devcontainer` reaches it across namespaces (`multitenant: false` allows it). The kind mirror keeps its push source beside the automation, so the cross-namespace reference is never tested.
- **Strict substitution.** Gitops runs kustomize-controller with `StrictPostBuildSubstitutions=true` (and `CancelHealthCheckOnNewRevision=true`), so a missing runtime fact fails the sync. The kind FluxInstance sets no feature gates, so a fact missing from the substitutions would pass on kind.
- **Runtime facts' source.** Gitops substitutes from the `flux-runtime-info` ConfigMap (`substituteFrom`); kind lists them inline (`substitute`).
- **`wait`.** Gitops's Kustomization has no `wait: true` (on purpose, per its comment); kind's has it. Check what `tests/cluster-live.sh` relies on before changing it.
- **Names and message.** Gitops: GitRepositories `devcontainer`/`devcontainer-push`, commit message `chore(images): update the Standard Image tag [skip ci]`. Kind: `k8scontainer`/`k8scontainer-push`, `chore(images): update automated image tags [skip ci]`. `tests/cluster-live.sh` names `gitrepository/k8scontainer-push`.
- **Not mirrored, expected:** `harbor-ca` (the kind registry is plain HTTP), the `istiod` HelmRelease dependency (up.sh installs Istio from rendered charts), branches `main`/`image-updates` (kind uses throwaway branches).
