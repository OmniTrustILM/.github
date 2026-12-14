#!/usr/bin/env bash
# Opens the pull request that adds a release manifest to a catalog. A rerun
# for the same release opens no second pull request: a release already on
# main with the same bytes is a no-op, one with other bytes fails (releases
# are immutable), an unchanged release branch is not pushed again, and an
# open pull request for the branch is reported instead of opening another.
#
# Reads: MANIFEST (release manifest path), CATALOG_REPOSITORY (owner/name),
#        CHECK_IMAGE (connector-check image reference, runs catalog index),
#        APP_SLUG (the GitHub App whose bot commits), RELEASE_URL,
#        GH_TOKEN (app token with contents and pull requests write on the
#        catalog), CATALOG_URL (optional, default the GitHub https URL)
set -euo pipefail

: "${MANIFEST:?}" "${CATALOG_REPOSITORY:?}" "${CHECK_IMAGE:?}" "${APP_SLUG:?}" "${RELEASE_URL:?}" "${GH_TOKEN:?}"
url="${CATALOG_URL:-https://github.com/$CATALOG_REPOSITORY.git}"

fail() { echo "::error::$*"; exit 1; }

field() {
  local path="$1"
  yq -r "$path // \"\"" < "$MANIFEST"
}

# segment refuses a manifest field that cannot be one path segment.
segment() {
  local name="$1" value="$2"
  [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "manifest $name '$value' is not a valid path segment"
}

publisher="$(field .publisher)"
id="$(field .id)"
version="$(field .version)"
segment publisher "$publisher"
segment id "$id"
segment version "$version"
repository="$(field .source.repository)"
tag="$(field .source.tag)"
commit="$(field .source.commit)"

path="products/$publisher/$id/releases/$version.yaml"
branch="release/$id/$version"
title="Add $id $version"
manifest="$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The token is read from the environment when git asks, never stored.
# shellcheck disable=SC2016
helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f'
git -c credential.helper= -c "credential.helper=$helper" clone --quiet "$url" "$work/catalog"
cd "$work/catalog"
git config credential.helper ""
git config --add credential.helper "$helper"

if git cat-file -e "origin/main:$path" 2>/dev/null; then
  if git show "origin/main:$path" | cmp -s - "$manifest"; then
    echo "::notice::$path is already on main of $CATALOG_REPOSITORY with the same content; nothing to do"
    exit 0
  fi
  fail "$path is already on main of $CATALOG_REPOSITORY with different content; a release manifest never changes, release a new version instead"
fi

git checkout --quiet -B "$branch" origin/main
mkdir -p "$(dirname "$path")"
cp "$manifest" "$path"
# The container gets no access to .git, whose hooks and config run with the token.
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/catalog" --mount type=tmpfs,destination=/catalog/.git \
  "$CHECK_IMAGE" catalog index /catalog
git add -- "$path" index.json

bot="${APP_SLUG}[bot]"
bot_id="$(gh api "/users/$bot" --jq .id)"
git -c user.name="$bot" -c user.email="$bot_id+$bot@users.noreply.github.com" \
  commit --quiet --signoff -m "$title"

remote_sha="$(git rev-parse --verify --quiet "refs/remotes/origin/$branch" || true)"
if [[ -n "$remote_sha" && "$(git rev-parse "$remote_sha^{tree}")" == "$(git rev-parse "HEAD^{tree}")" ]]; then
  echo "Branch $branch already holds this release; not pushing"
else
  git push --quiet --force-with-lease="refs/heads/$branch:$remote_sha" origin "HEAD:refs/heads/$branch"
  echo "Pushed $branch to $CATALOG_REPOSITORY"
fi

existing="$(gh api "repos/$CATALOG_REPOSITORY/pulls?state=open&base=main&head=${CATALOG_REPOSITORY%%/*}:$branch" \
  --jq '.[0].html_url // empty')"
if [[ -n "$existing" ]]; then
  echo "::notice::Pull request for $id $version is already open: $existing"
  exit 0
fi

body="$(mktemp)"
cat > "$body" <<EOF
Adds release $version of \`$id\` (publisher \`$publisher\`).

- Source repository: $repository
- Tag: \`$tag\`
- Commit: \`$commit\`
- Release: $RELEASE_URL
EOF
pr="$(gh pr create --repo "$CATALOG_REPOSITORY" --base main --head "$branch" --title "$title" --body-file "$body")"
rm -f "$body"
echo "::notice::Opened $pr"
