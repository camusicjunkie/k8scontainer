# 03: Rebuild kind from Gitops main and re-run the live cluster test

**What to build:** The kind cluster was built on 2026-11-20 from the Gitops checkout's `feat/management-devcontainer` branch (camusicjunkie/Gitops#3), ten commits behind Gitops `main`. Gitops #4 and #5 (runtime facts substituted, audit fixes, ResourceSets moved) were never tried on it. Rebuild it from Gitops `main` and run `tests/cluster-live.sh` on fresh throwaway branches. Where `tests/kind/flux.yaml` or `tests/kind/up.sh` mirror `clusters/management/resourcesets/devcontainer.yaml` and `istio.yaml`, bring the mirror in line with `main` first.

**Blocked by:** 01, 02

**Status:** ready-for-agent

**Memory:** needs `gitlab-local` (Flux syncs from it), the kind node and `k8sc-registry`; stop `gitlab-local-runner` unless a pipeline is running. Check `docker stats` before and after `up.sh`.

- [ ] `tests/kind/up.sh` builds the cluster from Gitops `main` (a checkout or `GITOPS_DIR` at `origin/main`), with a fresh pair of throwaway branches on the lab GitLab
- [ ] Every difference between `tests/kind/flux.yaml` and Gitops `main`'s devcontainer ResourceSet is either brought in line or recorded as a decision here
- [ ] `tests/cluster-live.sh` passes
