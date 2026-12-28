# 01: A Roster key change reaches a running Pod without a restart

**What to build:** mount the `authorized-keys` ConfigMap as a whole directory instead of a single `subPath` file. (Site Config was in the original idea and is left out; see Comments.) kubelet refreshes a directory mount in a running Pod; a `subPath` mount never updates. Today, removing an admin's key from the Roster doesn't lock them out until their Pod restarts, because `/etc/devc/authorized_keys` is a `subPath` file. sshd reads `AuthorizedKeysFile` at every login, so a directory mount makes the revocation take effect as soon as kubelet syncs (about a minute).

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] The key list is mounted read-only as a directory with no `subPath`; `tests/cluster_policy.py` checks it on every rendered Roster
- [x] In a running Pod, a replaced key logs in and the old one is refused, without a restart (`tests/cluster.sh`)
- [x] The admin guide says how to replace a key and how to cut someone off immediately
- [ ] The kubelet and Flux deliver the change to a running Pod on the real Management Cluster **[unverified]** (e2e section 3: a key change needs no restart). Proven on kind; see Comments

## Background

In-cluster-devcontainer 05 chose `subPath` mounts because `devc-ca-refresh` rejects symlinks, and a ConfigMap directory mount is made of them (`name -> ..data/name`). That ticket already named the way out: "the image should follow symlinks that resolve inside the mount."

An agent drafted this during in-cluster-devcontainer 13 and never merged it. The draft is in `../worktree-draft.patch`, taken on 2026-12-13 against b492ca9. Main has moved on since then, so use the patch as a reference, not as something to apply. It:

- makes `devc-ca-refresh` accept a symlink whose target resolves inside Site Config, and read `*.crt` from the mount's root instead of `ca/`;
- mounts `authorized-keys` at `/etc/devc/keys` and `site-config` at `/etc/devcontainer/site`, with `optional: true` on `site-config`;
- moves `devc-sshd`'s default key list to `/etc/devc/keys/authorized_keys`.

The patch also has an unrelated idea that isn't on main: `devc-sshd` passes the image's `ENV` to each session with `SetEnv` from `/usr/local/lib/devc/session.env`. Triage it separately if it's still wanted.

## Open questions, answered under Comments

- Site CAs still need a Pod restart to reach the trust store, because `devc-ca-refresh` runs at start. Is it enough that only keys update live?
- `tests/cluster_policy.py`, `tests/pod.sh` and the Pod Runner read the mounts from the rendered StatefulSet. They expect `subPath` files for Site Config.
- Is a minute of kubelet sync delay acceptable for a revocation, or does revocation also need to delete the Pod?

## Comments

**Built (2026-12-26):**

- **Decision (user): the key list only.** Site CAs still wait for a Pod restart, because `devc-ca-refresh` runs only at start; its symlink check and the Site Config mounts are unchanged.
- **Decision (user): about a minute of kubelet delay is acceptable.** Open sessions are not ended. The admin guide says to delete the Pod, after Flux has applied the change, when someone must be cut off immediately.
- **Decision: mounted over `/etc/devc`, not the draft's `/etc/devc/keys`.** The key list stays at `/etc/devc/authorized_keys`, so `devc-sshd` is unchanged and any Release works with the new manifest, including a rollback. The mount hides whatever the image puts in `/etc/devc`, which is nothing today.
- Existing Pods need one restart to get the new mount (`OnDelete`).
- Reloader was considered and rejected: `OnDelete` ignores its template change, and `RollingUpdate` would take restarts out of the admin's hands.
- `tests/pod.sh` gains whole-directory ConfigMap mounts, projected through a `..data` symlink as the kubelet does, and `pod_set_keys` to change the key list under a running Pod.
- Seen red: with the old `subPath` mount, the new check in `tests/cluster_policy.py` fails for every admin.
- **Not proven here:** no `dhi.io` login and no `ghcr.io` blobs in this environment, so `tests/cluster.sh` ran against a stand-in image (Ubuntu's sshd with this repo's `image/rootfs`), rendered with flux-operator 0.65.0 and kubectl but a substitute for `flux envsubst` and no schema validation. `tests/image.sh`, `tests/secrets-klogin.sh` and `tests/cluster-live.sh` were not run.

**Run on kind (2026-12-26),** on `main` at 4e2ff65 (after PR #25), in a cloud session. This replaces the "Not proven here" note above, except where it says otherwise below.

- **Old mount against new, side by side.** One Pod had the directory mount and one the old `subPath` mount, on Kubernetes 1.37.0. Both keys were changed at once with `kubectl apply`:

  | | Directory mount | `subPath` mount |
  |---|---|---|
  | New key accepted | after 64 s | still refused at 95 s |
  | Old key | refused | still accepted at 95 s |
  | Pod restarted | no | no |
  | Open session | stayed open | stayed open |

  Deleting the Pods then ended the open sessions, and only the new key logged in afterwards, as the admin guide says.
- **`tests/cluster-live.sh`, unmodified, passed all 26 checks** in about 3 minutes, with Flux 2.10, Istio 1.32.1 and the image automation. The key change went through Flux: new key accepted, old key refused, same Pod.
- **`tests/cluster.sh` passed** with the render job's own image, schema validation included.
- **Still not proven:** the real Standard Image, because there was no `dhi.io` login. Every run used the Ubuntu stand-in, so `tests/image.sh` and `tests/secrets-klogin.sh` haven't run on this change. The registry and Git server were throwaway containers (`registry:2`, Gitea), not Harbor and GitLab. The real Management Cluster is e2e section 3.
- **`tests/kind/up.sh` was run from an edited copy,** because of that sandbox and not the script: its images were mirrored beforehand, and kind needed `failCgroupV1: false` for the kubelet (cgroup v1) and `restrict_oom_score_adj = true` for containerd (no `CAP_SYS_RESOURCE`).

**Run on a Workstation (2026-12-27),** on `main` at 4e2ff65, with the real `dhi.io` base. This settles the "Still not proven: the real Standard Image" note above.

- **`tests/all.sh` passed** every seam it ran: `tests/image.sh`, `tests/release.sh`, `tests/cluster.sh`, `tests/secrets-klogin.sh` and the 24 Workstation Pester tests. It skipped shellcheck and hadolint (not installed there), which the pipeline runs.
- **`tests/cluster-live.sh` passed all 26 checks** on the local kind lab, with the real Standard Image from `tests/kind/up.sh`'s registry. The first run failed the two key checks, because its Pod was left over from before #25 and kept the `subPath` mount (`OnDelete`). After that Pod was recreated, every check passed. By hand, the ConfigMap had the new key about 20 s after the patch, and the running Pod's `/etc/devc/authorized_keys` about 60 s after that.
- Since 4e2ff65, `main` has changed only docs, the tracker, `docs/check.sh` and `tests/kind/up.sh` (the Gitops path), so these runs still stand.
- Left: the real Management Cluster (e2e section 3), and one restart of each existing Pod after the Release (now in `docs/admin-guide.md`).
