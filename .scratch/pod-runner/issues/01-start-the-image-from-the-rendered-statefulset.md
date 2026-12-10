# 01: Start the Standard Image from the rendered StatefulSet, in one place

**What to build:** `tests/pod.sh`, a sourced library that starts the Standard Image the way the Devcontainer Pod runs it, reading the Pod's settings from the StatefulSet the ResourceSet renders instead of from a hand-written copy. `tests/cluster.sh` and `tests/secrets-klogin.sh` both use it. Today each hand-builds its own `docker run`, and the copies have drifted from the ResourceSet and from each other: `secrets-klogin.sh` mounts four of the six State Directory paths on four volumes, and neither copy waits with `devc-ready`, the Pod's readiness probe. A test can pass while the Pod it stands in for would behave differently.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] `render ROSTER OUT` moves from `tests/cluster.sh` into `tests/pod.sh` unchanged in behaviour; `cluster.sh` calls it from there
- [x] The library reads from the rendered StatefulSet, with a Python (PyYAML) step: each `volumeMounts` entry and its `subPath`, `runAsUser`/`runAsGroup`, dropped capabilities, `allowPrivilegeEscalation`, and the readiness probe's command. No mount path, uid or port is typed in `tests/pod.sh`
- [x] The State Directory is one Docker volume mounted at each `subPath` (`volume-subpath`), owned by the `fsGroup` as the kubelet leaves it; Site Config files come from the rendered `site-config` ConfigMap
- [x] `pod_start KEYFILE [SITE_ENV]` starts the container with `--network none`, the test's key list in place of the Roster's placeholder, and SITE_ENV (when given) in place of the rendered `site.env`; it returns once the rendered readiness probe (`devc-ready 2222`) passes under `docker exec`, and fails with the container's log otherwise
- [x] `pod_restart` starts a new container on the same volume; `pod_ssh KEY CMD...` runs CMD over ssh from inside the container as the admin; `pod_exec CMD...` runs CMD without ssh. The container and volume are removed when the test exits
- [x] `tests/cluster.sh`'s persistence, trust-store, sshd login, unlisted-key and host-key-after-restart cases run through the library; its own `paths=(...)`, `pod`, `start_sshd`, `client` and `hostkey` are gone
- [x] `tests/secrets-klogin.sh` runs through the library: its own `start_pod`, four volumes and chown step are gone; its `KLOGIN_*` values reach the Pod as the SITE_ENV argument; the kubectl stub is copied into `~/.local/bin` on the volume before start, as an admin installs a tool, not mounted. Its cases are otherwise unchanged and pass
- [x] `tests/image.sh` loses its sshd section (from "sshd service" to the restart case): `selftest.d/20-sshd.sh`, which `image.sh` already runs, covers the listed and unlisted key, other users, password, agent and TCP forwarding, and `devc-ready`; the host key surviving a restart is covered by `cluster.sh`. Its image cases stay
- [x] `tests/all.sh` builds the image once: it runs `secrets-klogin.sh` with `IMAGE=devc-standard:test`, after `image.sh`, and skips it when `image.sh` failed or when Docker, kubectl or the flux-operator CLI is missing. Run alone without `IMAGE`, `secrets-klogin.sh` still builds
- [x] Seen red: with one `volumeMounts` path changed in `manifests/devcontainer/resourceset.yaml`, the library mounts the new path with no edit to any test script
- [x] `tests/cluster-live.sh` is unchanged; `tests/all.sh` passes, and shellcheck at warning severity is clean on the changed scripts

## Comments

**From the architecture review (2026-12-10):** the four ways the harness started the Standard Image were `image.sh` `start_sshd`, `secrets-klogin.sh` `start_pod`, `cluster.sh` `pod`/`start_sshd`, and `cluster-live.sh` (the real Pod on kind, which copies nothing and stays). Decisions settled with the user:

- The Pod's settings come from the rendered StatefulSet, not from a hand-written list checked against it. The cost is that `secrets-klogin.sh` now needs kubectl and the flux-operator CLI; CI runs none of these Docker seams (only the self-test, under buildah), so only local runs are affected.
- A sourced bash library with a Python step for the YAML, beside `tests/lib.sh`.
- `--network none` with clients run inside the container, because the kubelet gives the Pod no network of the test's choosing and the `/dev/tcp` readiness loops go away.
- The replacement `site.env` is an argument and not new values in `tests/site/site.env`, because the kind lab renders that file and should keep empty `KLOGIN_*` values.
- No extra-mount option: the kubectl stub goes on the volume.

**Built (2026-12-10):**

- `tests/pod.sh` holds `render` and `subst` (moved from `cluster.sh`) and the Pod-runner. One inline Python step reads the rendered StatefulSet for `tests/rosters/one.yaml` and the ConfigMaps it mounts. The library's only typed names are the ConfigMap keys it replaces (`authorized_keys`, `site.env`) and the port name `ssh`. The admin's login name comes from `id -un` in the Pod.
- **Decision (cleanup):** the library does not set an EXIT trap, because both callers have their own. Each caller's trap calls `pod_cleanup`. `pod_port` is set by `pod_start` for the cases that run their own ssh client (the unlisted key, the host key scan, `drive`).
- The image's own entrypoint and command start the Pod (`devc-entrypoint devc-sshd`), with `--user` from `runAsUser:runAsGroup`, `--group-add` the fsGroup, `--cap-drop` for each dropped capability, and `no-new-privileges` from `allowPrivilegeEscalation: false`. Site Config and key-list files are bind-mounted read-only at their rendered `mountPath`.
- `cluster.sh` restarts the Pod once: content in the State Directory, the missing `~/stray` and the host key are all checked after that one restart. Its ssh client now runs inside the Pod (`--network none`), not in a second container on the Pod's network namespace.
- `secrets-klogin.sh` alone now builds `devc-standard:test`, not `devc-standard:secrets-test`, so `all.sh` builds once. The old `devc-standard:secrets-test` tag is left on this machine and can be removed.
- README's seam table and its "Values that must agree" row for port 2222 now name `cluster.sh`: the image started as the rendered Pod passes `devc-ready` on the rendered port only if `devc-sshd` listens there.
- Seen red: with `.local`'s `mountPath` moved to `/home/dev/.local-moved` in `resourceset.yaml`, the Docker Pod mounted the new path, and "content written at the volume paths survives a restart" failed (as did `cluster_policy.py`'s six-path check). Reverted.
- Run here: `tests/all.sh` passed every check it ran. That includes `image.sh` (7 cases, image rebuilt), `cluster.sh` and `secrets-klogin.sh` (22 cases) on that image. Skipped: `tests/lint.sh` shellcheck and hadolint (not installed) and `cluster-live.sh` (kind not up). shellcheck 0.10.0 at warning severity, run in Docker, is clean on `tests/*.sh`.
