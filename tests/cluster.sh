#!/usr/bin/env bash
# Cluster seam: validates the manifests under manifests/devcontainer and what
# the ResourceSet generates from sample Rosters (tests/rosters: 1 admin, 2
# admins with a resource override, and 2 minus one).
#
#   tests/cluster.sh
#
# Needs kubectl (for `kustomize`), the flux-operator CLI (renders the
# ResourceSet with the real templating engine), Docker and python3 with PyYAML. First run
# needs network (pulls kubeconform, which fetches the Kubernetes schemas).
# Steps: render with kustomize; validate against the Kubernetes schemas with
# kubeconform; check the Pod Security `restricted` fields and the ticket's
# behaviours (tests/cluster_policy.py); then, if the Standard Image is present
# locally (DEVC_IMAGE, default devc-standard:test), start it as the Pod runs
# it (tests/pod.sh) and check sshd, persistence, the host key and the trust store.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
kube_version=${KUBE_VERSION:-1.31.0}
image=${DEVC_IMAGE:-devc-standard:test}
failed=0
py=python3; python3 -c "" >/dev/null 2>&1 || py=python
native() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

# shellcheck source=pod.sh
source "$repo/tests/pod.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"; pod_cleanup' EXIT

if ! command -v flux-operator >/dev/null; then
    bad "flux-operator CLI is on PATH (renders the ResourceSet; see https://fluxoperator.dev/docs/cli/)"; exit 1
fi

# The committed Roster is a sample too.
for roster in "$repo/tests/rosters/one.yaml" "$repo/tests/rosters/two.yaml" \
              "$repo/tests/rosters/two-minus-alice.yaml" "$repo/tests/rosters/none.yaml" \
              "$repo/manifests/devcontainer/roster.yaml"; do
    label=${roster#"$repo/"}
    out=$work/$(basename "$roster")
    echo "== $label"
    if render "$roster" "$out"; then ok "$label: kustomize and the ResourceSet render"
    else bad "$label: kustomize and the ResourceSet render"; continue; fi

    # Gateway API kinds come from the CRDs catalog (also fetched over the network).
    if docker run --rm -i ghcr.io/yannh/kubeconform:latest-alpine -strict -summary \
            -kubernetes-version "$kube_version" -schema-location default \
            -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
            - <"$out"; then
        ok "$label: kubeconform: output matches the Kubernetes $kube_version and Gateway API schemas"
    else
        bad "$label: kubeconform"
    fi
    "$py" -I "$(native "$repo/tests/cluster_policy.py")" "$(native "$work/roster-$(basename "$roster")")" <"$out" || failed=1
done

# Removing an entry removes that admin's Pod, route and everything else named for them.
if grep -q 'alice' "$work/two-minus-alice.yaml" || ! grep -q 'alice' "$work/two.yaml"; then
    bad "removing alice from the Roster drops every object and listener generated for her"
else ok "removing alice from the Roster drops every object and listener generated for her"; fi

# Image update flow: the marker and policy, and that a new tag (or a pinned
# earlier one) changes only the Pod template image.
if render "$repo/tests/rosters/one-older-tag.yaml" "$work/one-older-tag.yaml"; then
    # The marker is a comment, so the update check reads the Roster's text.
    subst <"$repo/manifests/devcontainer/roster.yaml" >"$work/roster-text.yaml"
    "$py" -I "$(native "$repo/tests/cluster_update.py")" "$(native "$work/roster-text.yaml")" \
        "$(native "$work/one-older-tag.yaml")" "$(native "$work/one.yaml")" || failed=1
else bad "one-older-tag.yaml renders"; fi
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
