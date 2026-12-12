# Research: Flux-native ways to catch a broken ResourceSet render before merge

Researched 2026-12-12 against flux-operator v0.65.0, Flux v2.10.2 and flux-schema v0.18.1 (the latest releases on that date), and the local checkouts. Every claim has a citation. Anything I couldn't confirm is marked **unverified**.

## The example

An MR changes one line in `manifests/devcontainer/resourceset.yaml:193`:

```yaml
- { name: state, mountPath: /home/dev/work, subPath: workspace }   # was /home/dev/workspace
```

The output is still a valid StatefulSet. A schema validator passes it. The API server accepts it. The Pod starts and passes its readiness probe, because the probe only checks that sshd is listening (`devc-ready 2222`, `resourceset.yaml:188-190`). The admin loses their workspace on the next restart. Today only `tests/cluster_policy.py:38` (`WANT_PATHS`) and `:158` ("the volume is mounted at exactly the six listed paths") catch it.

**Short answer: no Flux-native tool catches this.** Flux tools check schemas, CRD CEL rules, whether the template renders, and (on a live cluster) whether objects apply and become healthy. A rule like "these six paths" is your own policy. It needs your own check. That can be the existing Python, or a Kubernetes admission policy on a live cluster (see the open questions). So the real choice is how much of the *render and schema* half can be Flux-native. The policy half stays custom either way.

## The answer, ranked

1. **The official `flux-operator-cli` image, mirrored to Harbor, replaces `tests/render/Dockerfile`.** It catches template errors plus schema and CRD-CEL errors, offline. It needs one mirrored image and no cluster. The Python policy checks keep running in the existing `python` image. Flux-native: **high**. Upstream documents this exact pipe: `flux operator build rset -f … | flux schema validate`.
2. **Option 1 plus a catalog pinned to the cluster's Kubernetes minor**, generated with `flux schema extract k8s --version X.Y.Z`. It catches the same things, but against the cluster's version instead of "latest". It adds one pin, the Kubernetes version (which you already pin). Flux-native: **high**.
3. **A GitLab commit status from the Management Cluster's existing `devcontainer` Kustomization.** It catches real apply and health failures, but **after merge**, on the `main` commit. It needs a `gitlab` Provider and an Alert in the Gitops repo, plus a GitLab token. There is nothing to mirror. Flux-native: **high**, but it is not a pre-merge gate.
4. **A server-side dry-run of the rendered output against the Management Cluster, run from CI** (`flux-operator build rset … | kubectl diff --server-side` or `kubectl apply --dry-run=server`). It catches schema, CRD-CEL and admission errors against the real CRDs. It needs network access from the runner to the cluster API and a kubeconfig with write RBAC. Flux-native: **medium**. The CLI shows it as an example; it's really a kubectl feature.
5. **ResourceSetInputProvider `GitLabMergeRequest` preview environments on the Management Cluster.** They catch template, apply and health failures for each MR, and post the result back as a commit status or MR comment. They need a live cluster that can reach GitLab, a GitLab token, and a manifest redesign so previews don't collide with production. Flux-native: **highest**, but the riskiest and most work here. It would still miss the mount-path example.
6. **Not useful as a CI gate:** `flux diff kustomization` / `flux build kustomization` (they don't render ResourceSets), `flux-operator diff yaml` (a file-vs-file JSON patch), the flux-operator MCP `diff_kubernetes_manifest` tool (made for agents, needs a cluster), and `flux push artifact` (packages manifests, doesn't validate them).

## Comparison

| Option | Catches schema errors | Catches policy/behaviour (mount path) | Needs a cluster | Network beyond GitLab/Harbor | Harbor mirrors needed | Extra pins to maintain |
|---|---|---|---|---|---|---|
| Current branch (`tests/render/Dockerfile`) | Yes (kubeconform, K8s 1.31 + Gateway API + image automation schemas) | **Yes**, via `cluster_policy.py` | No | Yes at image build time (GitHub, dl.k8s.io) | Python base (planned) | 5 groups: python/PyYAML, kubectl, flux-operator, kubeconform, 2 schema commits |
| 1. `flux-operator-cli` image + `flux schema validate` | Yes, including CRD CEL rules; catalog is K8s latest (1.37.3) | Only if the Python checks stay (separate job) | No | No | `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` | 1 image (tag + digest); the catalog moves with it |
| 2. Option 1 + pinned K8s catalog | Yes, at the cluster's minor | Same as 1 | No (generation fetches from GitHub once, or uses the cluster's `/openapi/v2`) | No in CI; yes when regenerating | Same as 1 | + `KUBE_VERSION` (already pinned today) and a committed catalog directory |
| 3. Commit status from the live Kustomization | Yes (API server), **after merge** | No | Yes: Management Cluster, live | Cluster → GitLab API | None | None in this repo; a Provider/Alert/Secret in Gitops |
| 4. Server-side dry-run from CI | Yes (API server + real CRDs + admission) | No (unless a cluster-side admission policy exists) | Yes: Management Cluster, live | Runner → cluster API | Same image as 1 (has kubectl) | Same as 1 |
| 5. RSIP MR previews | Yes, plus health (Pods become Ready) | **No**: the Pod starts and passes its probe | Yes: Management Cluster (or a new preview cluster), live | Cluster → GitLab API; GitLab → cluster for the optional webhook | Whatever the preview deploys (the Standard Image is already in Harbor) | None in CI; preview RSIP/ResourceSet/Provider/Alert/Secret to maintain in Gitops |

---

## 1. The official flux-operator CLI image with flux-schema

**What it is.** The flux-operator project publishes a CLI container image "which can be used in CI pipelines or Kubernetes Jobs". It bundles `flux-operator`, `flux`, `flux-schema`, `flux-mirror`, `kubectl` and a BusyBox `sh`. ([cmd/cli/README.md:37-52](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/README.md))

- **Registries:** `ghcr.io/controlplaneio-fluxcd/flux-operator-cli` and `quay.io/fluxoperatordev/flux-operator-cli` (same README).
- **Tag scheme:** the bare release tag, for example `v0.65.0`. The release workflow tags `type=raw,value=<git tag>`, builds amd64 and arm64, adds SBOM and provenance, and signs with cosign ([.github/workflows/release.yaml, job `release-tools`, matrix `cli`/`mcp`](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/.github/workflows/release.yaml)). I confirmed `v0.65.0` resolves on ghcr.io (HTTP 200 on the manifest), and the tag list runs `v0.60.0 … v0.64.1` with `sha256-…` signature tags in between.
- **What v0.65.0 bundles** ([cmd/cli/Dockerfile@v0.65.0:1-5, 42-50](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/Dockerfile)): `flux-cli:v2.10.2`, `flux-schema:v0.18.1` **and its catalog at `/catalog`** ("Copy the catalog for offline schema validation"), `flux-mirror:v0.17.0`, `kubectl:v1.37.4`. The base is `gcr.io/distroless/static:debug-nonroot`, and the entrypoint is `flux-operator`.

**What `flux-operator build resourceset` does, and doesn't do.** It reads the ResourceSet, combines inputs from `--inputs-from` (a file) or `--inputs-from-provider` (Static RSIPs only), renders with the operator's own builder, and prints YAML ([build_resourceset.go@v0.65.0:60-63, 115-188](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/build_resourceset.go)). **It does no schema validation of the output.** The code goes straight from `BuildResourceSetFromSpec` to `yaml.Marshal`. It does fail on template errors and on zero output. The README says `build`, `diff` and `patch` are the only commands that need no cluster ([README.md:57, 64-80](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/README.md)).

**What flux-schema adds.** In one line: a kubeconform-style validator that also runs CRD CEL rules. "Validating Kubernetes YAML manifests against JSON Schema and CEL rules using the same evaluation semantics as the Kubernetes API server", with a catalog covering Kubernetes, Gateway API, Flux and Flux Operator CRDs ([flux-schema README:9-16, 20-35](https://github.com/fluxcd/flux-schema/blob/main/README.md)). Its README shows the exact pipe this repo needs:

```shell
flux operator build rset -f tenants.yaml | flux schema validate -s ecosystem
```

([README:84-88](https://github.com/fluxcd/flux-schema/blob/main/README.md)). The Flux agent-skills reference shows the same pipe ([gitops-knowledge/references/resourcesets.md, "Testing ResourceSets Locally"](https://raw.githubusercontent.com/fluxcd/agent-skills/refs/heads/main/skills/gitops-knowledge/references/resourcesets.md)).

Facts that matter for the air gap:

- **`default` and `ecosystem` are network locations.** `default` resolves to `https://raw.githubusercontent.com/fluxcd/flux-schema/main/catalog/latest/…`, and `ecosystem` to `https://schemas.fluxoperator.dev/catalog` ([internal/validator/defaults.go@v0.18.1:8-22](https://github.com/fluxcd/flux-schema/blob/v0.18.1/internal/validator/defaults.go)). In the air gap, pass `--schema-location /catalog/latest`, which is baked into the image. The docs say so: "Use `--schema-location /catalog/latest` rather than `default` for air-gapped environments" ([docs/manifests-validation.md:411-437](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-validation.md)).
- **The catalog has one Kubernetes version: the latest.** v0.18.1's catalog is Kubernetes v1.37.3, Gateway API v1.7.0, Flux v2.10.1 and flux-operator v0.64.0 ([catalog/README.md:10-18](https://github.com/fluxcd/flux-schema/blob/main/catalog/README.md)). **There is no `--kubernetes-version` flag** ([cmd/flux-schema/validate.go@v0.18.1:106-139](https://github.com/fluxcd/flux-schema/blob/v0.18.1/cmd/flux-schema/validate.go)). That conflicts with ticket decision 5, which validates against the cluster's minor (1.31 today). See option 2.
- **Coverage of what this ResourceSet renders:** `apps/StatefulSet_v1`, `gateway.networking.k8s.io/Gateway_v1` and `TCPRoute_v1` are all present in `catalog/latest` (from the repo tree listing), as is `image.toolkit.fluxcd.io` ([catalog/README.md:24-31](https://github.com/fluxcd/flux-schema/blob/main/catalog/README.md)). The datreeio checkout covers nothing that this doesn't.
- **CEL:** `x-kubernetes-validations` rules from the schemas are evaluated by default ([manifests-validation.md:337-349](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-validation.md)). kubeconform doesn't do this.
- **Flux variables:** `--envsubst-file` applies Flux `postBuild.substitute` rules ([manifests-validation.md:51-69](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-validation.md)). `flux schema build DIR --envsubst-file .env` renders the kustomize directory with substitution and prints what Flux would apply ([docs/manifests-build.md](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-build.md)). That could replace `kubectl kustomize | tests/site/subst.py` in `tests/pod.sh:52-56`. **Unverified:** whether its output is byte-for-byte what `subst.py` gives on this repo's empty-value and quote edge cases (`roster.yaml` header).
- **CI reports:** `-o junit` and `-d DIR` write JUnit XML that GitLab can show on the MR ([manifests-validation.md:72-91, 215](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-validation.md)).

**What the job would look like.** This is a sketch, not tested.

```yaml
render:
  image:
    name: ${HARBOR_HOST}/${HARBOR_PROJECT}/<path>/flux-operator-cli:v0.65.0@sha256:…
    entrypoint: [""]
  script:
    - flux schema build manifests/devcontainer --envsubst-file tests/site/facts.env > built.yaml
    - flux-operator build rset -f <resourceset from built.yaml> --inputs-from-provider <roster from built.yaml> > out.yaml
    - flux schema validate out.yaml --schema-location /catalog/latest -o junit -d reports
  artifacts: { paths: [out.yaml, …], reports: { junit: reports/*.xml } }
policy:
  needs: [render]
  image: python:3.12.8-slim-bookworm      # the image the checks job already uses (.gitlab-ci.yml:58)
  script: [pip install pyyaml==6.0.2, python3 tests/cluster_policy.py …, python3 tests/cluster_update.py …]
```

**Catches the mount-path example?** The Flux part doesn't. The `policy` job does, as today.

**Needs:** no cluster, no network at run time. **Harbor:** one image, `flux-operator-cli`. In the Gitops repo that means a new `artifacts:` entry in `bootstrap/mirror/bootstrap.yaml` next to `flux-operator-bootstrap` (`bootstrap.yaml:22-29`). `flux operator distro mirror` mirrors controller images and optionally the operator image and chart, but not the CLI image ([README.md, `distro mirror` section](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/README.md)). **Credentials:** the Harbor pull credential only.

**Unverified, and worth a trial run before committing to it:**
- The image is distroless and has BusyBox at `/busybox`, not `bash` or `/bin/sh`, so the job script must be POSIX `sh`. `tests/cluster.sh` is bash. I didn't check whether GitLab's Docker executor finds `/busybox/sh`. GitLab's own docs use kaniko `:debug` images, which have the same layout, so it probably works.
- The image runs as `nonroot` (uid 65532). I didn't check whether it can write the GitLab build directory.
- I also didn't check that GitHub Actions `container:` works with this image. On GitHub, the documented route is `fluxcd/flux2/action` with `plugins: schema` ([flux-schema README:116-148](https://github.com/fluxcd/flux-schema/blob/main/README.md)), plus `flux plugin install operator`.

## 2. Option 1 with a catalog pinned to the cluster's Kubernetes minor

`flux schema extract k8s --version X.Y.Z -d DIR` fetches that release's swagger from `github.com/kubernetes/kubernetes` and writes one schema per kind. `kubectl get --raw /openapi/v2 | flux schema extract k8s -d DIR` does the same from a live cluster. `kubectl get crds -o yaml | flux schema extract crd -d DIR` does it for CRDs ([docs/custom-schema-catalog.md:87, 104-135](https://github.com/fluxcd/flux-schema/blob/main/docs/custom-schema-catalog.md)). Locations are tried in order and the first match wins, so you'd pass `-s ./catalog-1.31 -s /catalog/latest` ([manifests-validation.md:93-130](https://github.com/fluxcd/flux-schema/blob/main/docs/manifests-validation.md)).

This keeps decision 5 ("schemas match the clusters") without yannh/kubernetes-json-schema or datreeio/CRDs-catalog. You'd commit the generated directory, or regenerate it on the Connected Side. Taking it from the Management Cluster's `/openapi/v2` and CRDs gives schemas that match exactly what that cluster serves. **Catches the example?** No, same as 1. **Pins:** `KUBE_VERSION`, plus the committed catalog.

## 3. GitLab commit status from the live Kustomization (post-merge)

The notification-controller (Flux's component that sends events out) posts commit statuses for the `gitlab` Provider type. The token needs the `api` scope. On v4-API GitLab, the address uses the numeric project ID ([notification-controller docs/spec/v1beta3/providers.md:116-127, 2004-2009, 2072-2084](https://github.com/fluxcd/notification-controller/blob/main/docs/spec/v1beta3/providers.md)). Statuses go only to commit-status providers for events that carry a commit, are status updates, or are errors ([internal/server/event_handlers.go:412-420](https://github.com/fluxcd/notification-controller/blob/main/internal/server/event_handlers.go)). The revision comes from event metadata `commit`, then `originRevision`, then `revision` ([fluxcd/pkg apis/event/v1/event.go:105-117](https://github.com/fluxcd/pkg/blob/main/apis/event/v1/event.go)).

The Gitops repo already has a `gitlab` Provider and Alert, but they point at the Gitops project (`${GIT_REPO_URL}`) (`D:\Docker\Gitops\shared\notifications\gitlab\provider.yaml:1-11`, `alert.yaml:1-29`). On branch `feat/management-devcontainer`, the Management Cluster syncs `./manifests/devcontainer` from `main` with `wait: true` (`D:\Docker\Gitops\clusters\management\devcontainer\sync.yaml:14-30`, `sources.yaml:7-17`). A second Provider for the k8scontainer project and an Alert on `Kustomization/devcontainer` would mark each merged commit green or red.

**This is after merge.** It's useful feedback but not a gate. It catches apply failures and health-check failures. **The mount path:** no. **Needs:** the live Management Cluster reaching internal GitLab, and a GitLab token (`api` scope) as a SOPS Secret. Nothing to mirror.

## 4. Server-side dry-run against a cluster

- The flux-operator CLI's own help shows `flux-operator build resourceset -f my-resourceset.yaml | kubectl diff --server-side --field-manager=flux-operator -f -` ([build_resourceset.go@v0.65.0:44-46](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/build_resourceset.go)). `kubectl apply --dry-run=server` works the same way. It sends the **rendered objects** to the real API server, so real CRD versions, CEL rules and admission all apply.
- **`flux diff kustomization` doesn't help with the generated objects.** It "does a build, then it performs a server-side dry-run and prints the diff" ([flux2 cmd/flux/diff_kustomization.go:32-36](https://github.com/fluxcd/flux2/blob/main/cmd/flux/diff_kustomization.go)). Its flags are `--path`, `--kustomization-file`, `--ignore-paths`, `--progress-bar`, `--strict-substitute`, `-r/--recursive`, `--local-sources`, `--in-memory-build` and `--ignore-not-found` (`:72-82`). It builds `manifests/devcontainer`, which contains the **ResourceSet object**, and dry-runs that. The API server checks the ResourceSet against its CRD. `resourcesTemplate` is just a string there ([ResourceSet CRD@v0.65.0, `resourcesTemplate` type string](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/config/crd/bases/fluxcd.controlplane.io_resourcesets.yaml)). The template's output is never rendered or checked.
- `flux build kustomization … --dry-run` builds offline, but "variable substitutions from Secrets and ConfigMaps are skipped in dry-run mode" ([build_kustomization.go:42-54](https://github.com/fluxcd/flux2/blob/main/cmd/flux/build_kustomization.go)). It doesn't render ResourceSets either.
- **There is no `flux-operator diff resourceset`.** The only `diff` subcommand in v0.65.0 is `diff yaml <source> <target>`: a JSON patch between two files, with metadata and status ignored ([diff.go, diff_yaml.go@v0.65.0:23-60](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/diff_yaml.go); the CLI source directory has no other `diff_*.go`).

**Which cluster:** the Management Cluster is the only one that runs the devcontainer (Gitops `feat/management-devcontainer`). **Risks:** the runner needs network to the cluster API, plus a kubeconfig whose RBAC allows create/patch in `devcontainer`. I believe dry-run requests are authorized like real ones, but I didn't check a source for this. That credential would sit in CI variables. Pod Security only *enforces* on Pods, so a StatefulSet gets warnings, not a rejection. That's from Kubernetes Pod Security Admission behaviour, **unverified here**. **The mount path:** no, unless the cluster has an admission policy for it. The Management Cluster runs no Kyverno (`tests/cluster-live.sh:3-4`).

## 5. ResourceSetInputProvider GitLab MR preview environments

**Input types.** `GitLabMergeRequest` (open MRs), `GitLabBranch`, `GitLabTag` and `GitLabEnvironment` ([docs/api/v1/resourcesetinputprovider.md, "Type"](https://raw.githubusercontent.com/controlplaneio-fluxcd/flux-operator/refs/heads/main/docs/api/v1/resourcesetinputprovider.md)). Each open MR exports `id` (the MR number), `sha`, `branch`, `author` and `title`.

**Filters.** `labels`, `includeBranch`/`excludeBranch`, and `limit` (default 100). `skip.labels` pauses updates, and a leading `!` skips when a label is *absent*, for example `!test-build-push/passed` (same doc, "Filter", "Skip").

**Intervals.** The `fluxcd.controlplane.io/reconcileEvery` annotation sets the polling interval (default `10m`). `reconcileTimeout` defaults to `2m`. `spec.schedule` adds cron windows (same doc, "Reconciliation configuration", "Schedule"). An optional `Receiver` of type `gitlab` can trigger the RSIP straight away from a GitLab webhook ([guide rset-gitlab-merge-requests.md:100-119](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/docs/guides/resourcesets/rset-gitlab-merge-requests.md)).

**Auth.** `secretRef` with `username`/`password`, where the password is a token that can list MRs and branches. `certSecretRef` takes a private CA (same doc, "Authentication configuration").

**How a preview deploys.** A ResourceSet ranges over the RSIP and generates, per MR, a `GitRepository` pinned to `ref.commit: << inputs.sha >>` and a HelmRelease or Kustomization from it ([guide:121-179](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/docs/guides/resourcesets/rset-gitlab-merge-requests.md)).

**Cleanup.** When the MR closes, its inputs disappear and ResourceSet garbage collection deletes everything generated for it ([guide:25](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/docs/guides/resourcesets/rset-gitlab-merge-requests.md); [ResourceSet "Garbage collection"](https://raw.githubusercontent.com/controlplaneio-fluxcd/flux-operator/refs/heads/main/docs/api/v1/resourceset.md)). A StatefulSet's PVCs aren't in the inventory, so they would be left behind. This repo already relies on that for production (`resourceset.yaml:11-12`).

**Results back on the MR.** Add the annotations `event.toolkit.fluxcd.io/change_request: << inputs.id >>` and `event.toolkit.fluxcd.io/commit: << inputs.sha >>` on the generated Flux object. Then a `gitlab` Provider posts a commit status, and a `gitlabmergerequestcomment` Provider posts one comment per object that gets updated in place ([guide:155-161, 247-315](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/docs/guides/resourcesets/rset-gitlab-merge-requests.md); [providers.md:129-137, 2276-2282, 2407-2445](https://github.com/fluxcd/notification-controller/blob/main/docs/spec/v1beta3/providers.md)). **Unverified:** whether GitLab's "Pipelines must succeed" merge check counts an external commit status, which is what would make this a real gate.

**Which cluster: the Management Cluster.** It's the only one with the devcontainer's dependencies: Istio, Gateway API CRDs, the Harbor pull secret and the image automation. It also reaches the internal GitLab, which it already syncs from. **What's risky:**
- **Previews collide with production.** The template hard-codes `namespace: devcontainer` on every generated object (`resourceset.yaml:37, 75, 87, 103, 118, 136`). It also generates one shared `Gateway devcontainer`, which can pin the LoadBalancer IP. A per-MR ResourceSet would try to own production's objects. It would need a namespace input and a separate Gateway, or no Gateway, for previews. That's a manifest redesign.
- **Real cost per MR.** Every admin in the MR's Roster gets a real Pod and a 20Gi PVC (`resourceset.yaml:211-222`), and the PVCs stay behind.
- **MR content runs on the Management Cluster.** Anyone who can push to a labelled MR can make the operator apply objects. The guide limits this with a namespace-scoped ServiceAccount and a label that a reviewer applies ([guide:17-19, 33-64](https://github.com/controlplaneio-fluxcd/flux-operator/blob/main/docs/guides/resourcesets/rset-gitlab-merge-requests.md)).
- **Slow feedback.** Up to `reconcileEvery` (10m by default) unless GitLab can call a Receiver on the cluster, which needs an inbound route from GitLab.
- **Credentials:** a GitLab token in the cluster (read MRs for the RSIP, `api` scope for status and comments).

**Catches the mount-path example?** **No.** The Pod renders, applies, starts and passes `devc-ready`. Only a restart shows the data loss, and that's what `tests/cluster-live.sh` checks on kind. It does catch template errors, apply errors and Pods that never become Ready.

## 6. Flux Operator validation of the ResourceSet itself

The CRD's CEL rules are **structural only**. Examples: "at least one of resources or resourcesTemplate", "steps is mutually exclusive with resources and resourcesTemplate", "step names must be unique", and "ready must be set when readyExpr is set" ([fluxcd.controlplane.io_resourcesets.yaml@v0.65.0:111-112, 240-242, 309-327](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/config/crd/bases/fluxcd.controlplane.io_resourcesets.yaml)). The RSIP CRD checks things like "spec.url must be empty when spec.type is 'Static'" ([…resourcesetinputproviders.yaml@v0.65.0:375-377](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/config/crd/bases/fluxcd.controlplane.io_resourcesetinputproviders.yaml)). Nothing validates template output or input values when the ResourceSet is admitted.

At reconcile time, a template failure sets `Stalled` with reason `BuildFailed`. Invalid generated objects set `Ready=False` with reason `ReconciliationFailed`, and `spec.wait` adds `HealthCheckFailed` ([ResourceSet "Failed"/"Stalled", "Health check configuration"](https://raw.githubusercontent.com/controlplaneio-fluxcd/flux-operator/refs/heads/main/docs/api/v1/resourceset.md)). That only happens on a live cluster, so on the Management Cluster it's after merge. Option 3 is how you'd surface it.

## 7. How the Gitops repo validates today

**`origin/main`** (`git show origin/main:.gitlab-ci.yml`):
- Lines 45-52: the `validate` stage runs on MRs and on default-branch pushes without `CLUSTER`.
- Lines 54-63: `validate-tofu` runs `tofu fmt -check`, `init -backend=false` and `validate` in `ghcr.io/opentofu/opentofu:1.13.9`.
- Lines 66-89: `validate-manifests`, `validate-secrets` and `validate-names` run `scripts/validate-*` in `alpine/k8s:1.37.2@sha256:7a82…`. The image is described as "Ships python3, PyYAML and kubectl".
- `scripts/validate-manifests`: Python that checks every YAML file is listed in a `kustomization.yaml`, then runs **`kubectl kustomize` on every root** (`:77-99`). `validate-secrets` checks every Secret has a `sops:` block and matches `.sops.yaml`. `validate-names` checks lowercase names, `.yaml`, and one document per file.
- `.github/workflows/validate.yaml:13-25` runs the same three scripts in the same `alpine/k8s` image.
- The `verify` stage (`verify-flux`, `smoke-test`) runs after a bootstrap apply, against a live cluster: `kubectl wait fluxinstance` and Kustomizations, then `curl` per app.

**Checked-out branch `feat/management-devcontainer`** (`D:\Docker\Gitops\.gitlab-ci.yml:61-71`): an older inline `validate-manifests` that runs `kubectl kustomize` on four clusters and three `shared/` directories in `$TOFU_CI_IMAGE` ("CI image with tofu, kubectl, curl, and provider mirror", line 8).

**What it doesn't run:** no kubeconform, no `flux build`, no `flux-operator build resourceset`, no `flux schema validate`. So its own ResourceSets (`shared/resourcesets/*.yaml`) are never rendered in CI. Its job images come straight from public registries (`ghcr.io`, Docker Hub `alpine/k8s`), not from Harbor. The local `.agents/skills/gitops-repo-audit/scripts/validate.sh` is vendored from flux-schema's action and uses flux-schema (`:3-4, 37-39`), but no CI job calls it.

**Mirroring:** `bootstrap/mirror/mirror.sh:49-50, 59-62` runs `flux operator distro mirror … --variant upstream-alpine` and `flux mirror sync` on `bootstrap.yaml`/`platform.yaml`. So Gitops already relies on the flux-operator and flux-mirror plugins. A `flux-operator-cli` entry there fits its pattern (`bootstrap.yaml:22-29`, the destination is `${HARBOR_HOST}/${HARBOR_PROJECT}/flux/<name>`).

Takeaway: the Gitops convention is "kustomize renders + Python checks for local rules". This repo's `cluster_policy.py` follows the same convention. Adding flux-schema would put both repos ahead of where Gitops is today, not behind it.

## 8. Other Flux-native pieces checked

- **flux-operator MCP `diff_kubernetes_manifest`:** read-only, marked `inCluster: true`. It diffs YAML against the cluster, optionally with an owning Kustomization, HelmRelease or ResourceSet ([cmd/mcp/toolbox/diff_manifest.go@v0.65.0:18-41](https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/mcp/toolbox/diff_manifest.go)). It's for agents with cluster access, not CI.
- **Flux schema catalog MCP / gitops-skills audit:** both use flux-schema, which option 1 already covers. The ecosystem catalog (`schemas.fluxoperator.dev`) is internet-only.
- **OCI delivery (`flux push artifact`, `flux build artifact`, `flux diff artifact`):** the commands exist in flux2 (`cmd/flux/push_artifact.go`, `build_artifact.go`, `diff_artifact.go`). `diff artifact` "computes the diff between the remote OCI artifact and a local directory or file". I found no validation step in them. They would change how manifests ship, not how renders are checked.

## Open questions for the grilling

1. **Do the Python policy checks stay?** Nothing Flux-native catches "the six mount paths". The options are: keep `cluster_policy.py` in a plain Python job; move such rules into a Kubernetes ValidatingAdmissionPolicy on the Management Cluster (enforced at apply time and checkable by option 4's dry-run; not researched here); or accept that CI only catches schema errors.
2. **Does schema validation have to match the cluster's minor (decision 5)?** If "latest" is good enough, option 1 needs one pin. If not, option 2 adds a generated catalog. Then who regenerates it, from what (`--version` from GitHub on the Connected Side, or the Management Cluster's `/openapi/v2`), and is it committed?
3. **Is one Harbor image acceptable as the job image without a Dockerfile in this repo?** The image is distroless BusyBox, runs as nonroot and has no bash or Python. Does `tests/cluster.sh` get split into a POSIX `sh` render step and a Python check step, and is a trial on the work runner the first step?
4. **Where does the render output go?** Choices: a GitLab artifact handed from the `render` job to a `policy` job, or the `checks` job gaining `needs: [render]`.
5. **Should the Management Cluster report back on k8scontainer commits (option 3)?** That's a Gitops change on its own branch, plus a GitLab `api` token for this project as a SOPS Secret.
6. **Is pre-merge feedback from a live cluster worth it at all (options 4 and 5)?** If yes: which cluster (Management, or a dedicated preview cluster), who owns the credential, and does the ResourceSet get a namespace input so previews can't touch production?
7. **Who mirrors `flux-operator-cli` into Harbor, and under which path?** Gitops uses `${HARBOR_PROJECT}/flux/<name>`. Your harbor-images ticket says `<upstream path>`. Pick one.
8. **The GitHub mirror (`checks.yml`):** use the same image as a `container:`, or the documented `fluxcd/flux2/action` + `plugins: schema`, which downloads from the internet and is fine on GitHub?
