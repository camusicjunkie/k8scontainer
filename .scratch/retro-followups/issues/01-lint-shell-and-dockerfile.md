# 01: Lint the shell scripts and the Dockerfile in the checks

**What to build:** shellcheck and hadolint run as checks, locally through `tests/all.sh` and in the pipeline, so a lint finding fails a change instead of waiting for someone to run them by hand. Today nothing runs either: the PR #2 review ran shellcheck by hand, and the Dockerfile's `# hadolint ignore=` comments are read by no check.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] shellcheck runs at warning severity on every shell script in the repository, including the extensionless scripts in the image's root filesystem (found by their shebang, not their name)
- [x] hadolint runs on the Standard Image's Dockerfile, at the same version the Dockerfile's `HADOLINT_IMAGE` pins (older versions reject `ADD --checksum`); the version is read from that pin, not typed again
- [x] In `tests/all.sh`, each linter is a seam that runs when its tool is present and reports SKIP otherwise, as the other seams do
- [x] The pipeline runs both linters in its `checks` stage from pinned images, so CI never skips them
- [x] Every current finding is fixed, or ignored inline with its reason. On 2026-11-26 shellcheck 0.10.0 reported 15 warnings (SC2034, SC2120, SC2154, SC2155, SC2206) and hadolint 2.15.1 reported DL3066
- [x] `tests/all.sh --files` passes

## Comments

**Sizing (2026-11-26):** shellcheck at its default severity also reported about 70 notes, most of them SC2317 "unreachable command" for functions that are called indirectly. That is why the gate is at warning severity.

**Built (2026-11-26):**

- `tests/lint.sh shellcheck|hadolint` is the seam. It is POSIX sh so the pipeline runs it straight from the linters' own images (alpine and debian, no bash). A shell script is a `*.sh` file or a file whose first line is an `sh`/`bash` shebang: 38 scripts today, including the ten in `image/rootfs/usr/local/bin`.
- shellcheck runs with `--external-sources --source-path=SCRIPTDIR`, so the scripts' existing `# shellcheck source=` directives resolve. That alone cleared the three SC2154 (`failed` is assigned in the sourced `tests/lib.sh`).
- hadolint: `tests/lint.sh` reads the release from `HADOLINT_IMAGE`'s tag and fails if the installed hadolint is another release. The pipeline's `hadolint` job uses the same image reference; GitLab cannot read a Dockerfile ARG, so `tests/ci.py` checks the job's image equals the `HADOLINT_IMAGE` pin instead of a second hand-typed copy going unchecked.
- `tests/all.sh` runs both linters (outside `--files`) when installed, SKIP otherwise. The pipeline has `shellcheck` and `hadolint` jobs in the `test` stage beside `checks` (`needs: []`), and `publish` now needs both. `tests/ci.py` checks the jobs exist on every ref, run `tests/lint.sh`, share the checks' stage, gate `publish`, and that the shellcheck image is pinned by digest.
- **Decision (Dockerfile):** DL3066 is fixed, not ignored: the final stage is `USER 1000:1000` instead of `USER dev`, so a kubelet can verify `runAsNonRoot` from the image alone. Same user (dev is 1000:1000), and the ResourceSet already sets `runAsUser: 1000`.
- Fixes: unused loop counters renamed `_` (SC2034); `pod_ready` lost the timeout parameter no caller passed (SC2120); `local`/`export` with a command substitution split into declare then assign (SC2155); the volume names in `tests/secrets-klogin.sh` quoted (SC2206).
- Run here: shellcheck 0.10.0 (`koalaman/shellcheck-alpine:v0.10.0`, the release the image's apt ships) and hadolint 2.15.1 (the `HADOLINT_IMAGE` digest) both clean, run in Docker with the tree piped in by tar. `tests/all.sh --files` passes. The image rebuilt with `USER 1000:1000` passes `tests/image.sh` (16 cases, user reported as `1000:1000`). The new jobs have not run on a GitLab runner.

**Review (2026-11-27):**

- The pipeline item is open again and marked **[unverified]**: the jobs never ran on a GitLab runner. `docs/e2e-checklist.md` section 11 says how to verify them there.
- `tests/lint.sh` lists candidates with `git ls-files`, not `find`, so untracked trees such as `.claude/worktrees/` are no longer linted. The shebang match also takes `env -S bash`, `dash` and CRLF endings (shellcheck then reports the endings). `tests/lint-scripts.sh` checks the list against a scratch git repository with known files; red first against the old `tests/lint.sh`. `tests/all.sh --files` runs it where git is installed. The checks job's image has no git, so the `shellcheck` job installs git (`apk add`) and runs it before the lint, which `tests/ci.py` checks.
- `tests/lint.sh linters` is the one list of linters: `tests/all.sh` loops over it and `tests/ci.py` reads its `LINTERS` line.
- `tests/repo.py` checks the final stage's `USER 1000:1000` against the ResourceSet's `runAsUser` and `runAsGroup` (seen red with `runAsGroup: 1001`).

**After merging the pin updater (2026-11-27):** `release/update-pins.py` (PR #3) moved `HADOLINT_IMAGE` but not the `hadolint` job's image, so a bump would have failed `tests/ci.py` until the job was edited by hand. The script now rewrites `.gitlab-ci.yml` as well: the `hadolint` group moves the job's image with `HADOLINT_IMAGE`, and a new `shellcheck` group moves the `shellcheck` job's image to `koalaman/shellcheck`'s newest release. `tests/update-pins.py` covers both, with real recordings of the shellcheck release list and the `v0.11.0` digest. A live run on a copy of the tree found hadolint current and would move shellcheck from 0.10.0 to 0.11.0. The pin itself is left at 0.10.0 for the Release to move.

**On a GitLab runner (2026-11-28, lab-catch-up ticket 02):** the lab GitLab's pipeline 347 on `main` (23c7733) ran `shellcheck` and `hadolint` in stage `test`, both green: git installed by `apk add`, the `tests/lint-scripts.sh` `ok` line, `shellcheck 0.10.0 on 39 scripts` (39 = `sh tests/lint.sh scripts | wc -l`), `hadolint 2.15.1 on image/Dockerfile`. Pipeline 348, on a lab-only scratch branch with `local x=$(false)` in `tests/all.sh` and `RUN cd /tmp` in `image/Dockerfile`, failed both: SC2155 and DL3003. The branch is deleted. `docs/e2e-checklist.md` section 11 stays to run on the Connected Side's GitLab.
