# 01: Every image the pipeline runs comes from Harbor

**What to build:** the GitLab pipeline pulls no image from the Internet. Today every job's `image:` names a public registry: `quay.io/buildah/stable`, `docker.io/koalaman/shellcheck-alpine`, `docker.io/hadolint/hadolint`, `python:…-slim-bookworm`, `quay.io/skopeo/stable`, and the render job's `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` (ci-render-checks 01). Buildah also pulls the Dockerfiles' bases from upstream: `DHI_BASE` from dhi.io, `BREW_IMAGE` from ghcr.io, and `HADOLINT_IMAGE` from docker.io. Afterwards each of them comes from Harbor, the way the Gitops repository runs its images.

**Blocked by:** None

**Status:** needs-triage

## Decisions so far

1. **Follow the Gitops repository's conventions.** This project is going to live in the Gitops project. Images are written as `$HARBOR_HOST/$HARBOR_PROJECT/<destination>:<tag>@<digest>`, as Gitops writes `${HARBOR_REGISTRY}/${HARBOR_PROJECT}/…`, with the GitLab Harbor integration's variable names. (User, 2026-12-11/12.)
2. **Base images come from Harbor too,** not only job images. (User, 2026-12-11.)
3. **The mirror inventory lives in the Gitops repository, not here.** Gitops lists every image it mirrors into Harbor in `bootstrap/mirror/*.yaml` (`flux mirror` Configs: an upstream `source` and a Harbor `destination`, grouped by user, such as `gitlab/gitlab-opentofu`), and `bootstrap/mirror/mirror.sh` syncs them. This repo's pipeline images get entries there, in a Gitops PR of their own. This repo only switches its references to those destinations. The user doesn't want the inventory in the repo that moves into Gitops. (User, 2026-12-12.)

## Open

- The destination names are picked in the Gitops PR, by Gitops' conventions. Gitops mirrors Flux images as `${HARBOR_PROJECT}/flux/<name>` (`bootstrap/mirror/bootstrap.yaml`, beside `flux-operator-bootstrap`), which would make the render image `flux/flux-operator-cli`.
- `release/update-pins.py` looks digests up upstream, and `.github/run-gitlab-job.py` pulls upstream. Both need each Harbor reference's upstream source, which lives in Gitops' inventory. Decide how this repo gets it.
- Release assets that builds download (codex, tflint, pwsh) still come from GitHub. The user decided about images only.
- The lab stands in `k8sc-registry` (`registry.local:5000`) for Harbor, with the pinned images copied in by digest. (User, 2026-12-12.)
