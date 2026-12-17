# 01: Every image the pipeline runs comes from Harbor

**What to build:** the GitLab pipeline pulls no image from the Internet. Today every job's `image:` names a public registry: `quay.io/buildah/stable`, `docker.io/koalaman/shellcheck-alpine`, `docker.io/hadolint/hadolint`, `python:…-slim-bookworm`, `quay.io/skopeo/stable`, and the render job's `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` (ci-render-checks 01). Buildah also pulls the Dockerfiles' bases from upstream: `DHI_BASE` from dhi.io, and `BREW_IMAGE` from ghcr.io. (`HADOLINT_IMAGE` goes away: decision 14.) Afterwards each of them comes from Harbor, the way the Gitops repository runs its images.

**Blocked by:** the runner's image (decision 5), the work image repository's buildah image with the check tools added. The Gitops mirror entries are also needed before the job images can switch.

**Status:** needs-triage

## Decisions so far

1. **Follow the Gitops repository's conventions.** This project is going to live in the Gitops project. Images are written as `$HARBOR_HOST/$HARBOR_PROJECT/<destination>:<tag>@<digest>`, as Gitops writes `${HARBOR_REGISTRY}/${HARBOR_PROJECT}/…`, with the GitLab Harbor integration's variable names. (User, 2026-12-11/12.)
2. **Base images come from Harbor too,** not only job images. (User, 2026-12-11.)
3. **The mirror inventory lives in the Gitops repository, not here.** Gitops lists every image it mirrors into Harbor in `bootstrap/mirror/*.yaml` (`flux mirror` Configs: an upstream `source` and a Harbor `destination`, grouped by user, such as `gitlab/gitlab-opentofu`), and `bootstrap/mirror/mirror.sh` syncs them. This repo's pipeline images get entries there, in a Gitops PR of their own. This repo only switches its references to those destinations. The user doesn't want the inventory in the repo that moves into Gitops. (User, 2026-12-12.)
4. **The work runner is a Kubernetes executor with no Internet access.** Each job runs in the image it names. A tool that no dhi.io image provides is baked into the runner's image instead of pulled from a public registry. (User, 2026-12-12.) It runs the check jobs only; the buildah jobs run on the build runner (decision 12). (User, 2026-12-16.)
5. **Every job runs in one image: the work image repository's buildah image, with the check tools added.** The user keeps their image builds in a work repository, one directory per image (`buildah/`, `packer-builder/`). Its `buildah/Dockerfile` is `quay.io/buildah/stable` with `STORAGE_DRIVER=vfs`, `BUILDAH_FORMAT=docker` and `BUILDAH_ISOLATION=chroot`. vfs needs no `/dev/fuse` in the pod. Buildah is the pipeline's main tool (`build`, `selftest`, `publish`). The tools in "Tools the jobs need" are layered on top. There is no separate checks image. (User, 2026-12-15.)
   - Superseded: ~~one shared automation image, `$TOFU_CI_IMAGE`~~ (2026-12-13). The Dockerfile brought on 2026-12-14 was the Packer builder's image, which has no tofu and no kubectl. ~~A new DHI-based `ci-checks/` image~~ (2026-12-14).
   - Its image builds fetch from the Internet: Docker Hub, HashiCorp's apt repository, GitHub releases, PyPI and Galaxy.
   - k8scontainer is public, so the work repository's host, group path and CA certificates stay out of this repo.
6. **The buildah image moves from v1.43.2 to the pipeline's pin, v1.46.1, by digest.** Its base already has `python3` and `git` (Fedora 45). Fedora's `python3-pyyaml` 6.0.3 is added with dnf. `flux`, `flux-operator`, `flux-schema`, `/catalog` and `kubectl` come from the flux-operator CLI image (decision 7). `shellcheck` 0.10.0 and `hadolint` 2.15.1 are copied as static binaries from their official images. `publish` changes from `skopeo copy` to `buildah push`, so the pipeline no longer needs skopeo. (User, 2026-12-15.)
   - Superseded: ~~the buildah image rebuilt on the DHI base with Debian's buildah 1.39.3~~ (2026-12-15). Debian stable freezes buildah at 1.39.3, and upstream buildah releases ship source only.
   - Tried 2026-12-15 in Docker, image 350 MB:
     - Offline, all of these pass: the image's self-test (30 checks), `tests/all.sh --files`, `lint-scripts.sh`, `lint.sh shellcheck`, `lint.sh hadolint`, `render.sh` and `policy.sh`.
     - Privileged, these work: `buildah build` with `RUN --mount=type=bind`, `buildah run --network none` and `buildah push`.
     - Built this repo's `image/Dockerfile` end to end at 3b9b72d, as the `build` job does, in Docker with 16 CPUs and a home Internet connection:
       - `buildah build`: 22 min (1324 s). vfs storage afterwards: 14 GB.
       - The image: 6.6 GB unpacked and 1.9 GB compressed, 11 layers.
       - `devc-selftest` under `buildah run --network none`: 114 checks passed, in 90 s.
       - `buildah push` to the lab registry: 101 s.
       - So the `build` job needs at least about 16 GB of disk for buildah's storage on vfs.
       - One `buildah push` to an `oci-archive` on a Windows bind mount failed with "Digest did not match". Pushing to the registry and to an archive in the storage volume both passed, so it was the bind mount.
     - Not tried yet: the build runner (decision 12).
7. **The Flux tools and kubectl come from the flux-operator CLI image.** `flux`, `flux-operator`, `flux-schema`, `/catalog` and `kubectl` are copied from that image as static binaries, all pinned by its one digest. They're the same binaries the `render` job runs today, so there's no `flux` symlink and `tests/render.sh` doesn't change. ~~A `flux` symlink to DHI's `flux-cli`~~ (2026-12-14). (User, 2026-12-14.)
   - Brew was looked at and rejected (2026-12-14). Its `flux`, `flux-operator` and `kubernetes-cli` are static, but brew has no `flux-schema` and no catalog, so the CLI image is needed anyway. Brew also installs the latest version, not a pin. Brew's `shellcheck` and `hadolint` need brew's gmp, libffi and libstdc++ and glibc 2.38, so they come from their official images.
8. **The buildah image's repository owns the versions of its tools.** `release/update-pins.py` drops the `shellcheck` and `flux-operator-cli` groups, and no longer touches the `hadolint` job. It keeps `dhi`, `brew` and the Dockerfile's ~~`HADOLINT_IMAGE`~~ hadolint pin (now a release download, decision 14), and gains the buildah image's digest. (User, 2026-12-14.)
9. **Every job names the image by one variable, `image: $BUILDAH_IMAGE`,** set at the group level the way Gitops sets `$TOFU_CI_IMAGE`. ~~`$CI_CHECKS_IMAGE` and `$BUILDAH_IMAGE`~~ (2026-12-14). (User, 2026-12-15.)
10. **Use a dhi.io image when one already has the tools; otherwise build your own on whatever base suits the main tool.** The user uses DHI for images that already contain what they need, because those carry fewer vulnerabilities. If DHI has no such image, they make their own. Tools come from their official distributions, the way the packer-builder image installs packer from HashiCorp and govc from GitHub. dhi.io has no buildah image, so the buildah image stays on `quay.io/buildah/stable`. (User, 2026-12-15.)
11. **The build jobs run buildah rootless, with no privileged mode.** (User, 2026-12-15: "I'm all for rootless.")
    - **The job container:** runs as uid 1000, the base's `build` user. buildah's storage goes on a real volume at `/home/build/.local/share/containers`, because overlay can't sit on the container's own overlay root.
    - **The image:** adds `/etc/containers/storage.rootless.conf.d/30-native-overlay.conf` (`mount_program = ""`, `mountopt = "nodev"`). The base's `20-image_build.conf` sets `fuse-overlayfs`, which needs `/dev/fuse`, and `fsync=0`, which the kernel's overlay rejects.
    - **Jobs:** set `STORAGE_DRIVER: overlay`. The kernel's overlay in a user namespace needs Linux 5.13 or later on the build runner; on an older kernel the jobs fall back to `vfs` (14 GB per build instead of 6.1 GB).
    - **Seccomp has to allow `unshare(CLONE_NEWUSER)`.** Docker's default profile blocks it, so the build runner sets `security_opt = ["seccomp=unconfined"]` (or a profile that allows it). AppArmor (`docker-default` on Ubuntu) or SELinux on that server may also block the mounts. A test job on the build runner settles it.
    - Superseded: ~~a Kubernetes namespace at the `baseline` Pod Security level, `hostUsers: false`, an `emptyDir` or generic ephemeral volume~~ (2026-12-16, decision 12).
    - Tried 2026-12-15 in Docker, as uid 1000 with no privileges and only `--security-opt seccomp=unconfined`, on this repo's `image/Dockerfile` at 3b9b72d:
      - build in 23 min (1360 s);
      - overlay storage 6.1 GB, against vfs's 14 GB;
      - `devc-selftest` under rootless isolation: 114 checks passed, in 40 s, against 90 s on vfs.
12. **`build`, `selftest` and `publish` run on a build runner outside Kubernetes, on the Connected Side, with Internet access.** It's the Linux server with a Docker daemon where the user builds images today, registered as a GitLab Runner with the Docker executor, so the jobs run in `$BUILDAH_IMAGE` there too. The check jobs stay on the Kubernetes runner. (User, 2026-12-16.)
    - The `build` job's downloads (brew, apt, `pip wheel`, Galaxy, GitHub release files, the VS Code server) need no mirrors: only where the Standard Image runs is offline, and `selftest` proves that with `--network none`.
    - The jobs pick their runner by tag, through variables, so the runners' tag names stay out of this public repo: `tags: [$BUILD_RUNNER_TAG]` on the buildah jobs, `tags: [$CHECKS_RUNNER_TAG]` on the rest.
    - The runner's `[runners.docker]`: `privileged = false`, `security_opt = ["seccomp=unconfined"]`, and a volume at `/home/build/.local/share/containers` (decision 11). A path-only `volumes` entry is a runner cache volume and outlives the job: it keeps buildah's layer cache between builds, about 6 GB per concurrent job, unless `disable_cache = true`.
    - The job runs as uid 1000 through `[runners.docker]` `user = "1000"` or the job's `image: { docker: { user: "1000" } }`.
    - The server runs Photon OS (no AppArmor). Its version decides the storage driver: Photon 5's kernel 6.1 runs the kernel's overlay rootless; Photon 4's 5.10 falls back to vfs, or to fuse-overlayfs with `devices = ["/dev/fuse"]`. Still to check: the version, `user.max_user_namespaces`, SELinux, and disk.
13. **Candidates go through a Harbor project named `candidate`, not GitLab's registry.** The user wants one central place for images; GitLab's registry exists but isn't used. (User, 2026-12-16.)
    - `build` pushes `$HARBOR_HOST/candidate/standard:<commit>-<pipeline id>`, `selftest` pulls it, and `publish` copies the tested digest within Harbor to the release repository. `CANDIDATE` and the three jobs' logins change from `$CI_REGISTRY` to Harbor; nothing else does.
    - The robot account needs push on `candidate` and on the release project.
    - `candidate` gets a tag retention policy that keeps images pushed in the last 7 days; Harbor's scheduled garbage collection frees the space. Each candidate is about 1.9 GB compressed.
    - Leave scan-on-push off on `candidate`, or every pipeline's candidate is scanned. No tag immutability rule there; each candidate tag is unique anyway.
14. **hadolint has two copies with two jobs, and they don't have to match.** (User, 2026-12-17.)
    - **The Standard Image keeps hadolint,** for the people who use it: the `exiasr.hadolint` VS Code extension needs the binary, and the self-test checks it. It comes from hadolint's GitHub release (`hadolint-linux-x86_64`, a static binary) in the Dockerfile's `downloads` stage, pinned by `HADOLINT_VERSION` and `HADOLINT_SHA256` like Codex, tflint and pwsh. hadolint publishes `checksums.sha256` with each release. `HADOLINT_IMAGE` and its `FROM` stage go away, so there's one less image to mirror into Harbor. Brew's build stays out: it needs brew's libraries (decision 7).
    - **The `hadolint` job runs the buildah image's hadolint** (decision 6). That copy is the CI gate; the Standard Image's copy lints while people edit. The work repository's buildah Dockerfile may fetch it the same way, from the GitHub release.
    - **The job checks a minimum version, not an exact match.** `tests/lint.sh hadolint` fails, naming both versions, when `hadolint --version` is older than the floor. The floor is the latest hadolint release, read from the Standard Image's `HADOLINT_VERSION`, which `release/update-pins.py` moves to the latest release. (User, 2026-12-17: "The minimum version of hadolint can just be the latest version.") The job is offline, so "latest" is that pin, not a lookup at run time. The latest release on 2026-12-17 is v2.16.1 (2026-12-07); both copies are at 2.15.1 today.
    - Order when the pin moves: the buildah image gets the new hadolint first. Otherwise this repository's pin change turns the `hadolint` job red until it does. `tests/ci.py` drops its "the hadolint job uses the image `HADOLINT_IMAGE` pins" check.
    - Nothing has to read the work repository, so the cross-repository match problem goes away instead of being guarded.
    - `release/update-pins.py`'s `hadolint` group moves from an image tag to a release download, read from the `ADD --checksum` line like the other downloads (update-pins 02).

## Tools the jobs need

Every tool the pipeline runs, by job. All of them are in the one buildah image (decision 5). "Where each tool comes from" below says where each comes from.

| Job | Tools (pinned version) | Used for |
|---|---|---|
| `checks` | `bash`, `python3` 3.12, PyYAML 6.0.2, `sed`, `grep`, `awk`, `sort`, `mktemp` | `tests/all.sh --files`: `tests/ci.py`, `tests/repo.py`, `tests/update-pins.py`, `docs/check.sh` |
| `shellcheck` | `shellcheck` 0.10.0, `git`, `sh`, `head`, `tr`, `grep`, `xargs`, `sort`, `wc`, `cp`, `mktemp` | `tests/lint-scripts.sh`, `tests/lint.sh shellcheck` |
| `hadolint` | `hadolint` at least the Standard Image's `HADOLINT_VERSION`, the latest release (decision 14), `sh`, `sed`, `grep` | `tests/lint.sh hadolint` |
| `render` | `kubectl` (only `kubectl kustomize`), `flux` 2.10.2 (only `flux envsubst`), `flux-operator` 0.65.0 (only `build resourceset`), `flux-schema` with its schema files at `/catalog/latest`, `sh`, `awk`, `base64` (`-w0`), `grep`, `cat`, `basename`, `dirname` | `tests/render.sh` |
| `policy` | `bash`, `python3` 3.12, PyYAML 6.0.2, `grep` | `tests/policy.sh` |
| `build` | `buildah` 1.46.1, vfs and chroot (decision 6) | `buildah build`, `buildah push` |
| `selftest` | `buildah` 1.46.1 | `buildah run --network none` on the candidate |
| `publish` | `buildah` 1.46.1 (decision 6; was `skopeo` 1.25.1) | `buildah push` to Harbor |

- PyYAML is the only Python package the checks import. Everything else is the standard library.
- The four `render` tools and `/catalog` come from the `flux-operator-cli` v0.65.0 image together. Without the local schema files, `flux-schema` downloads them from GitHub.
- None of these tools needs a cluster, credentials or a Docker daemon. `kubectl` and the Flux tools only render YAML offline.

### Where each tool comes from

In the buildah image (decisions 5–7), checked on 2026-12-15 against `quay.io/buildah/stable:v1.46.1@sha256:ed2d2618…` (Fedora 45).

| Tool | Pipeline pin | Source |
|---|---|---|
| `bash`, `sh`, `sed`, `grep`, `awk`, `base64`, `sort`, `mktemp`, `head`, `tr`, `xargs`, `wc`, `cp`, `cat`, `basename`, `dirname` | — | the base |
| `python3` | 3.12 | the base, Fedora's 3.15.2. `tests/all.sh --files` and `tests/policy.sh` pass on it |
| PyYAML | 6.0.2 | Fedora `python3-pyyaml` 6.0.3, dnf |
| `git` | — | the base |
| `buildah` | 1.46.1 | the base |
| `flux` 2.10.2, `flux-operator` 0.65.0, `flux-schema` + `/catalog`, `kubectl` 1.37.4 | from the CLI image | copied from `flux-operator-cli` v0.65.0, static |
| `shellcheck` | 0.10.0 | copied from `koalaman/shellcheck-alpine:v0.10.0`, static. Fedora has 0.11.0 |
| `hadolint` | 2.15.1 | copied from `hadolint/hadolint:v2.15.1-debian`, static |

- dhi.io was checked on 2026-12-15 against its public catalog (`github.com/docker-hardened-images/catalog`, 863 images). It has `shellcheck`, `python`, `kubectl`, `flux-cli` and `git` images, and `kaniko`, `buildkit` and `crane`. It has no `buildah`, `skopeo`, `hadolint` or flux-operator CLI image.
- An earlier table checked what the DHI base `dhi.io/debian-base:trixie-dev` offers through apt (2026-12-12/13). It's superseded by decision 10, and it's in git history.

## Open

- **A validation checklist, when the work is done.** The user asked for one (2026-12-15). It goes into `docs/e2e-checklist.md` as a new section after 11, "The pipeline's linter jobs", and covers what only the work runner can prove:
  - the buildah image built and published to Harbor, and its self-test run;
  - every job pulling `$BUILDAH_IMAGE` from Harbor with no Internet;
  - each job's red case, such as the `render` mount-path change in ci-render-checks 01;
  - the build runner: `build` rootless on overlay (or vfs), with its time and disk use;
  - `selftest` and `publish` through `buildah push`;
  - `update-pins.py` after its groups drop.

- ~~**hadolint has to match across two repositories.**~~ Settled by decision 14: a minimum version, the latest release, not a match.

- Jobs that fetch at run time fail on the work runner: `checks` and `policy` run `pip install pyyaml` from PyPI, and `shellcheck` runs `apk add git`. Those tools have to be in the job's image already.
- The Kubernetes executor is unproven for the check jobs. The lab runner is a Docker executor, so these haven't been tried:
  - writing `rendered/` in the job pod;
  - `policy` getting `render`'s artifact.
- The build runner is unproven: rootless buildah with the kernel's overlay under its kernel, seccomp, AppArmor or SELinux (decisions 11 and 12).

- The destination names are picked in the Gitops PR, by Gitops' conventions. Gitops mirrors Flux images as `${HARBOR_PROJECT}/flux/<name>` (`bootstrap/mirror/bootstrap.yaml`, beside `flux-operator-bootstrap`), which would make the render image `flux/flux-operator-cli`.
- `release/update-pins.py` looks digests up upstream, and `.github/run-gitlab-job.py` pulls upstream. Both need each Harbor reference's upstream source, which lives in Gitops' inventory. Decide how this repo gets it.
- The lab stands in `k8sc-registry` (`registry.local:5000`) for Harbor, with the pinned images copied in by digest. (User, 2026-12-12.)
