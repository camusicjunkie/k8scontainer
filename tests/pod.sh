# shellcheck shell=bash
# The Devcontainer Pod in Docker, for the seams that test the Standard Image
# as the cluster runs it. Its settings are read from the StatefulSet the
# ResourceSet renders (tests/rosters/one.yaml), not typed here: the State
# Directory mounts as one volume at each subPath, the user and fsGroup, the
# dropped capabilities, the key list and Site Config files, the ssh port and
# the readiness probe. A change to the ResourceSet reaches every caller.
#
#   source tests/pod.sh; pod_image=TAG
#   render OUT                    tests/render.sh OUT, in the image the
#                                 pipeline's render job runs it in, offline
#   pod_start KEYFILE [SITE_ENV]  start the Pod with KEYFILE as its key list in
#                                 place of the Roster's (and SITE_ENV as its
#                                 site.env); returns once its readiness probe
#                                 passes, and fails with its log otherwise
#   pod_set_keys KEYFILE          replace the running Pod's key list, as the kubelet
#                                 does when the ConfigMap changes
#   pod_restart                   a new container on the same State Directory
#   pod_exec CMD...               run CMD in the Pod as the admin, stdin passed
#   pod_ssh KEY CMD...            run CMD over ssh in the Pod, logging in with
#                                 the private KEY
#   pod_cleanup                   remove the container, volume and scratch files;
#                                 call it from the caller's EXIT trap
#
# After pod_start, pod_port is the Pod's ssh port. The Pod has no network, as
# the test chooses none for it; ssh clients run inside it, against loopback.
# Needs Docker and python3 with PyYAML.

pod_repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
pod_py=python3; python3 -c "" >/dev/null 2>&1 || pod_py=python
pod_dir=$(mktemp -d)
pod_vol=devc-pod-$$
pod_image=${pod_image:-devc-standard:test}
pod_rendered=$pod_dir/rendered   # render's OUT; a caller that renders there first is reused
pod_cid='' pod_port='' pod_user='' pod_fsgroup='' pod_login=''
pod_args=() pod_subpaths=() pod_dirs=() pod_ready=()
export MSYS_NO_PATHCONV=1

pod_native() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }

# The render job's image, read from .gitlab-ci.yml so it stays pinned in one
# place.
pod_render_image=$(sed -n '/^render:/,/^[^ ]/s/^ *name: *//p' "$pod_repo/.gitlab-ci.yml")

# render OUT: the checkout goes in and OUT comes back as tar on stdin and
# stdout, because bind mounts from Git Bash can come up empty.
render() {
    [[ -n $pod_render_image ]] || { echo "pod.sh: no render job image in .gitlab-ci.yml" >&2; return 1; }
    mkdir -p "$1" || return 1
    tar -C "$pod_repo" -cf - manifests tests \
        | docker run --rm -i --network none --entrypoint sh "$pod_render_image" -c \
            'mkdir /tmp/w && tar -C /tmp/w -xf - && sh /tmp/w/tests/render.sh /tmp/out >&2; rc=$?; tar -C /tmp/out -cf - . && exit $rc' \
        | tar -C "$1" -xf -
}

# pod_settings: the rendered Pod as lines of `what value...`, and the files its
# ConfigMap mounts project written to $pod_dir/files under their keys, or to
# $pod_dir/files/VOLUME for a ConfigMap mounted as a whole directory.
pod_settings() {
    "$pod_py" -I - "$(pod_native "$pod_rendered/one.yaml")" "$(pod_native "$pod_dir/files")" <<'PY'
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
    content = {k: v.encode() for k, v in cm.get("data", {}).items()}
    content.update({k: base64.b64decode(v) for k, v in cm.get("binaryData", {}).items()})
    if "subPath" in m:
        key = m["subPath"]
        (files / key).write_bytes(content[key])
        print("file", key, m["mountPath"])
    else:
        (files / m["name"]).mkdir(exist_ok=True)
        for key, value in content.items():
            (files / m["name"] / key).write_bytes(value)
        print("dir", m["name"], m["mountPath"])
PY
}

# pod_project VOLUME: put $pod_dir/files/VOLUME into its Docker volume the way the
# kubelet projects a ConfigMap directory: each key a symlink through ..data,
# which is swapped in one step so a running Pod sees the new content.
pod_project() {
    tar -C "$pod_dir/files/$1" -cf - . | docker run --rm -i --network none --user 0 \
        -v "$pod_vol-$1:/cm" --entrypoint bash "$pod_image" -ec '
            cd /cm; old=$(readlink ..data || true); new=$(mktemp -d ./..XXXXXX)
            tar -C "$new" --no-same-owner -xf -; chmod -R u=rwX,go=rX "$new"
            ln -s "$new" ..data_tmp; mv -T ..data_tmp ..data
            for f in "$new"/*; do ln -sfn "..data/${f##*/}" "${f##*/}"; done
            if [[ -n $old ]]; then rm -rf "$old"; fi'
}

pod_set_keys() { # pod_set_keys KEYFILE
    cp "$1" "$pod_dir/files/authorized-keys/authorized_keys" && pod_project authorized-keys
}

pod_start() { # pod_start KEYFILE [SITE_ENV]
    local what a b dir
    if [[ ! -s $pod_rendered/one.yaml ]]; then
        render "$pod_rendered" || return 1
    fi
    mkdir -p "$pod_dir/files"
    pod_args=() pod_subpaths=() pod_dirs=() pod_ready=()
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
            dir) pod_dirs+=("$a"); pod_args+=(-v "$pod_vol-$a:$b:ro") ;;
        esac
    done < <(pod_settings | tr -d '\r')
    [[ -n $pod_user && -n $pod_port && ${#pod_ready[@]} -gt 0 && ${#pod_subpaths[@]} -gt 0 ]] \
        || { echo "pod.sh: the rendered StatefulSet could not be read" >&2; return 1; }
    [[ -e $pod_dir/files/authorized-keys/authorized_keys ]] \
        || { echo "pod.sh: the rendered Pod mounts no directory with authorized_keys" >&2; return 1; }
    pod_set_keys "$1" || return 1
    for dir in "${pod_dirs[@]}"; do
        [[ $dir == authorized-keys ]] || pod_project "$dir" || return 1
    done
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
    docker volume rm -f "$pod_vol" "${pod_dirs[@]/#/$pod_vol-}" >/dev/null 2>&1
    rm -rf "$pod_dir"
}
