# Pipeline checks use Flux's own tools, offline; the devcontainer's own rules stay ours

The pipeline checks the rendered ResourceSet before merge with the tools and images the Flux project publishes: the `flux-operator-cli` image renders with `flux-operator build rset`, substitutes with `flux envsubst`, and validates with `flux schema validate` against the catalog baked into the image. A third-party tool is used only where Flux has nothing equivalent, with a comment saying why. No Flux tool knows the devcontainer's own rules (the six State Directory mounts, uid 1000), so those stay as this repo's Python checks. The checks run offline, with no live cluster, so CI holds no cluster credential and a merge request can't touch the Management Cluster.

## Considered Options

- **A job image built here with kubeconform and community schemas pinned by commit** (the first attempt, branch `ci-render-checks`). It worked and could match the clusters' Kubernetes minor, but it meant a Dockerfile and five update-pins groups for tools Flux already publishes.
- **Server-side dry-run against the Management Cluster from CI.** Catches admission errors against the real CRDs, but puts a cluster credential with write access in CI variables.
- **Preview environments per merge request** (ResourceSetInputProvider `GitLabMergeRequest`). The most Flux-native, but they run on a live cluster, the ResourceSet hard-codes the Devcontainer Namespace so previews would collide with production, and the Pod still starts with a wrong mount path, so they miss the mistakes the policy checks catch.

## Consequences

- Schemas follow the image's catalog (the latest Kubernetes), not the clusters' minor version. A field that exists only in a newer Kubernetes passes CI and fails when Flux applies it.
- The image has busybox `sh` and no Python, so the render step and the policy checks are separate jobs.
