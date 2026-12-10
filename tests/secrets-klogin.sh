#!/usr/bin/env bash
# Secrets File and klogin seam: runs the Standard Image as the Pod runs it
# (tests/pod.sh: the rendered StatefulSet's State Directory mounts, security
# context and Site Config) and drives the helpers over ssh, from a client
# holding software keys in a local ssh-agent. The agent stands in for the
# smartcard agent Remote-SSH forwards; kubectl is a stub (kubectl-vsphere is
# not in the image), installed in ~/.local/bin as an admin installs a tool.
#
#   tests/secrets-klogin.sh            build, then run every case
#   IMAGE=tag tests/secrets-klogin.sh  skip the build and test an existing image
#
# Needs Docker, kubectl, the flux-operator CLI and python3 with PyYAML.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib.sh
source "$repo/tests/lib.sh"
# shellcheck source=pod.sh
source "$repo/tests/pod.sh"
image=${IMAGE:-}


if [[ -z $image ]]; then
    image=devc-standard:test
    docker build --tag "$image" "$repo/image" || { echo "secrets-klogin.sh: the build failed" >&2; exit 1; }
fi

tmp=$(mktemp -d)
trap 'pod_cleanup; rm -rf "$tmp"' EXIT

# --------------------------------------------------------------------- fixtures
# Key pairs made inside the image: "good" logs in over ssh; "card" is the RSA
# stand-in for the card's PIV Authentication key; "ed" is a non-RSA key.
docker run --rm --network none --entrypoint bash "$image" -c '
    d=$(mktemp -d)
    ssh-keygen -q -t ed25519 -N "" -f "$d/good"
    ssh-keygen -q -t rsa -b 2048 -N "" -f "$d/card"
    ssh-keygen -q -t ed25519 -N "" -f "$d/ed"
    tar -C "$d" -cf - good good.pub card card.pub ed ed.pub' | tar -C "$tmp" -xf -

# Site Config's site.env with the klogin settings a network would have; the
# test values in tests/site leave them empty.
cat >"$tmp/site.env" <<'EOF'
KLOGIN_SERVERS=sup.example.invalid
KLOGIN_NAMESPACES=team-a,team-b
KLOGIN_CLUSTERS=gc-1,gc-2
KLOGIN_INSECURE=1
EOF

# Stand-in for kubectl: `vsphere login` records its arguments, checks the
# password arrived only in KUBECTL_VSPHERE_PASSWORD, and writes a login to
# ~/.kube; `config` reads it back.
cat >"$tmp/kubectl" <<'EOF'
#!/bin/sh
case "$1 $2" in
    "vsphere login")
        echo "$*" >>"$HOME/.kube/calls"
        [ "$KUBECTL_VSPHERE_PASSWORD" = "s3cret pass" ] || { echo "stub kubectl: wrong password" >&2; exit 1; }
        [ -z "$VSPHERE_PASSWORD" ] || { echo "stub kubectl: VSPHERE_PASSWORD leaked" >&2; exit 1; }
        case "$*" in
            *--tanzu-kubernetes-cluster-name\ *) ctx=$(echo "$*" | sed 's/.*--tanzu-kubernetes-cluster-name \([^ ]*\).*/\1/') ;;
            *) ctx=supervisor ;;
        esac
        echo "$ctx" >"$HOME/.kube/current-context"
        echo "Logged in to $ctx" ;;
    "config current-context") cat "$HOME/.kube/current-context" ;;
    "config use-context") echo "$3" >"$HOME/.kube/current-context" ;;
    *) echo "stub kubectl: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/kubectl"

pod_image=$image
if ! pod_start "$tmp/good.pub" "$tmp/site.env"; then
    fail "the Pod starts with the State Directory and Site Config mounted"
    printf '%d case(s) failed\n' "${#failed[@]}"
    exit 1
fi
# The kubectl stub goes on the ~/.local volume, so it is still there after a restart.
pod_exec bash -c 'mkdir -p ~/.local/bin && cat >~/.local/bin/kubectl && chmod +x ~/.local/bin/kubectl' <"$tmp/kubectl"

sshopts="-i /tmp/good -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p $pod_port"
install_keys() {
    local k
    for k in good card ed card.pub ed.pub; do
        pod_exec bash -c "cat >/tmp/$k && chmod 600 /tmp/$k" <"$tmp/$k" || return 1
    done
}
install_keys

# drive FORWARD KEYS... : runs the script on stdin in a login shell in the Pod,
# over ssh from a client whose local agent holds KEYS (card, ed). FORWARD is
# yes (ssh -A, as Remote-SSH does with the smartcard agent) or no.
drive() {
    local fwd=-a
    [[ $1 == yes ]] && fwd=-A
    shift
    pod_exec bash -c '
        fwd=$1; shift
        eval "$(ssh-agent -s)" >/dev/null
        for k in "$@"; do ssh-add "/tmp/$k" 2>/dev/null; done
        ssh $fwd '"$sshopts"' dev@127.0.0.1 bash -l -s' drive "$fwd" "$@" 2>&1
}

fp=$(pod_exec ssh-keygen -lf /tmp/card.pub | awk '{print $2}')
edfp=$(pod_exec ssh-keygen -lf /tmp/ed.pub | awk '{print $2}')

# personal.env on the Personal Config volume names the unlock key.
drive no <<<"printf 'DEVC_UNLOCK_KEY=%s\n' '$fp' >~/.devc/personal/personal.env" >/dev/null

# ------------------------------------------------------------ Site Config in shells
out=$(drive no <<<'echo "ns=$KLOGIN_NAMESPACES srv=$KLOGIN_SERVERS"')
check "Site Config's site.env reaches a login shell's environment" [ "$out" = "ns=team-a,team-b srv=sup.example.invalid" ]

# Personal Config's bashrc, on its volume at ~/.devc/personal, runs in interactive shells.
drive no <<<"echo 'export DEVC_PERSONAL_PROBE=loaded' >~/.devc/personal/bashrc" >/dev/null
out=$(drive no <<<"bash -ic 'echo \$DEVC_PERSONAL_PROBE'")
check "Personal Config's bashrc is loaded from ~/.devc/personal" grep -qx loaded <<<"$out"

# ------------------------------------------------------- creating the Secrets File
out=$(drive yes ed <<<"secrets init; echo rc=\$?; test -e ~/.secrets/vault && echo exists")
check "init refuses when the card's key isn't in the agent" grep -q "isn't in the forwarded agent" <<<"$out"

out=$(drive yes ed <<<"DEVC_UNLOCK_KEY='$edfp' secrets init; test -e ~/.secrets/vault && echo CREATED")
check "init refuses a non-RSA (ed25519) key" grep -q "not RSA" <<<"$out"
check "a refused init leaves no Secrets File" bash -c '! grep -q CREATED <<<"$1"' _ "$out"

stub='mkdir -p /tmp/stub; printf "%s\n" "#!/bin/sh" "case \" \$* \" in *\" -Y sign \"*) head -c 32 /dev/urandom | base64 ;; *) exec /usr/bin/ssh-keygen \"\$@\" ;; esac" >/tmp/stub/ssh-keygen; chmod +x /tmp/stub/ssh-keygen'
out=$(drive yes card <<<"$stub; PATH=/tmp/stub:\$PATH secrets init; test -e ~/.secrets/vault && echo CREATED")
check "init refuses signatures that do not repeat" grep -q "signatures of the same challenge differ" <<<"$out"
check "a refused init leaves no Secrets File (non-repeating)" bash -c '! grep -q CREATED <<<"$1"' _ "$out"

out=$(drive no <<<"secrets init")
check "init says plainly when no agent is forwarded" grep -q "no forwarded SSH agent" <<<"$out"

out=$(drive yes card <<<"secrets init; head -n1 ~/.secrets/vault")
check "init succeeds with the RSA key and writes an ansible-vault file" grep -q '^\$ANSIBLE_VAULT' <<<"$out"

out=$(drive yes card <<<"secrets init")
check "init refuses to overwrite an existing Secrets File" grep -q "already exists" <<<"$out"

# Fill in the vCenter credentials with a scripted editor.
drive yes card >/dev/null <<'EOF'
printf '%s\n' '#!/bin/sh' "printf 'VSPHERE_USER: admin@vsphere.local\nVSPHERE_PASSWORD: s3cret pass\n' >\"\$1\"" >/tmp/ed.sh
chmod +x /tmp/ed.sh
EDITOR=/tmp/ed.sh secrets edit
EOF

# --------------------------------------------------------- unlocking the Secrets File
out=$(drive yes card <<<"with-secrets -k VSPHERE_USER printenv VSPHERE_USER")
check "the Secrets File unlocks with the agent forwarded" [ "$out" = "admin@vsphere.local" ]

out=$(drive no <<<"with-secrets -k VSPHERE_USER printenv VSPHERE_USER")
check "the Secrets File refuses without the agent, with a clear message" grep -q "no forwarded SSH agent" <<<"$out"
check "...and prints no secret" bash -c '! grep -q admin@ <<<"$1"' _ "$out"

out=$(drive yes ed <<<"with-secrets -k VSPHERE_USER printenv VSPHERE_USER")
check "the Secrets File refuses when the agent lacks the card's key" grep -q "isn't in the forwarded agent" <<<"$out"

# ---------------------------------------------------------------------- klogin
out=$(drive yes card <<<"klogin; kubectl config current-context")
check "klogin logs in to the Supervisor from Site Config's address" grep -qx supervisor <<<"$out"
calls=$(pod_exec cat /home/dev/.kube/calls)
check "...passing the Site Config server and its insecure setting" grep -q -- "vsphere login --server sup.example.invalid --vsphere-username admin@vsphere.local --insecure-skip-tls-verify" <<<"$calls"

out=$(drive yes card <<<"klogin team-a gc-1; kubectl config current-context")
check "klogin logs in to a Guest Cluster" grep -qx gc-1 <<<"$out"
calls=$(pod_exec cat /home/dev/.kube/calls)
check "...with its vSphere Namespace and cluster name" grep -q -- "--tanzu-kubernetes-cluster-namespace team-a --tanzu-kubernetes-cluster-name gc-1" <<<"$calls"

before=$(pod_exec bash -c 'wc -l </home/dev/.kube/calls')
out=$(drive no <<<"klogin team-a gc-1")
check "klogin without the agent says so" grep -q "no forwarded SSH agent" <<<"$out"
check "...and does not call kubectl" [ "$(pod_exec bash -c 'wc -l </home/dev/.kube/calls')" = "$before" ]

# --------------------------------------------------------------------- Pod restart
if pod_restart; then
    install_keys
    out=$(drive no <<<"kubectl config current-context")
    check "the cluster login survives a Pod restart" [ "$out" = gc-1 ]
    out=$(drive yes card <<<"with-secrets -k VSPHERE_USER printenv VSPHERE_USER")
    check "the Secrets File unlocks after a Pod restart" [ "$out" = "admin@vsphere.local" ]
else
    fail "the Pod restarts on the same State Directory"
fi

if ((${#failed[@]})); then
    printf '%d case(s) failed\n' "${#failed[@]}"
    exit 1
fi
echo "all cases passed"
