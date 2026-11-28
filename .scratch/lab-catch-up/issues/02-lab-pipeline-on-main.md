# 02: Run the lab pipeline on main

**What to build:** The lab GitLab last ran a pipeline on 2026-11-26 (pipeline 346, PR #2's head). Since then the linter jobs, the pin updater and the GitHub gate merged on GitHub only, so the `shellcheck` and `hadolint` jobs have never run on a GitLab runner (retro-followups ticket 01, `docs/e2e-checklist.md` section 11). Bring the lab project's default branch up to `main` and run its pipeline. Also clear out the lab's throwaway branches (`kind-live`, `kind/review-fixes` and their `-image-updates` branches): ticket 03 makes fresh ones.

**Blocked by:** 01

**Status:** resolved

**Memory:** WSL is capped at 12 GB on a 32 GB host. The build needs about 8.6 GB beside `gitlab-local` (about 3 GB), so delete the kind cluster first (`tests/kind/up.sh --down`; ticket 03 rebuilds it) and check `docker stats` before starting. Keep `k8sc-registry`.

- [x] The lab project's default branch is at `main`, and its stale `kind` branches are deleted
- [x] A pipeline on it passes `build`, `checks`, `shellcheck`, `hadolint` and `selftest`
- [x] Retro-followups ticket 01's pipeline item and `docs/e2e-checklist.md` section 11 record the run

## Comments

**Done (2026-11-28):**

- Memory: kind cluster deleted first (`kind delete cluster --name devc`, about 2.2 GB). During the build WSL peaked at 11.2 GB of its 12 GB cap and the host kept at least 5.1 GB free; the build container peaked at about 4.4 GB. Nothing was stopped by the cap. `k8sc-registry` kept.
- The lab project got `main` (23c7733, PR #7's merge) and it is the default branch. Deleted `kind-live`, `kind-live-image-updates`, `kind/review-fixes`, `kind/review-fixes-image-updates`. `integration/in-cluster-devcontainer` is left: it holds nothing `main` lacks.
- Pipeline 347 on `main`: `build`, `checks`, `shellcheck`, `hadolint` and `selftest` all passed (build 20 minutes). The build logged in to `dhi.io` with the rotated DHI token, so that token works from CI too.
- Pipeline 348, lab-only scratch branch with one shellcheck and one hadolint finding: both jobs failed on them; its build was canceled to spare memory, and the branch deleted.
- Recorded in retro-followups ticket 01 and `docs/e2e-checklist.md` section 11.
