#!/usr/bin/env bash
# Tests open-pr.sh against a local bare catalog repository, with gh and docker
# stubbed: the first run opens a pull request, a rerun opens none, a merged
# identical release is a no-op and a merged different release fails.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
open_pr="$here/open-pr.sh"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$tmp/bin" "$tmp/state"

# gh: the bot user id, and the open pull request of the bot's branch kept in $STATE/pr.
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STATE/gh.log"
case "$1 $2" in
  "api /users/ilm-catalog-publisher[bot]") echo 4242 ;;
  "api repos/OmniTrustILM/connector-catalog-private/pulls?state=open&base=main&head=OmniTrustILM:release/example-connector/1.2.0")
    [[ -f "$STATE/pr" ]] && cat "$STATE/pr"; true ;;
  "pr create")
    prev=""
    for a in "$@"; do
      [[ "$prev" == --body-file ]] && cp "$a" "$STATE/body.md"
      prev="$a"
    done
    echo "https://github.com/OmniTrustILM/connector-catalog-private/pull/7" | tee "$STATE/pr" ;;
  *) echo "unexpected gh call: $*" >&2; exit 99 ;;
esac
STUB
# docker: catalog index writes the sorted list of product files as index.json.
cat > "$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STATE/docker.log"
[[ "$*" == *" catalog index /catalog" ]] || { echo "unexpected docker call: $*" >&2; exit 99; }
prev=""
for a in "$@"; do
  [[ "$prev" == -v && "$a" == *:/catalog ]] && dir="${a%:/catalog}"
  prev="$a"
done
(cd "$dir" && find products -type f | sort) > "$dir/index.json"
STUB
chmod +x "$tmp/bin/gh" "$tmp/bin/docker"

# The catalog: main holds catalog.yaml and an empty index.
git init --quiet --bare --initial-branch=main "$tmp/origin.git"
git init --quiet --initial-branch=main "$tmp/seed"
echo "name: connector-catalog-private" > "$tmp/seed/catalog.yaml"
: > "$tmp/seed/index.json"
git -C "$tmp/seed" add -A
git -C "$tmp/seed" -c user.name=t -c user.email=t@example.com commit --quiet -m seed
git -C "$tmp/seed" push --quiet "$tmp/origin.git" main

cat > "$tmp/manifest.yaml" <<'YAML'
apiVersion: catalog.otilm.com/v1
kind: ReleaseManifest
publisher: omnitrust
id: example-connector
version: 1.2.0
source:
  repository: https://github.com/OmniTrustILM/example-connector
  commit: 0123456789abcdef0123456789abcdef01234567
  tag: v1.2.0
  visibility: internal
YAML

branch="release/example-connector/1.2.0"
path="products/omnitrust/example-connector/releases/1.2.0.yaml"
fail=0
pass() { echo "ok   $1"; }
flunk() { echo "FAIL $1"; fail=1; }

run() {
  set +e
  (cd "$tmp" && PATH="$tmp/bin:$PATH" STATE="$tmp/state" MANIFEST=manifest.yaml \
    CATALOG_REPOSITORY=OmniTrustILM/connector-catalog-private CATALOG_URL="$tmp/origin.git" \
    CHECK_IMAGE=registry.example.com/connector-check:1.1.0 APP_SLUG=ilm-catalog-publisher \
    RELEASE_URL=https://github.com/OmniTrustILM/example-connector/releases/tag/v1.2.0 \
    GH_TOKEN=unused bash "$open_pr" >"$tmp/log" 2>&1)
  rc=$?
  set -e
}
creates() { grep -c '^pr create' "$tmp/state/gh.log" || true; }
remote() {
  local ref="$1"
  git -C "$tmp/origin.git" rev-parse --verify --quiet "refs/heads/$ref" || true
}

main_before="$(remote main)"
run
head="$(remote "$branch")"
if [[ "$rc" -eq 0 && "$(creates)" -eq 1 && -n "$head" ]]; then pass "first run pushes the branch and opens a PR"; else flunk "first run: rc=$rc creates=$(creates) head=$head"; cat "$tmp/log"; fi
if git -C "$tmp/origin.git" show "$head:$path" | cmp -s - "$tmp/manifest.yaml"; then pass "branch holds the manifest at its path"; else flunk "manifest on the branch"; fi
if [[ "$(git -C "$tmp/origin.git" show "$head:index.json")" == "$path" ]]; then pass "branch holds the regenerated index"; else flunk "index.json on the branch"; fi
msg="$(git -C "$tmp/origin.git" log -1 --format='%s|%an|%ae|%b' "$head")"
want="Add example-connector 1.2.0|ilm-catalog-publisher[bot]|4242+ilm-catalog-publisher[bot]@users.noreply.github.com|Signed-off-by: ilm-catalog-publisher[bot] <4242+ilm-catalog-publisher[bot]@users.noreply.github.com>"
if [[ "$msg" == "$want"* ]]; then pass "commit is signed off by the bot"; else flunk "commit: '$msg'"; fi
if [[ "$(remote main)" == "$main_before" ]]; then pass "main is untouched"; else flunk "main changed"; fi
if grep -q -- "--mount type=tmpfs,destination=/catalog/.git" "$tmp/state/docker.log"; then pass "catalog index cannot reach .git"; else flunk "docker call: $(cat "$tmp/state/docker.log")"; fi
if grep -q -- "--title Add example-connector 1.2.0" "$tmp/state/gh.log" &&
  grep -q "Source repository: https://github.com/OmniTrustILM/example-connector" "$tmp/state/body.md" &&
  grep -q "Commit: \`0123456789abcdef0123456789abcdef01234567\`" "$tmp/state/body.md" &&
  grep -q "Release: https://github.com/OmniTrustILM/example-connector/releases/tag/v1.2.0" "$tmp/state/body.md"; then
  pass "PR title and body name the release"
else
  flunk "PR title or body"; cat "$tmp/state/gh.log" "$tmp/state/body.md"
fi

run
if [[ "$rc" -eq 0 && "$(creates)" -eq 1 && "$(remote "$branch")" == "$head" ]]; then pass "second run opens no PR and pushes nothing"; else flunk "second run: rc=$rc creates=$(creates)"; cat "$tmp/log"; fi
if grep -q "already open: https://github.com/OmniTrustILM/connector-catalog-private/pull/7" "$tmp/log"; then pass "second run reports the open PR"; else flunk "second run message"; cat "$tmp/log"; fi

# main moved on: the branch is rebuilt on it and pushed, the open PR kept.
git -C "$tmp/seed" pull --quiet "$tmp/origin.git" main
echo other > "$tmp/seed/other.txt"
git -C "$tmp/seed" add -A
git -C "$tmp/seed" -c user.name=t -c user.email=t@example.com commit --quiet -m other
git -C "$tmp/seed" push --quiet "$tmp/origin.git" main
run
moved="$(remote "$branch")"
if [[ "$rc" -eq 0 && "$moved" != "$head" && "$(creates)" -eq 1 ]] &&
  git -C "$tmp/origin.git" merge-base --is-ancestor "$(remote main)" "$moved"; then
  pass "branch is rebuilt on a newer main without a second PR"
else
  flunk "rebuild on newer main: rc=$rc creates=$(creates)"; cat "$tmp/log"
fi

# The release was merged: a rerun with the same bytes is a no-op.
git -C "$tmp/origin.git" update-ref refs/heads/main "$moved"
rm -f "$tmp/state/pr"
calls_before="$(wc -l < "$tmp/state/gh.log" | tr -d ' ')"
run
if [[ "$rc" -eq 0 && "$(creates)" -eq 1 && "$(wc -l < "$tmp/state/gh.log" | tr -d ' ')" -eq "$calls_before" ]] &&
  grep -q "same content; nothing to do" "$tmp/log"; then
  pass "merged identical release is a no-op"
else
  flunk "merged identical: rc=$rc"; cat "$tmp/log"
fi

# The release was merged with other bytes: releases are immutable.
echo "releaseNotes: changed" >> "$tmp/manifest.yaml"
run
if [[ "$rc" -eq 1 && "$(creates)" -eq 1 ]] && grep -q "different content" "$tmp/log"; then pass "merged different release fails"; else flunk "merged different: rc=$rc"; cat "$tmp/log"; fi

sed -i.bak 's/^id: .*/id: ..\/escape/' "$tmp/manifest.yaml"
run
if [[ "$rc" -eq 1 ]] && grep -q "not a valid path segment" "$tmp/log"; then pass "id leaving its directory fails"; else flunk "path segment: rc=$rc"; cat "$tmp/log"; fi

if [[ "$fail" -ne 0 ]]; then echo "open-pr tests FAILED"; exit 1; fi
echo "All open-pr tests passed."
