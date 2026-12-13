# 01: A Roster key change reaches a running Pod without a restart

**What to build:** mount the `authorized-keys` and `site-config` ConfigMaps as whole directories instead of single `subPath` files. kubelet refreshes a directory mount in a running Pod; a `subPath` mount never updates. Today, removing an admin's key from the Roster doesn't lock them out until their Pod restarts, because `/etc/devc/authorized_keys` is a `subPath` file. sshd reads `AuthorizedKeysFile` at every login, so a directory mount makes the revocation take effect as soon as kubelet syncs (about a minute).

**Blocked by:** None (can start immediately)

**Status:** needs-triage

## Background

In-cluster-devcontainer 05 chose `subPath` mounts because `devc-ca-refresh` rejects symlinks, and a ConfigMap directory mount is made of them (`name -> ..data/name`). That ticket already named the way out: "the image should follow symlinks that resolve inside the mount."

An agent drafted this during in-cluster-devcontainer 13 and never merged it. The draft is in `../worktree-draft.patch`, taken on 2026-12-13 against b492ca9. Main has moved on since then, so use the patch as a reference, not as something to apply. It:

- makes `devc-ca-refresh` accept a symlink whose target resolves inside Site Config, and read `*.crt` from the mount's root instead of `ca/`;
- mounts `authorized-keys` at `/etc/devc/keys` and `site-config` at `/etc/devcontainer/site`, with `optional: true` on `site-config`;
- moves `devc-sshd`'s default key list to `/etc/devc/keys/authorized_keys`.

The patch also has an unrelated idea that isn't on main: `devc-sshd` passes the image's `ENV` to each session with `SetEnv` from `/usr/local/lib/devc/session.env`. Triage it separately if it's still wanted.

## Open

- Site CAs still need a Pod restart to reach the trust store, because `devc-ca-refresh` runs at start. Is it enough that only keys update live?
- `tests/cluster_policy.py`, `tests/pod.sh` and the Pod Runner read the mounts from the rendered StatefulSet. They expect `subPath` files for Site Config.
- Is a minute of kubelet sync delay acceptable for a revocation, or does revocation also need to delete the Pod?

## Comments
