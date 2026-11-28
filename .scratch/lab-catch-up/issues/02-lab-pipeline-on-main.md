# 02: Run the lab pipeline on main

**What to build:** The lab GitLab last ran a pipeline on 2026-11-26 (pipeline 346, PR #2's head). Since then the linter jobs, the pin updater and the GitHub gate merged on GitHub only, so the `shellcheck` and `hadolint` jobs have never run on a GitLab runner (retro-followups ticket 01, `docs/e2e-checklist.md` section 11). Bring the lab project's default branch up to `main` and run its pipeline. Also clear out the lab's throwaway branches (`kind-live`, `kind/review-fixes` and their `-image-updates` branches): ticket 03 makes fresh ones.

**Blocked by:** 01

**Status:** ready-for-agent

**Memory:** WSL is capped at 12 GB on a 32 GB host. The build needs about 8.6 GB beside `gitlab-local` (about 3 GB), so delete the kind cluster first (`tests/kind/up.sh --down`; ticket 03 rebuilds it) and check `docker stats` before starting. Keep `k8sc-registry`.

- [ ] The lab project's default branch is at `main`, and its stale `kind` branches are deleted
- [ ] A pipeline on it passes `build`, `checks`, `shellcheck`, `hadolint` and `selftest`
- [ ] Retro-followups ticket 01's pipeline item and `docs/e2e-checklist.md` section 11 record the run
