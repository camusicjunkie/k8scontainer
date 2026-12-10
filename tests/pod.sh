# shellcheck shell=bash
# The Devcontainer Pod in Docker, for the seams that test the Standard Image
# as the cluster runs it. Its settings are read from the StatefulSet the
# ResourceSet renders (tests/rosters/one.yaml), not typed here: the State
# Directory mounts as one volume at each subPath, the user and fsGroup, the
# dropped capabilities, the key list and Site Config files, the ssh port and
# the readiness probe. A change to the ResourceSet reaches every caller.
#
#   source tests/pod.sh; pod_image=TAG
#   render ROSTER OUT             what the cluster applies for ROSTER
#   pod_start KEYFILE [SITE_ENV]  start the Pod with KEYFILE as its key list in
#                                 place of the Roster's (and SITE_ENV as its
#                                 site.env); returns once its readiness probe
#                                 passes, and fails with its log otherwise
#   pod_restart                   a new container on the same State Directory
#   pod_exec CMD...               run CMD in the Pod as the admin, stdin passed
#   pod_ssh KEY CMD...            run CMD over ssh in the Pod, logging in with
#                                 the private KEY
#   pod_cleanup                   remove the container, volume and scratch files;
#                                 call it from the caller's EXIT trap
#
# After pod_start, pod_port is the Pod's ssh port. The Pod has no network, as
# the test chooses none for it; ssh clients run inside it, against loopback.
# Needs Docker, kubectl (for `kustomize`), the flux-operator CLI and python3
# with PyYAML.

pod_repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
pod_py=python3; python3 -c "" >/dev/null 2>&1 || pod_py=python
pod_dir=$(mktemp -d)
pod_vol=devc-pod-$$
pod_image=${pod_image:-devc-standard:test}
pod_cid='' pod_port='' pod_user='' pod_fsgroup='' pod_login=''
pod_args=() pod_subpaths=() pod_ready=()
export MSYS_NO_PATHCONV=1

pod_native() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }

# subst: the runtime facts substituted as Flux's postBuild does (strict), with
# the test values in tests/site.
subst() { "$pod_py" -I "$(pod_native "$pod_repo/tests/site/subst.py")"; }

# render ROSTER OUT: the Namespace (tests/kind/namespace.yaml, as the Gitops
# repository owns it) and the directory's objects (kustomize, then the runtime
# facts; the Roster and ResourceSet objects are what the cluster applies, so
# they are dropped from the output) followed by what the ResourceSet generates
# from that Roster, evaluated by the real flux-operator templating engine.
# The committed Roster is taken from that build, after substitution, because
# that is what Flux applies: kustomize drops quotes, so a value that
# substitutes to empty would reach the ResourceSet as null. The sample Rosters
# in tests/rosters are substituted as they are. The Roster as given to the
# ResourceSet is left beside OUT, as roster-<ROSTER's name>.
render() {
    local roster built=$pod_dir/built.yaml
    roster=$(dirname "$2")/roster-$(basename "$1")
    { cat "$pod_repo/tests/kind/namespace.yaml"; echo ---
      kubectl kustomize "$(pod_native "$pod_repo/manifests/devcontainer")" 2>"$pod_dir/err"; } | subst >"$built" || return 1
    if [[ $1 -ef $pod_repo/manifests/devcontainer/roster.yaml ]]; then
        "$pod_py" -I -c '
import sys, yaml
r = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "ResourceSetInputProvider"]
yaml.safe_dump(r[0], sys.stdout)' "$(pod_native "$built")" >"$roster" || return 1
    else
        subst <"$1" >"$roster" || return 1
    fi
    "$pod_py" -I -c '
import sys, yaml
docs = [d for d in yaml.safe_load_all(sys.stdin) if d and d["kind"] not in ("ResourceSet", "ResourceSetInputProvider")]
sys.stdout.write(yaml.safe_dump_all(docs))' <"$built" >"$2" || { cat "$pod_dir/err"; return 1; }
    echo --- >>"$2"
    # The CLI fails on an empty result; for an empty Roster that is the answer.
    flux-operator build resourceset -f "$(pod_native "$pod_repo/manifests/devcontainer/resourceset.yaml")" \
        --inputs-from-provider "$(pod_native "$roster")" >>"$2" 2>"$pod_dir/err" \
        || grep -q 'no objects were generated' "$pod_dir/err" || { cat "$pod_dir/err"; return 1; }
}

# pod_settings: the rendered Pod as lines of `what value...`, and the files its
# ConfigMap mounts project written to $pod_dir/files under their keys.
pod_settings() {
    "$pod_py" -I - "$(pod_native "$pod_dir/rendered.yaml")" "$(pod_native "$pod_dir/files")" <<'PY'
import base64, pathlib, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
files = pathlib.Path(sys.argv[2])
sts = next(d for d in docs if d["kind"] == "StatefulSet")
maps = {d["metadata"]["name"]: d for d in docs if d["kind"] == "ConfigMap"}
pod = sts["spec"]["template"]["spec"]
c = pod["containers"][0]
psc, csc = pod.get("securityContext", {}), c.get("securityContext", {})
claims = {t["metadata"]["name"] for t in sts["spec"].get("volumeClaimTemplates", [])}
volumes = {v["name"]: v for v in pod.get("volumes", [])}
print("user", f'{psc["runAsUser"]}:{psc["runAsGroup"]}')
print("fsgroup", psc["fsGroup"])
for cap in csc.get("capabilities", {}).get("drop", []):
    print("arg", f"--cap-drop={cap}")
if csc.get("allowPrivilegeEscalation") is False:
    print("arg", "--security-opt=no-new-privileges")
print("port", next(p["containerPort"] for p in c["ports"] if p.get("name") == "ssh"))
for a in c["readinessProbe"]["exec"]["command"]:
    print("ready", a)
for m in c["volumeMounts"]:
    if m["name"] in claims:
        print("subpath", m["subPath"], m["mountPath"])
        continue
    cm = maps[volumes[m["name"]]["configMap"]["name"]]
    key = m["subPath"]
    if key in cm.get("binaryData", {}):
        (files / key).write_bytes(base64.b64decode(cm["binaryData"][key]))
    else:
        (files / key).write_text(cm.get("data", {})[key], newline="")
    print("file", key, m["mountPath"])
PY
}

pod_start() { # pod_start KEYFILE [SITE_ENV]
    local what a b
    if [[ ! -s $pod_dir/rendered.yaml ]]; then
        render "$pod_repo/tests/rosters/one.yaml" "$pod_dir/rendered.yaml" || return 1
    fi
    mkdir -p "$pod_dir/files"
    pod_args=() pod_subpaths=() pod_ready=()
    while read -r what a b; do
        case $what in
            user) pod_user=$a ;;
            fsgroup) pod_fsgroup=$a; pod_args+=(--group-add "$a") ;;
            arg) pod_args+=("$a") ;;
            port) pod_port=$a ;;
            ready) pod_ready+=("$a") ;;
            subpath) pod_subpaths+=("$a")
                     pod_args+=(--mount "type=volume,src=$pod_vol,dst=$b,volume-subpath=$a") ;;
            file) pod_args+=(-v "$(pod_native "$pod_dir/files/$a"):$b:ro") ;;
        esac
    done < <(pod_settings | tr -d '\r')
    [[ -n $pod_user && -n $pod_port && ${#pod_ready[@]} -gt 0 && ${#pod_subpaths[@]} -gt 0 ]] \
        || { echo "pod.sh: the rendered StatefulSet could not be read" >&2; return 1; }
    [[ -e $pod_dir/files/authorized_keys ]] || { echo "pod.sh: the rendered Pod mounts no authorized_keys" >&2; return 1; }
    cp "$1" "$pod_dir/files/authorized_keys" || return 1
    if [[ -n ${2:-} ]]; then
        [[ -e $pod_dir/files/site.env ]] || { echo "pod.sh: the rendered Pod mounts no site.env" >&2; return 1; }
        cp "$2" "$pod_dir/files/site.env" || return 1
    fi
    # What the kubelet does for fsGroup and subPath: the directories exist, owned
    # by the admin and the fsGroup.
    docker volume create "$pod_vol" >/dev/null || return 1
    docker run --rm --network none --user 0 -v "$pod_vol:/state" --entrypoint sh "$pod_image" -c \
        'cd /state && mkdir -p "$@" && chown -R "$0" .' "${pod_user%%:*}:$pod_fsgroup" "${pod_subpaths[@]}" || return 1
    pod_run && pod_login=$(docker exec "$pod_cid" id -un)
}

# pod_run: a container from the image's own entrypoint and command, as the Pod
# runs it, once its readiness probe passes.
pod_run() {
    local _
    [[ -n $pod_cid ]] && docker rm -f "$pod_cid" >/dev/null 2>&1
    pod_cid=$(docker run -d --network none --user "$pod_user" "${pod_args[@]}" "$pod_image") || { pod_cid=; return 1; }
    for _ in $(seq 40); do
        docker exec "$pod_cid" "${pod_ready[@]}" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    echo "pod.sh: the Pod's readiness probe (${pod_ready[*]}) did not pass" >&2
    docker logs "$pod_cid" >&2
    return 1
}

pod_restart() { pod_run; }

pod_exec() { docker exec -i "$pod_cid" "$@"; }

pod_ssh() { # pod_ssh KEY CMD...
    local key=$1; shift
    docker exec -i "$pod_cid" sh -c 'cat >/tmp/pod-ssh-key && chmod 600 /tmp/pod-ssh-key' <"$key" || return 1
    docker exec "$pod_cid" ssh -i /tmp/pod-ssh-key -p "$pod_port" -o IdentitiesOnly=yes -o BatchMode=yes \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$pod_login@127.0.0.1" "$@"
}

pod_cleanup() {
    [[ -n $pod_cid ]] && docker rm -f "$pod_cid" >/dev/null 2>&1
    docker volume rm -f "$pod_vol" >/dev/null 2>&1
    rm -rf "$pod_dir"
}
