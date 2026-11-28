# 01: Follow the Gitops repository's ResourceSets to their new paths

**What to build:** camusicjunkie/Gitops#5 (merged 2026-11-27) moved the Management Cluster's ResourceSets from `clusters/management/istio.yaml` and `clusters/management/devcontainer.yaml` to `clusters/management/resourcesets/`. `tests/kind/up.sh` refuses to run against Gitops `main` (it requires the old `istio.yaml`), and the README, the Release Owner guide and `tests/kind/namespace.yaml` cite the old paths. Point them at the new ones, and make a moved path fail the file checks instead of the next kind rebuild.

**Blocked by:** None (can start immediately)

**Status:** resolved

**Memory:** no containers; nothing to stop or start.

- [x] `tests/kind/up.sh` reads the Istio version from `clusters/management/resourcesets/istio.yaml` and passes its checks against Gitops `main`
- [x] No file in this repository cites `clusters/management/istio.yaml` or `clusters/management/devcontainer.yaml`
- [x] `docs/check.sh` checks every `clusters/management/...` path the docs and tests cite against Gitops `main` (the checkout's `origin/main`, so a checkout left on an old branch does not hide a move), and fails on a missing one; seen red on an old path
- [x] `tests/all.sh --files` passes

## Comments

**Built (2026-11-28):**

- `tests/kind/up.sh` reads the Istio version from `clusters/management/resourcesets/istio.yaml`. Its preflight, run against an export of Gitops `origin/main` (`git archive`, so the checkout stays on its branch), passes and reads Istio 1.32.0; the Gateway API CRDs did not move.
- The old paths were cited in `README.md` (twice), `docs/e2e-checklist.md`, `docs/release-owner-guide.md`, `tests/kind/namespace.yaml` and `tests/kind/up.sh`'s comments; all now name `clusters/management/resourcesets/`.
- `docs/check.sh` checks every `clusters/management/...` path cited in `README.md`, `docs/` and `tests/` against the Gitops checkout's `origin/main` (its working tree when it has no such ref; SKIP when there is no checkout, as in CI). Seen red first: seven citations of the two old paths failed before the rename.
- `tests/all.sh --files` passes.
- Found, not changed: the Gitops checkout at `D:\Docker\Gitops` is still on `feat/management-devcontainer` (merged as Gitops #3), ten commits behind its `main`. Ticket 03 needs the cluster built from `main`.
