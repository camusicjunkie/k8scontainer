#!/usr/bin/env bash
# Policy seam: the devcontainer's own rules on what tests/render.sh rendered,
# which no schema knows (ADR 0003): Pod Security `restricted`, the State
# Directory mounts, uid 1000, the readiness probe (tests/cluster_policy.py),
# that removing an admin drops everything generated for them, and the image
# update flow (tests/cluster_update.py).
#
#   bash tests/policy.sh DIR     DIR is tests/render.sh's OUT
#
# Needs python3 with PyYAML. The pipeline's policy job runs it on the render
# job's artifact; tests/cluster.sh runs it locally.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dir=$1
failed=0
py=python3; python3 -c "" >/dev/null 2>&1 || py=python
native() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

shopt -s nullglob
rosters=("$dir"/rosters/*.yaml)
((${#rosters[@]})) || { bad "$dir holds the rendered Rosters (tests/render.sh)"; exit 1; }
for roster in "${rosters[@]}"; do
    name=$(basename "$roster")
    echo "== $name"
    "$py" -I "$(native "$repo/tests/cluster_policy.py")" "$(native "$roster")" <"$dir/$name" || failed=1
done

# Removing an entry removes that admin's Pod, route and everything else named for them.
if [[ ! -s $dir/two-minus-alice.yaml ]] || grep -q 'alice' "$dir/two-minus-alice.yaml" || ! grep -q 'alice' "$dir/two.yaml"; then
    bad "removing alice from the Roster drops every object and listener generated for her"
else ok "removing alice from the Roster drops every object and listener generated for her"; fi

# Image update flow: the marker and policy, and that a new tag (or a pinned
# earlier one) changes only the Pod template image.
"$py" -I "$(native "$repo/tests/cluster_update.py")" "$(native "$dir/roster-text.yaml")" \
    "$(native "$dir/one-older-tag.yaml")" "$(native "$dir/one.yaml")" || failed=1

exit $failed
