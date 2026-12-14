#!/usr/bin/env bash
# Decides the target catalog of a connector release and refuses a release the
# target may not take: a repository that is not public goes to the public
# catalog only when the public catalog's consent.yaml lists it.
#
# Reads: CATALOG (public|private), VISIBILITY (of the source repository),
#        REPOSITORY_URL, TAG, GH_TOKEN (read access to the public catalog,
#        needed only for the consent check)
# Writes: catalog-repository=<owner/name> and catalog-name=<name> to
#         $GITHUB_OUTPUT
set -euo pipefail

public_catalog="OmniTrustILM/connector-catalog"
private_catalog="OmniTrustILM/connector-catalog-private"

fail() { echo "::error::$*"; exit 1; }

# canonical drops trailing slashes and a .git suffix, as release-manifest
# records repository URLs.
canonical() {
  local u="$1"
  while [[ "$u" == */ ]]; do u="${u%/}"; done
  u="${u%.git}"
  while [[ "$u" == */ ]]; do u="${u%/}"; done
  printf '%s\n' "$u"
}

[[ -n "${TAG:-}" ]] || fail "no release tag: run on release: published or pass the tag input"
[[ -n "${REPOSITORY_URL:-}" ]] || fail "REPOSITORY_URL is not set"

case "${VISIBILITY:-}" in
  public | internal | private) ;;
  *) fail "unknown repository visibility '${VISIBILITY:-}'" ;;
esac

case "${CATALOG:-}" in
  private) target="$private_catalog" ;;
  public) target="$public_catalog" ;;
  *) fail "catalog must be public or private, got '${CATALOG:-}'" ;;
esac

if [[ "$CATALOG" == public && "$VISIBILITY" != public ]]; then
  consent="$(gh api -H "Accept: application/vnd.github.raw+json" \
    "repos/$public_catalog/contents/consent.yaml?ref=main")" ||
    fail "cannot read consent.yaml from $public_catalog"
  listed="$(printf '%s\n' "$consent" | yq -r '.entries[].repository')" ||
    fail "cannot parse consent.yaml from $public_catalog"
  want="$(canonical "$REPOSITORY_URL")"
  found=0
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    if [[ "$(canonical "$entry")" == "$want" ]]; then found=1; break; fi
  done <<<"$listed"
  [[ "$found" -eq 1 ]] ||
    fail "$REPOSITORY_URL is $VISIBILITY and $public_catalog/consent.yaml does not list it: release to the private catalog, or add a consent entry first"
  echo "Consent for $REPOSITORY_URL found in $public_catalog/consent.yaml"
fi

echo "Target catalog: $target"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "catalog-repository=$target"
    echo "catalog-name=${target#*/}"
  } >> "$GITHUB_OUTPUT"
fi
