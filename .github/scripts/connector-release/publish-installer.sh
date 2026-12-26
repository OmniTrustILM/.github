#!/usr/bin/env bash
# Publishes the files of a GitHub release with an installer as one signed OCI
# artifact, and writes the installers file for release-manifest. The address
# in it is the registry's blob of the installer, so everyone who may pull the
# artifact can download it. A rerun with the same files pushes nothing; other
# files under a published version are refused, because a catalog may already
# point at the published ones.
#
# Reads: INSTALLER (<name>=<file pattern>, the name connector.yaml gives the
#        installer), INSTALLER_SIGNED (true|false, code signature of the
#        installer), INSTALLER_REPOSITORY (path in the registry), REGISTRY,
#        TAG, GITHUB_REPOSITORY, GH_TOKEN (read access to the release),
#        COSIGN_PRIVATE_KEY, COSIGN_PASSWORD, OUT (path of the installers file)
set -euo pipefail

fail() { echo "::error::$*"; exit 1; }

: "${REGISTRY:?}" "${TAG:?}" "${GITHUB_REPOSITORY:?}" "${GH_TOKEN:?}" "${OUT:?}"
[[ "${INSTALLER:-}" =~ ^[^=]+=.+$ ]] || fail "installer must be <name>=<file pattern>, got '${INSTALLER:-}'"
[[ "${INSTALLER_SIGNED:-}" == true || "${INSTALLER_SIGNED:-}" == false ]] || fail "installer-signed must be true or false, got '${INSTALLER_SIGNED:-}'"
[[ -n "${INSTALLER_REPOSITORY:-}" ]] || fail "installer needs installer-repository"
[[ -n "${COSIGN_PRIVATE_KEY:-}" ]] || fail "installer needs the secrets COSIGN_PRIVATE_KEY and COSIGN_PASSWORD"
name="${INSTALLER%%=*}"
pattern="${INSTALLER#*=}"
repository="$REGISTRY/$INSTALLER_REPOSITORY"
ref="$repository:${TAG#v}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/files"
created="$(gh release view "$TAG" --repo "$GITHUB_REPOSITORY" --json publishedAt --jq .publishedAt)"
gh release download "$TAG" --repo "$GITHUB_REPOSITORY" --dir "$work/files"
cd "$work/files"

mapfile -t matches < <(compgen -G "$pattern" || true)
[[ "${#matches[@]}" -eq 1 ]] || fail "${#matches[@]} files of release $TAG match '$pattern', expected one"
installer="${matches[0]}"
[[ -f SHA256SUMS ]] || fail "release $TAG has no SHA256SUMS"
tr -d '\r' < SHA256SUMS > "$work/sums"
sha256sum --check --strict --quiet "$work/sums" || fail "the files of release $TAG do not match its SHA256SUMS"
files=(*)
# A line is the checksum of 64 characters, a space, a space or *, and the name.
cut -c67- "$work/sums" > "$work/listed"
for f in "${files[@]}"; do
  [[ "$f" == SHA256SUMS ]] || grep -qxF -- "$f" "$work/listed" || fail "SHA256SUMS of release $TAG does not list $f"
done
sha256="$(sha256sum -- "$installer" | cut -d' ' -f1)"

sha256sum -- "${files[@]}" | sort > "$work/local"
if digest="$(oras resolve "$ref" 2> "$work/err")"; then
  oras manifest fetch "$repository@$digest" > "$work/manifest"
  jq -r '.layers[] | "\(.digest | ltrimstr("sha256:"))  \(.annotations["org.opencontainers.image.title"])"' \
    "$work/manifest" | sort > "$work/published"
  cmp -s "$work/local" "$work/published" ||
    fail "$ref is already published with other files; release a new version instead"
  echo "$ref already holds these files; not pushing"
elif grep -q "not found" "$work/err"; then
  digest="$(oras push --format json --artifact-type application/vnd.otilm.installer.v1 \
    --annotation "org.opencontainers.image.created=$created" "$ref" "${files[@]}" | jq -er .digest)"
else
  cat "$work/err" >&2
  fail "cannot read $ref"
fi

cosign public-key --key env://COSIGN_PRIVATE_KEY > "$work/cosign.pub"
if ! cosign verify --key "$work/cosign.pub" "$repository@$digest" > /dev/null 2>&1; then
  cosign sign --yes --key env://COSIGN_PRIVATE_KEY "$repository@$digest"
fi

jq -n --arg name "$name" --arg url "https://$REGISTRY/v2/$INSTALLER_REPOSITORY/blobs/sha256:$sha256" \
  --arg sha256 "$sha256" --argjson signed "$INSTALLER_SIGNED" \
  '[{name: $name, url: $url, sha256: $sha256, signed: $signed}]' > "$OUT"
echo "Installer $installer is published in $ref"
