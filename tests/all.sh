#!/usr/bin/env bash
# Every check in the repo, in one command:
#
#   tests/all.sh           every check this machine can run
#   tests/all.sh --files   only the file checks (what the pipeline's `checks` job runs)
#
# The linters (tests/lint.sh linters) run here when installed; the pipeline
# runs them in jobs of their own, from pinned images.
#
# The file checks (tests/ci.py, tests/repo.py, tests/update-pins.py,
# docs/check.sh) always run; they need only bash and python3 with PyYAML.
# tests/lint-scripts.sh also needs git, which the checks job lacks, so the
# pipeline runs it in the shellcheck job. Each seam that needs tools runs only
# when they are present, and is reported as SKIP otherwise, so a green run here
# says what it did not cover.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo" || exit 1
py=python3; python3 -c "" >/dev/null 2>&1 || py=python
failed=() skipped=()

run() { # run NAME COMMAND...
    local name=$1; shift
    echo "== $name"
    if "$@"; then echo "PASS $name"; else echo "FAIL $name"; failed+=("$name"); fi
}
skip() { echo "SKIP $1 (needs $2)"; skipped+=("$1"); }
has() { command -v "$1" >/dev/null; }
docker_up() { has docker && docker info >/dev/null 2>&1; }

run tests/ci.py "$py" tests/ci.py
run tests/repo.py "$py" tests/repo.py
run tests/update-pins.py "$py" tests/update-pins.py
run docs/check.sh bash docs/check.sh
if has git; then run tests/lint-scripts.sh sh tests/lint-scripts.sh; else skip tests/lint-scripts.sh git; fi

if [[ ${1:-} == --files ]]; then :
else
    for lint in $(sh tests/lint.sh linters); do
        if has "$lint"; then run "tests/lint.sh $lint" sh tests/lint.sh "$lint"; else skip "tests/lint.sh $lint" "$lint"; fi
    done
    if docker_up; then
        run tests/image.sh bash tests/image.sh
        run tests/release.sh bash tests/release.sh
    else
        for s in tests/image.sh tests/release.sh; do skip "$s" "a running Docker"; done
    fi
    # tests/cluster.sh and tests/secrets-klogin.sh start the image tests/image.sh
    # just built, as the rendered ResourceSet runs it (tests/pod.sh); after a
    # failed build they would test whatever stale devc-standard:test is left over.
    if [[ " ${failed[*]} " == *" tests/image.sh "* ]]; then
        for s in tests/cluster.sh tests/secrets-klogin.sh; do skip "$s" "the image tests/image.sh failed to build or pass"; done
    # They render in the image the pipeline's render job runs, through Docker.
    elif docker_up; then
        run tests/cluster.sh bash tests/cluster.sh
        run tests/secrets-klogin.sh env IMAGE=devc-standard:test bash tests/secrets-klogin.sh
    else
        for s in tests/cluster.sh tests/secrets-klogin.sh; do skip "$s" "a running Docker"; done
    fi
    if has kubectl && kubectl --context "${KUBE_CONTEXT:-kind-devc}" -n flux-system get kustomization devcontainer >/dev/null 2>&1; then
        run tests/cluster-live.sh bash tests/cluster-live.sh
    else
        skip tests/cluster-live.sh "the kind cluster from tests/kind/up.sh with GIT_URL set"
    fi
    if has pwsh && pwsh -NoProfile -c 'exit [int]!(Get-Module -ListAvailable Pester | ? { $_.Version.Major -ge 5 })' 2>/dev/null; then
        run workstation/tests pwsh -NoProfile -c 'exit (Invoke-Pester workstation/tests -PassThru).FailedCount'
    else
        skip workstation/tests "pwsh with Pester 5"
    fi
fi

echo
((${#skipped[@]})) && echo "skipped: ${skipped[*]}"
if ((${#failed[@]})); then echo "failed: ${failed[*]}"; exit 1; fi
echo "all run checks passed"
