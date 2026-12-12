# 01: Run the render checks in the pipeline, without Docker

**What to build:** pipeline jobs that render the ResourceSet and run the checks that read the rendered manifests. Those checks already exist in the first half of `tests/cluster.sh`:

- kustomize and the ResourceSet render for every sample Roster
- schema validation (kubeconform today)
- `tests/cluster_policy.py`: Pod Security `restricted`, the six State Directory mounts, uid 1000, the readiness probe
- removing an admin drops everything generated for them
- `tests/cluster_update.py`

Today no pipeline job runs them. `tests/all.sh` runs `cluster.sh` only when Docker, kubectl and the flux-operator CLI are all present, and the pipeline's `checks` job runs only `--files`. So a change to `manifests/devcontainer/resourceset.yaml` that breaks the Pod passes CI. It shows up only when someone runs the full `tests/all.sh` locally, or when an admin restarts their Pod.

For example, changing the mount path `/home/dev/workspace` to `/home/dev/work` still gives a valid StatefulSet, and the Pod starts and passes its readiness probe. Only `cluster_policy.py` ("the volume is mounted at exactly the six listed paths") catches it.

None of these checks needs a cluster or a Docker daemon. The Docker half of `cluster.sh` and `tests/secrets-klogin.sh` stay local-only, because the work pipeline uses buildah and has no Docker daemon.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

## Decisions

The first attempt (branch `ci-render-checks`) built its own job image with kubeconform and two community schema repositories pinned by commit. It worked, but it moved away from Flux's own tools, so it was replaced by the decisions below (User, 2026-12-12). The research behind them is in `.scratch/ci-render-checks/research-flux-native-render-checks.md`. Decisions 1–3 are recorded in `docs/adr/0003-pipeline-checks-use-flux-tools-offline.md`.

1. **Flux's own tools first.** Use the tools and images the Flux project publishes. Use a third-party one only where Flux has nothing equivalent, with a comment saying why.
2. **The devcontainer's own rules stay ours.** `tests/cluster_policy.py` and `tests/cluster_update.py` keep running in CI. No Flux tool catches a mistake like the mount path above.
3. **The checks before merge run offline, with no live cluster.** No server-side dry-run against the Management Cluster, and no preview environments per merge request. Flux posting a commit status after merge is a separate, optional Gitops change.
4. **Schemas for the latest Kubernetes,** from the catalog baked into the image (`/catalog/latest`). The schemas don't follow the clusters' minor version, so there is no Kubernetes version or schema commit to pin.
5. **The job image is upstream's `ghcr.io/controlplaneio-fluxcd/flux-operator-cli`, pinned by tag and digest.** It bundles `flux-operator`, `flux`, `flux-schema` with its catalog, and `kubectl`. It comes from upstream like every other job image for now, and moves to Harbor with the rest in harbor-images 01 (`.scratch/harbor-images/issues/01-pipeline-images-from-harbor.md`). `release/update-pins.py` moves it as one new image group, `flux-operator-cli`.
6. **Two jobs.**
   - `render` (stage `test`, `needs: []`) runs a POSIX `sh` script in that image. For every sample Roster and the committed one, it runs `kubectl kustomize`, then `flux envsubst --strict`, then `flux-operator build rset`, then `flux-schema validate --schema-location /catalog/latest`: the image's own `flux-schema` binary, because `flux schema` is a `flux` plugin the image doesn't install ("unknown command"; same tool, same catalog). The image has busybox `sh`, no bash and no Python. The rendered YAML and Rosters are a GitLab artifact.
   - `policy` (`needs: [render]`) runs the Python checks on that artifact, in the `python` image the `checks` job already uses.
   - `publish` waits on both.
7. **The same scripts run everywhere.** On GitHub the job checks out on the runner, then runs the render script in the same image with `docker run --network none` (the image has no C library, so it can't be the job's `container:` for JavaScript actions such as `actions/checkout`), then runs the Python checks. `.github/run-gitlab-job.py` runs both as root, so the render job can write its output into the runner's checkout for the policy job; on GitLab it runs as the image's nonroot user (lab pipeline 399). Locally, `tests/cluster.sh` runs the render script in the same image through Docker, then the Python checks, then the Pod cases. There are no unpinned local binaries; without Docker it skips and says why.
8. **`tests/site/subst.py` is deleted.** `flux envsubst --strict` replaces the substitution, with the facts exported as environment variables: a few lines of `sh` source `tests/site/facts.env` and compute `DEVCONTAINER_SITE_ENV_B64` and `DEVCONTAINER_SITE_CA_B64` with `base64 -w0`. `facts.env` is the one list of fact names; `tests/repo.py` and `docs/check.sh` read its `NAME=` lines themselves instead of calling `subst.py --names`.

## Acceptance

- [x] First: `flux envsubst --strict` gives the same output as `subst.py` for the kustomize output and every sample Roster, including the set-but-empty `DEVCONTAINER_GATEWAY_ADDRESS`, and fails on a missing variable. If it doesn't, stop and take decision 8 back to the user
- [x] `tests/site/subst.py` is gone, and `tests/repo.py` and `docs/check.sh` read the fact names from `facts.env`
- [x] A pipeline job `render` runs the render script in the pinned `flux-operator-cli` image and validates every rendered Roster's output with `flux-schema validate` (decision 6) against the baked catalog
- [x] A pipeline job `policy` runs `cluster_policy.py`, the removed-admin check and `cluster_update.py` on `render`'s artifact, and `publish` waits on both jobs
- [x] `tests/ci.py` checks that both jobs exist with those `needs`, and that the `render` image is pinned by digest
- [x] `release/update-pins.py` moves the `flux-operator-cli` image's tag and digest, with a recorded lookup under `tests/update-pins/`
- [x] Locally, `tests/cluster.sh` uses the same image through Docker, and `tests/all.sh` skips it with a named reason when Docker isn't running
- [ ] The Pipeline runs both jobs and passes with no fetch from the Internet at run time. `render` fetches nothing (it passes under `--network none` locally and through `run-gitlab-job.py`), but `policy` runs `pip install pyyaml==6.0.2` from PyPI, as the `checks` job does. Open until the user decides (see Open)
- [x] Seen red: with one `volumeMounts` path changed in `manifests/devcontainer/resourceset.yaml`, the pipeline's `policy` job fails on the lab GitLab
- [x] `.github/workflows/checks.yml` runs both jobs like the others

## Open

- **The policy job installs PyYAML from PyPI at run time,** like the `checks` job. Either the acceptance line above covers only `render`, or `policy` (and `checks`) need an image with PyYAML in it, which fits harbor-images 01.

- **No network and no credentials for these jobs** (proposed, not yet decided). The tools can't be limited to the switches the jobs use, so limit what they can reach: no network (GitHub and local already run with `--network none`; in GitLab, a runner tagged for these jobs with `network_mode = "none"`, which first needs a test on the lab runner that the artifact upload still works), no kubeconfig or tokens (every sensitive GitLab variable protected, and `tests/ci.py` checking the two jobs reference none), and the image running as nonroot. Optionally, `release/update-pins.py` checks upstream's cosign signature before moving the pin.
- **The Harbor path for this image** (Gitops' `flux/<name>` style or the upstream path) belongs to harbor-images 01.

## Comments

**From the retro on session 8de12c55 (2026-12-11):** PR #18 changed only Docker seams, and no CI job covered it. The user decided the Docker seams stay out of CI. After learning that the two renderers work offline, they agreed to run the render half in a job image. This ticket also covers candidate #2 from the 2026-12-09 architecture review ("checks read the rendered ResourceSet instead of regexing the template") only where it overlaps: moving `tests/repo.py`'s template-text checks onto the rendered output is out of scope here.

**The first attempt (branch `ci-render-checks`, 2026-12-11/12):** a `render` job built `tests/render/Dockerfile` (python, kubectl, the flux-operator CLI, kubeconform, and the yannh and datreeio schemas sparse-checked out at pinned commits) and ran `tests/cluster.sh` in it with `--network none`. It needed five new update-pins groups. Evidence it worked, kept for reference:
- Lab pipeline 364: `render` passed, validating against the baked schemas with no network.
- Lab pipeline 365 (throwaway branch, `/home/dev/workspace` changed to `/home/dev/work`): `render` failed with "the volume is mounted at exactly the six listed paths, each its own subPath" for alice, bob and admin.

Carry across by hand: the `tests/ci.py` checks for the `render` job, the README and release owner guide changes, the `docs/check.sh` regex fix that matches hyphenated update-pins group names, and the harbor-images 01 ticket (it was added on that branch), with `flux-operator-cli` added to its image list. Delete `ci-render-checks` (locally and on the lab) once this branch merges.

**Implementation (branch `flux-render-checks`, 2026-12-12):** `tests/render.sh` (POSIX `sh`, in the image) and `tests/policy.sh` (bash and Python) are the two jobs' scripts; `tests/pod.sh`'s `render` runs `render.sh` in the image through Docker for `tests/cluster.sh` and `tests/secrets-klogin.sh`. `render.sh` also validates the kustomize build itself, so the ResourceSet and Roster are checked against their CRDs, and `one-older-tag.yaml` now goes through `cluster_policy.py` like the other samples. Evidence:
- `flux envsubst --strict` vs `subst.py`, before the deletion: byte-identical output (after CRLF) for the kustomize build and all six Rosters; the set-but-empty `DEVCONTAINER_GATEWAY_ADDRESS` gives `none` in both; with `HARBOR_HOST` unset it fails with `variable not set (strict mode): "HARBOR_HOST"`.
- Lab pipeline 399 (this branch): `render` and `policy` pass; `render` ran as the image's nonroot user and uploaded `rendered/` (16 files). The `build` jobs were cancelled to free the runner; this ticket changes nothing they cover.
- Lab pipeline 398 (throwaway branch `flux-render-checks-red`, `/home/dev/workspace` changed to `/home/dev/work`): `render` passes, `policy` fails with "the volume is mounted at exactly the six listed paths, each its own subPath" for admin, alice and bob.
- Locally, a misspelled field (`allowPrivilegeEscalaton`) fails `render` with "additional properties ... not allowed", so `flux-schema` is as strict as kubeconform `-strict` was.
- `tests/cluster.sh` locally: render, policy and the Pod cases pass in about 13 seconds. GitHub's route (`run-gitlab-job.py --network none render`, then `policy`) passes from a copy of the checkout on C: (this machine's D: bind mounts come up empty).
