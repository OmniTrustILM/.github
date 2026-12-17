#!/usr/bin/env bash
# Runs diff-all.sh and sync-all.sh against a local target whose template-set
# destination is a directory, with gh stubbed, and checks both refuse it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$here/../../.." && pwd)"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# source/: this repository with a synthetic set enrolling probe-repo.
src="$tmp/work/source"
mkdir -p "$src/.github"
cp -R "$repo_root/templates" "$repo_root/config" "$src/"
cp -R "$repo_root/.github/scripts" "$src/.github/scripts"
mkdir -p "$src/templates/sets/probe/docs"
echo guide > "$src/templates/sets/probe/docs/guide.yml"
echo extra > "$src/templates/sets/probe/extra.txt"
cat > "$src/config/template-sets.yml" <<'YAML'
sets:
  probe:
    source: templates/sets/probe
    repositories: [probe-repo]
YAML

# target/: a clone whose docs/guide.yml is a directory.
git init --quiet --bare --initial-branch=main "$tmp/origin.git"
git init --quiet --initial-branch=main "$tmp/seed"
mkdir -p "$tmp/seed/docs/guide.yml"
echo keep > "$tmp/seed/docs/guide.yml/keep"
git -C "$tmp/seed" add -A
git -C "$tmp/seed" -c user.name=t -c user.email=t@example.com commit --quiet -m seed
git -C "$tmp/seed" push --quiet "$tmp/origin.git" main
git clone --quiet "$tmp/origin.git" "$tmp/work/target"

mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view") echo main ;;
  "pr list") echo 0 ;;
  *) echo "unexpected gh call: $*" >&2; exit 99 ;;
esac
SH
chmod +x "$tmp/bin/gh"

fail=0
pass() { echo "ok   $1"; }
flunk() { echo "FAIL $1"; fail=1; }

run() {
  local script="$1"
  (cd "$tmp/work" && PATH="$tmp/bin:$PATH" GITHUB_STEP_SUMMARY="$tmp/$script.md" \
    REPO=org/probe-repo REPO_NAME=probe-repo GH_TOKEN=unused \
    bash "$src/.github/scripts/repo-template-sync/$script" >"$tmp/$script.log" 2>&1)
}

if run diff-all.sh; then flunk "diff-all accepts a directory destination"; else pass "diff-all rejects a directory destination"; fi
if grep -qF '| `docs/guide.yml` | ERROR' "$tmp/diff-all.sh.md"; then pass "diff-all reports the directory"; else flunk "diff-all report lacks the ERROR row"; fi

if run sync-all.sh; then flunk "sync-all accepts a directory destination"; else pass "sync-all rejects a directory destination"; fi
if grep -qF 'docs/guide.yml is a symlink' "$tmp/sync-all.sh.log"; then pass "sync-all names the destination"; else flunk "sync-all error lacks the destination"; cat "$tmp/sync-all.sh.log"; fi
target="$tmp/work/target"
if [[ ! -e "$target/extra.txt" ]] && [[ -z "$(git -C "$target" status --porcelain)" ]]; then
  pass "sync-all staged no template-set file"
else
  flunk "sync-all touched the target before refusing"
fi

if [[ "$fail" -ne 0 ]]; then echo "sync entry point tests FAILED"; exit 1; fi
echo "All sync entry point tests passed."
