#!/usr/bin/env bash
# Cluster seam: renders the ResourceSet from the sample Rosters (tests/rosters:
# 1 admin, 2 admins with a resource override, 2 minus one, none) and the
# committed one, checks the output, then starts the Standard Image as the Pod
# runs it.
#
#   tests/cluster.sh
#
# Needs Docker and python3 with PyYAML. The render and policy halves are the
# pipeline's render and policy jobs: tests/render.sh in the image the render
# job names, with no network (tests/pod.sh's render), then tests/policy.sh on
# its output. Then, if the Standard Image is present locally (DEVC_IMAGE,
# default devc-standard:test), it starts it as the Pod runs it (tests/pod.sh)
# and checks sshd, persistence, the host key and the trust store.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
image=${DEVC_IMAGE:-devc-standard:test}
failed=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

# shellcheck source=pod.sh
source "$repo/tests/pod.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"; pod_cleanup' EXIT

if render "$pod_rendered"; then ok "tests/render.sh: every Roster renders and matches the schemas"
else bad "tests/render.sh: every Roster renders and matches the schemas"; fi
bash "$repo/tests/policy.sh" "$pod_rendered" || failed=1
if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "skip image behaviour: $image not present locally"
    exit $failed
fi

# Behaviour of the image as the Pod runs it (tests/pod.sh: the rendered
# StatefulSet's mounts, security context, Site Config and readiness probe).
# The key list holds the test's own RSA key (like a PIV card's) in place of
# the Roster's placeholder, whose private half is gone.
pod_image=$image
mkdir "$work/ssh"
docker run --rm --network none --entrypoint sh "$image" -c \
    'd=$(mktemp -d) && ssh-keygen -q -t rsa -b 2048 -N "" -C test-smartcard -f "$d/id_rsa" && tar -C "$d" -cf - id_rsa id_rsa.pub' \
    | tar -C "$work/ssh" -xf -
if pod_start "$work/ssh/id_rsa.pub"; then
    ok "the Pod starts and passes its readiness probe under the Pod's security context"
else
    bad "the Pod starts and passes its readiness probe under the Pod's security context"; exit 1
fi
hostkey() { pod_exec sh -c 'ssh-keyscan -p "$1" 127.0.0.1 2>/dev/null | ssh-keygen -lf - | cut -d" " -f2' _ "$pod_port"; }

if pod_exec bash -c 'want=$(openssl x509 -in /etc/devcontainer/site/ca/site-ca.crt -noout -subject)
    openssl crl2pkcs7 -nocrl -certfile /etc/ssl/certs/ca-certificates.crt | openssl pkcs7 -print_certs -noout | grep -qF "${want#subject=}"' >/dev/null 2>&1; then
    ok "Site Config certificate authorities are trusted in the Pod"
else bad "Site Config certificate authorities are trusted in the Pod"; fi

if [[ $(pod_ssh "$work/ssh/id_rsa" 'echo hello' 2>/dev/null) == hello ]]; then ok "an RSA smartcard-style key logs in and opens a shell"
else bad "an RSA smartcard-style key logs in and opens a shell"; fi
pod_exec sh -c 'ssh-keygen -q -t rsa -b 2048 -N "" -f /tmp/other && ssh -i /tmp/other -p "$1" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$(id -un)@127.0.0.1" true' _ "$pod_port" >/dev/null 2>&1 \
    && bad "a key not on the list is refused" || ok "a key not on the list is refused"

# The Roster's key changes under a running Pod: no restart, so the container is
# the same one, and the old key stops working.
docker run --rm --network none --entrypoint sh "$image" -c \
    'd=$(mktemp -d) && ssh-keygen -q -t rsa -b 2048 -N "" -C new-smartcard -f "$d/id_new" && tar -C "$d" -cf - id_new id_new.pub' \
    | tar -C "$work/ssh" -xf -
running=$pod_cid
pod_set_keys "$work/ssh/id_new.pub"
if [[ $(pod_ssh "$work/ssh/id_new" 'echo hello' 2>/dev/null) == hello && $pod_cid == "$running" ]]; then
    ok "a new key in the Roster logs in without a Pod restart"
else bad "a new key in the Roster logs in without a Pod restart"; fi
if [[ $(pod_ssh "$work/ssh/id_rsa" true 2>&1) == *"Permission denied"* ]]; then
    ok "the key it replaced is refused without a Pod restart"
else bad "the key it replaced is refused without a Pod restart"; fi

pod_exec bash -c 'echo kept >~/workspace/note; echo tool >~/.local/tool; echo off >~/stray'
before=$(hostkey)
if pod_restart; then ok "the Pod passes its readiness probe again after a restart"
else bad "the Pod passes its readiness probe again after a restart"; exit 1; fi
if [[ $(pod_exec bash -c 'cat ~/workspace/note ~/.local/tool' 2>/dev/null) == $'kept\ntool' ]]; then
    ok "content written at the volume paths survives a restart"
else bad "content written at the volume paths survives a restart"; fi
if pod_exec bash -c 'test ! -e ~/stray' >/dev/null 2>&1; then
    ok "the rest of the home directory is not kept"
else bad "the rest of the home directory is not kept"; fi
after=$(hostkey)
if [[ -n $before && $before == "$after" ]]; then ok "the host key is the same after a Pod restart ($before)"
else bad "the host key is the same after a Pod restart (before=$before after=$after)"; fi

exit $failed
