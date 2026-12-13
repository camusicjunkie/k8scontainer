# 01: Every image the pipeline runs comes from Harbor

**What to build:** the GitLab pipeline pulls no image from the Internet. Today every job's `image:` names a public registry: `quay.io/buildah/stable`, `docker.io/koalaman/shellcheck-alpine`, `docker.io/hadolint/hadolint`, `python:…-slim-bookworm`, `quay.io/skopeo/stable`, and the render job's `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` (ci-render-checks 01). Buildah also pulls the Dockerfiles' bases from upstream: `DHI_BASE` from dhi.io, `BREW_IMAGE` from ghcr.io, and `HADOLINT_IMAGE` from docker.io. Afterwards each of them comes from Harbor, the way the Gitops repository runs its images.

**Blocked by:** the runner's image (decision 5). Its current Dockerfile comes into a project of its own on Monday 2026-12-14. The Gitops mirror entries are also needed before the job images can switch.

**Status:** needs-triage

## Decisions so far

1. **Follow the Gitops repository's conventions.** This project is going to live in the Gitops project. Images are written as `$HARBOR_HOST/$HARBOR_PROJECT/<destination>:<tag>@<digest>`, as Gitops writes `${HARBOR_REGISTRY}/${HARBOR_PROJECT}/…`, with the GitLab Harbor integration's variable names. (User, 2026-12-11/12.)
2. **Base images come from Harbor too,** not only job images. (User, 2026-12-11.)
3. **The mirror inventory lives in the Gitops repository, not here.** Gitops lists every image it mirrors into Harbor in `bootstrap/mirror/*.yaml` (`flux mirror` Configs: an upstream `source` and a Harbor `destination`, grouped by user, such as `gitlab/gitlab-opentofu`), and `bootstrap/mirror/mirror.sh` syncs them. This repo's pipeline images get entries there, in a Gitops PR of their own. This repo only switches its references to those destinations. The user doesn't want the inventory in the repo that moves into Gitops. (User, 2026-12-12.)
4. **The work runner is a Kubernetes executor with no Internet access.** Each job runs in the image it names. A tool that no dhi.io image provides is baked into the runner's image instead of pulled from a public registry. (User, 2026-12-12.)
5. **One shared automation image, in a project of its own.** The work runner already runs one image for all automation: Gitops' pipeline names it `$TOFU_CI_IMAGE` ("CI image with tofu, kubectl, curl, and provider mirror"). The user built it locally for the Packer build, and its Dockerfile isn't in any repo yet. The tools in "Tools the jobs need" go into that image, not a second one, so there's one `kubectl` and one place for the pins. Its Dockerfile goes into its own project, not this repo or Gitops. That project builds, tests and publishes it from the DHI base, the way this repo's pipeline builds the Standard Image. The first PR there commits the Dockerfile as it is today. (User, 2026-12-13.)

## Tools the jobs need

Every tool the pipeline runs, by job. Each one comes from a dhi.io image or is baked into the runner's image (decision 4). The runner's image starts from the DHI base the Dockerfile already pins (`DHI_BASE`, `dhi.io/debian-base:trixie-dev`), and the user adds PyYAML there with the other Python packages (user, 2026-12-12). "Where each tool comes from" below says what that base has.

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

### Where each tool comes from

Checked on 2026-12-12 by running `dhi.io/debian-base:trixie-dev@sha256:f90fd43c…` and querying its apt sources. Those are Debian trixie plus DHI's own repository, `dhi.io/deb/debian/main`.

| Tool | Pipeline pin | In the base | Through apt | Source |
|---|---|---|---|---|
| `bash`, `sh`, `sed`, `grep`, `awk` (mawk), `base64` (GNU), `sort`, `mktemp`, `head`, `tr`, `xargs`, `wc`, `cp`, `cat`, `basename`, `dirname`, `tar` | — | yes | — | base |
| `python3` | 3.12 | no | DHI 3.13.5 | DHI apt |
| PyYAML | 6.0.2 | no | Debian `python3-yaml` 6.0.2 | Debian apt, or with the user's Python packages |
| `git` | — | no | DHI 2.47.3 | DHI apt |
| `kubectl` | — | no | DHI 1.36.2 (also `kubectl-1.33` to `-1.37`) | DHI apt |
| `flux` | 2.10.2 | no | DHI `flux-cli` 2.10.2, installed as `/usr/bin/flux-cli` | DHI apt |
| `flux-operator` CLI | 0.65.0 | no | none. DHI's `flux-operator` package is the in-cluster controller and has no `build` command | baked in from `flux-operator-cli` v0.65.0 |
| `flux-schema` + `/catalog` | from the CLI image | no | none | baked in from `flux-operator-cli` v0.65.0 |
| `shellcheck` | 0.10.0 | no | Debian 0.10.0 | Debian apt |
| `hadolint` | 2.15.1 | no | none | baked in from `hadolint/hadolint:v2.15.1-debian` |
| `buildah` | 1.46.1 | no | Debian 1.39.3 only | Debian apt (older) or baked in |
| `skopeo` | 1.25.1 | no | Debian 1.18.0 only | Debian apt (older) or baked in |
| `fuse-overlayfs` | — | no | DHI 1.14 | DHI apt |

- Installed and tried: `flux-cli envsubst --strict` applies `${X:=default}` as `tests/render.sh` needs. DHI's `flux-operator` package only runs the controller.
- Python 3.13 works. On the DHI base with apt's `python3` (3.13.5) and `python3-yaml`, `tests/all.sh --files` and `tests/policy.sh` pass against `tests/render.sh`'s output (2026-12-13). The jobs' 3.12 pin can follow DHI's Python.
- Whether dhi.io publishes ready-made images for these tools wasn't settled. Every lookup of a `latest` tag came back "not found", which may only mean DHI doesn't publish a `latest` tag. The DHI catalog answers it.

## Open

- **The runner's image project** (decision 5) does not exist yet. Settle there:
  - its name;
  - whether `release/update-pins.py`'s groups for these tools move with it;
  - the variable name this repo's jobs use for it. Gitops uses `$TOFU_CI_IMAGE`.

- **The `flux` command name.** DHI installs `flux-cli`. Either `tests/render.sh` calls `flux-cli`, or the runner's image adds a `flux` symlink.
- **`buildah` and `skopeo` versions.** Either take Debian's 1.39.3 and 1.18.0 or bake in the pinned 1.46.1 and 1.25.1. buildah 1.39 hasn't been tried with the Dockerfile's `RUN --mount=type=bind`.
- **Building the runner's image offline.** Its apt installs need `deb.debian.org` and `dhi.io/deb`, which have to be reachable or mirrored where the image is built.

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
