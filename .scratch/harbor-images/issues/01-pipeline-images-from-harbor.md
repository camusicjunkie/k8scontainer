# 01: Every image the pipeline runs comes from Harbor

**What to build:** the GitLab pipeline pulls no image from the Internet. Today every job's `image:` names a public registry: `quay.io/buildah/stable`, `docker.io/koalaman/shellcheck-alpine`, `docker.io/hadolint/hadolint`, `python:…-slim-bookworm`, `quay.io/skopeo/stable`, and the render job's `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` (ci-render-checks 01). Buildah also pulls the Dockerfiles' bases from upstream: `DHI_BASE` from dhi.io, `BREW_IMAGE` from ghcr.io, and `HADOLINT_IMAGE` from docker.io. Afterwards each of them comes from Harbor, the way the Gitops repository runs its images.

**Blocked by:** None

**Status:** needs-triage

## Decisions so far

1. **Follow the Gitops repository's conventions.** This project is going to live in the Gitops project. Images are written as `$HARBOR_HOST/$HARBOR_PROJECT/<destination>:<tag>@<digest>`, as Gitops writes `${HARBOR_REGISTRY}/${HARBOR_PROJECT}/…`, with the GitLab Harbor integration's variable names. (User, 2026-12-11/12.)
2. **Base images come from Harbor too,** not only job images. (User, 2026-12-11.)
3. **The mirror inventory lives in the Gitops repository, not here.** Gitops lists every image it mirrors into Harbor in `bootstrap/mirror/*.yaml` (`flux mirror` Configs: an upstream `source` and a Harbor `destination`, grouped by user, such as `gitlab/gitlab-opentofu`), and `bootstrap/mirror/mirror.sh` syncs them. This repo's pipeline images get entries there, in a Gitops PR of their own. This repo only switches its references to those destinations. The user doesn't want the inventory in the repo that moves into Gitops. (User, 2026-12-12.)
4. **The work runner is a Kubernetes executor with no Internet access.** Each job runs in the image it names. A tool that no dhi.io image provides is baked into the runner's image instead of pulled from a public registry. (User, 2026-12-12.)

## Tools the jobs need

Every tool the pipeline runs, by job. Each one comes from a dhi.io image or is baked into the runner's image (decision 4). Which dhi.io images exist hasn't been checked against the DHI catalog yet. The basic shell tools (`bash`, `sed`, `grep`, `awk`, coreutils) and Python almost certainly do. The rest need checking.

| Job | Tools (pinned version) | Used for |
|---|---|---|
| `checks` | `bash`, `python3` 3.12, PyYAML 6.0.2, `sed`, `grep`, `awk`, `sort`, `mktemp` | `tests/all.sh --files`: `tests/ci.py`, `tests/repo.py`, `tests/update-pins.py`, `docs/check.sh` |
| `shellcheck` | `shellcheck` 0.10.0, `git`, `sh`, `head`, `tr`, `grep`, `xargs`, `sort`, `wc`, `cp`, `mktemp` | `tests/lint-scripts.sh`, `tests/lint.sh shellcheck` |
| `hadolint` | `hadolint` 2.15.1 (must match the Dockerfile's `HADOLINT_IMAGE`), `sh`, `sed`, `grep` | `tests/lint.sh hadolint` |
| `render` | `kubectl` (only `kubectl kustomize`), `flux` 2.10.2 (only `flux envsubst`), `flux-operator` 0.65.0 (only `build resourceset`), `flux-schema` with its schema files at `/catalog/latest`, `sh`, `awk`, `base64` (`-w0`), `grep`, `cat`, `basename`, `dirname` | `tests/render.sh` |
| `policy` | `bash`, `python3` 3.12, PyYAML 6.0.2, `grep` | `tests/policy.sh` |
| `build` | `buildah` 1.46.1 with `fuse-overlayfs` (the pod needs `/dev/fuse` and user namespaces) | `buildah build`, `buildah push` |
| `selftest` | `buildah` 1.46.1 | `buildah run --network none` on the candidate |
| `publish` | `skopeo` 1.25.1 | `skopeo copy` to Harbor |

- PyYAML is the only Python package the checks import. Everything else is the standard library.
- The four `render` tools and `/catalog` come from the `flux-operator-cli` v0.65.0 image together. Without the local schema files, `flux-schema` downloads them from GitHub.
- None of these tools needs a cluster, credentials or a Docker daemon. `kubectl` and the Flux tools only render YAML offline.

## Open

- Jobs that fetch at run time fail on the work runner: `checks` and `policy` run `pip install pyyaml` from PyPI, and `shellcheck` runs `apk add git`. Those tools have to be in the job's image already.
- The Kubernetes executor is unproven. The lab runner is a Docker executor, so these haven't been tried:
  - finding `/busybox/sh` in the distroless render image;
  - the nonroot user (65532) writing `rendered/`;
  - `policy` getting `render`'s artifact;
  - `buildah` getting `/dev/fuse` and user namespaces in a pod.

- The destination names are picked in the Gitops PR, by Gitops' conventions. Gitops mirrors Flux images as `${HARBOR_PROJECT}/flux/<name>` (`bootstrap/mirror/bootstrap.yaml`, beside `flux-operator-bootstrap`), which would make the render image `flux/flux-operator-cli`.
- `release/update-pins.py` looks digests up upstream, and `.github/run-gitlab-job.py` pulls upstream. Both need each Harbor reference's upstream source, which lives in Gitops' inventory. Decide how this repo gets it.
- With no Internet access, the `build` job also fails on what the Dockerfile fetches. These need mirrors, not runner tools. The user decided about images only.
  - brew installs from `packages/brew.txt`, in the `BREW_IMAGE` stage.
  - `apt-get install` of `patchelf`, `unzip`, `python3` and `libicu76`.
  - `pip wheel` from `packages/python.txt`, and `ansible-galaxy collection install`.
  - Release files from github.com (codex, tflint, pwsh) and the VS Code server from update.code.visualstudio.com.
- The lab stands in `k8sc-registry` (`registry.local:5000`) for Harbor, with the pinned images copied in by digest. (User, 2026-12-12.)
