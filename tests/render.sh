#!/bin/sh
# Render seam: what the cluster applies for each sample Roster (tests/rosters)
# and the committed one, validated against the Kubernetes and CRD schemas.
#
#   sh tests/render.sh OUT
#
# Runs in the flux-operator CLI image the pipeline's render job names (busybox
# sh, no bash or Python), offline: tests/cluster.sh runs it there through
# Docker. For each Roster: kubectl kustomize, flux envsubst --strict with the
# runtime facts, flux-operator build resourceset, then flux-schema validate
# against the catalog baked into the image (/catalog/latest; `default` would
# fetch it from GitHub). It writes, for tests/policy.sh:
#   OUT/<roster>.yaml          the Namespace (tests/kind/namespace.yaml, as the
#                              Gitops repository owns it), the directory's
#                              objects and what the ResourceSet generates
#   OUT/rosters/<roster>.yaml  the Roster as given to the ResourceSet
#   OUT/roster-text.yaml       the committed Roster's text, substituted (the
#                              image automation marker is a comment)
# The image's busybox sh has pipefail, so a failed kustomize fails the build.
# shellcheck disable=SC3040
set -u -o pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
out=$1
catalog=/catalog/latest
failed=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }
mkdir -p "$out/rosters" || exit 1

# The runtime facts, as the Gitops repository's bootstrap writes them into
# flux-runtime-info: facts.env, with the *_B64 facts computed beside it.
set -a
. "$repo/tests/site/facts.env"
set +a
DEVCONTAINER_SITE_ENV_B64=$(base64 -w0 "$repo/tests/site/site.env") || exit 1
DEVCONTAINER_SITE_CA_B64=$(base64 -w0 "$repo/tests/site/site-ca.crt") || exit 1
export DEVCONTAINER_SITE_ENV_B64 DEVCONTAINER_SITE_CA_B64

# by_kind keep|drop KIND...: the YAML documents on stdin whose kind is (or is
# not) one of KIND. kustomize writes `kind:` at the start of a line.
by_kind() {
    mode=$1; shift
    awk -v keep="$mode" -v kinds=" $* " '
        function flush() {
            if (doc != "" && (index(kinds, " " kind " ") > 0) == (keep == "keep")) { printf "%s%s", sep, doc; sep = "---\n" }
            doc = ""; kind = ""
        }
        /^---$/ { flush(); next }
        /^kind: / { kind = $2 }
        { doc = doc $0 "\n" }
        END { flush() }'
}

# The directory as Flux applies it: kustomize, then strict substitution. The
# ResourceSet and its Roster are checked against their CRDs here.
built=$out/built.yaml
if { cat "$repo/tests/kind/namespace.yaml"; echo ---; kubectl kustomize "$repo/manifests/devcontainer"; } \
        | flux envsubst --strict >"$built" \
        && flux-schema validate --schema-location "$catalog" "$built"; then
    ok "manifests/devcontainer: kustomize, substitution and the schemas"
else
    bad "manifests/devcontainer: kustomize, substitution and the schemas"; exit 1
fi
by_kind drop ResourceSet ResourceSetInputProvider <"$built" >"$out/objects.yaml" || exit 1
flux envsubst --strict <"$repo/manifests/devcontainer/roster.yaml" >"$out/roster-text.yaml" || exit 1

for roster in "$repo"/tests/rosters/*.yaml "$repo/manifests/devcontainer/roster.yaml"; do
    label=${roster#"$repo/"}
    name=$(basename "$roster")
    given=$out/rosters/$name
    echo "== $label"
    # The committed Roster is taken from the build, because that is what Flux
    # applies: kustomize drops quotes, so a value that substitutes to empty
    # would reach the ResourceSet as null. The samples are substituted as they are.
    if [ "$roster" = "$repo/manifests/devcontainer/roster.yaml" ]; then
        by_kind keep ResourceSetInputProvider <"$built" >"$given"
    else
        flux envsubst --strict <"$roster" >"$given"
    fi || { bad "$label: substitution"; continue; }
    { cat "$out/objects.yaml"; echo ---; } >"$out/$name"
    # The CLI fails on an empty result; for an empty Roster that is the answer.
    if flux-operator build resourceset -f "$repo/manifests/devcontainer/resourceset.yaml" \
            --inputs-from-provider "$given" >>"$out/$name" 2>"$out/err" \
            || grep -q 'no objects were generated' "$out/err"; then
        ok "$label: the ResourceSet renders"
    else
        cat "$out/err"; bad "$label: the ResourceSet renders"; continue
    fi
    if flux-schema validate --schema-location "$catalog" "$out/$name"; then
        ok "$label: the output matches the Kubernetes, Gateway API and Flux schemas"
    else
        bad "$label: the output matches the Kubernetes, Gateway API and Flux schemas"
    fi
done
rm -f "$out/err" "$out/objects.yaml"
exit $failed
