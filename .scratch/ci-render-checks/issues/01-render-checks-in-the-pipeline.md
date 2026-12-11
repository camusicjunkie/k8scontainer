# 01: Run the render checks in the pipeline, without Docker

**What to build:** a pipeline job that renders the ResourceSet and runs the checks that read the rendered manifests. Those checks already exist in the first half of `tests/cluster.sh`:

- kustomize and the ResourceSet render for every sample Roster
- kubeconform
- `tests/cluster_policy.py`: Pod Security `restricted`, the six State Directory mounts, uid 1000, the readiness probe
- removing an admin drops everything generated for them
- `tests/cluster_update.py`

Today no pipeline job runs them. `tests/all.sh` runs `cluster.sh` only when Docker, kubectl and the flux-operator CLI are all present, and the pipeline's `checks` job runs only `--files`. So a change to `manifests/devcontainer/resourceset.yaml` that breaks the Pod passes CI. It shows up only when someone runs the full `tests/all.sh` locally, or when an admin restarts their Pod.

None of these checks needs a cluster or a Docker daemon:

- `kubectl kustomize` and `flux-operator build resourceset` render YAML offline.
- kubeconform is a static binary.
- The checks themselves are Python with PyYAML.

The Docker half of `cluster.sh` and `tests/secrets-klogin.sh` stay local-only, because the work pipeline uses buildah and has no Docker daemon.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

## Decisions

1. **The job image holds everything, so nothing is fetched from the Internet at run time.** The image is built in this pipeline from a pinned Dockerfile and contains:
   - kubectl (or standalone kustomize)
   - the flux-operator CLI
   - kubeconform
   - python3 with PyYAML
   - kubeconform's schemas: the pinned Kubernetes version's, plus the Gateway API CRDs' from the datreeio catalog

   Every version is pinned, and `release/update-pins.py` moves it. (User, 2026-12-11.)
2. Because the schemas are baked in, the job doesn't need the runners to reach GitHub. `cluster.sh` points kubeconform at the baked schemas when they're present, and falls back to the network locations otherwise.

## Acceptance

- [ ] The render half of `tests/cluster.sh` runs without Docker: kubeconform runs as a local binary when one is on PATH, and through `docker run` otherwise. The Docker Pod cases still run only when the image is present, as now
- [ ] `tests/all.sh` runs `cluster.sh` when kubectl, the flux-operator CLI and kubeconform are present, even with no Docker, and the Pod cases skip with a named reason
- [ ] A pipeline job (`render`, stage `test`) runs it from the job image built in this pipeline, with no network access needed at run time, and `tests/ci.py` checks that the job exists and that the job image's base is pinned by digest
- [ ] Every tool and schema version in the job image has one definition, and `release/update-pins.py` moves it
- [ ] The Pipeline runs the job with no network access and passes, which shows the schemas come from the image
- [ ] Seen red: with one `volumeMounts` path changed in `manifests/devcontainer/resourceset.yaml`, the pipeline's `render` job fails on the lab GitLab
- [ ] `.github/workflows/checks.yml` runs the new job like the others

## Comments

**From the retro on session 8de12c55 (2026-12-11):** PR #18 changed only Docker seams, and no CI job covered it. The user decided the Docker seams stay out of CI. After learning that the two renderers work offline, they agreed to run the render half in a job image. This ticket also covers candidate #2 from the 2026-12-09 architecture review ("checks read the rendered ResourceSet instead of regexing the template") only where it overlaps: moving `tests/repo.py`'s template-text checks onto the rendered output is out of scope here.
