#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
resolve="$here/resolve-template-set.sh"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/config" \
  "$root/templates/sets/connector/.github/workflows" \
  "$root/templates/sets/extra/.github/workflows" \
  "$root/templates/sets/other"
echo a > "$root/templates/sets/connector/.github/workflows/conformance.yml"
echo b > "$root/templates/sets/connector/connector.txt"
echo c > "$root/templates/sets/extra/.github/workflows/conformance.yml"
echo d > "$root/templates/sets/other/other.txt"

fail=0
cfg="$root/config/template-sets.yml"

# check <name> <expected-rc> <expected-stdout> <repo>
check() {
  local name="$1" exp_rc="$2" exp="$3" repo="$4" out rc
  set +e
  out="$(bash "$resolve" "$repo" "$cfg" 2>/dev/null)"; rc=$?
  set -e
  if [[ "$rc" -ne "$exp_rc" ]]; then
    echo "FAIL $name: rc=$rc, expected $exp_rc"; fail=1; return
  fi
  if [[ "$out" != "$exp" ]]; then
    echo "FAIL $name: got '$out', expected '$exp'"; fail=1; return
  fi
  echo "ok   $name"
}

tab=$'\t'
cat > "$cfg" <<'YAML'
sets:
  connector:
    source: templates/sets/connector
    repositories:
      - listed-repo
  empty:
    source: templates/sets/other
    repositories: []
YAML

check "listed repo gets its files" 0 \
"templates/sets/connector/.github/workflows/conformance.yml${tab}.github/workflows/conformance.yml
templates/sets/connector/connector.txt${tab}connector.txt" listed-repo
check "repo in no set exits 3, no output" 3 "" unlisted-repo
check "name must match exactly"           3 "" listed

cat > "$cfg" <<'YAML'
sets:
  connector:
    source: templates/sets/connector
    repositories: []
YAML
check "empty repositories exits 3" 3 "" listed-repo

refused() {
  local name="$1"
  cat > "$cfg"
  check "$name" 1 "" listed-repo
}

refused "source ../x exits 1" <<'YAML'
sets:
  s: {source: ../x, repositories: [listed-repo]}
YAML
refused "source outside templates exits 1" <<'YAML'
sets:
  s: {source: config, repositories: [listed-repo]}
YAML
refused "absolute source exits 1" <<'YAML'
sets:
  s: {source: /etc, repositories: [listed-repo]}
YAML
refused "templates/../x exits 1" <<'YAML'
sets:
  s: {source: "templates/../config", repositories: [listed-repo]}
YAML
refused "bare templates exits 1" <<'YAML'
sets:
  s: {source: templates, repositories: [listed-repo]}
YAML
refused "missing source directory exits 1" <<'YAML'
sets:
  s: {source: templates/sets/absent, repositories: [listed-repo]}
YAML
refused "set without source exits 1" <<'YAML'
sets:
  s: {repositories: [listed-repo]}
YAML
refused "repositories not a list exits 1" <<'YAML'
sets:
  s: {source: templates/sets/connector, repositories: listed-repo}
YAML
refused "unparseable config exits 1" <<'YAML'
sets: [unclosed
YAML
refused "two sets providing one target exit 1" <<'YAML'
sets:
  a: {source: templates/sets/connector, repositories: [listed-repo]}
  b: {source: templates/sets/extra, repositories: [listed-repo]}
YAML

# A set the repository is not in is not inspected for collisions.
cat > "$cfg" <<'YAML'
sets:
  a: {source: templates/sets/connector, repositories: [listed-repo]}
  b: {source: templates/sets/extra, repositories: [someone-else]}
YAML
check "colliding set of another repo is ignored" 0 \
"templates/sets/connector/.github/workflows/conformance.yml${tab}.github/workflows/conformance.yml
templates/sets/connector/connector.txt${tab}connector.txt" listed-repo

# Symlinks are never followed out of templates/.
ln -s /etc/hosts "$root/templates/sets/connector/leak.txt"
cat > "$cfg" <<'YAML'
sets:
  a: {source: templates/sets/connector, repositories: [listed-repo]}
YAML
check "symlink in a set exits 1" 1 "" listed-repo
rm "$root/templates/sets/connector/leak.txt"
ln -s ../other "$root/templates/sets/linked"
refused "symlinked source exits 1" <<'YAML'
sets:
  s: {source: templates/sets/linked, repositories: [listed-repo]}
YAML

set +e; bash "$resolve" listed-repo "$root/config/nope.yml" >/dev/null 2>&1; rc=$?; set -e
if [[ "$rc" -eq 1 ]]; then echo "ok   missing config exits 1"; else echo "FAIL missing config: rc=$rc, expected 1"; fail=1; fi

# A set may not write a file another sync task owns.
for owned in .github/CODEOWNERS .github/release.yml .github/workflows/issue-automation.yml CODEOWNERS; do
  mkdir -p "$root/templates/sets/reserved/$(dirname "$owned")"
  echo x > "$root/templates/sets/reserved/$owned"
  refused "set writing $owned exits 1" <<'YAML'
sets:
  s: {source: templates/sets/reserved, repositories: [listed-repo]}
YAML
  rm -rf "$root/templates/sets/reserved"
done

# A set that cannot be listed fails with its own code, never as "not enrolled".
mkdir -p "$root/templates/sets/unreadable/locked"
echo x > "$root/templates/sets/unreadable/locked/file.txt"
chmod 000 "$root/templates/sets/unreadable/locked"
cat > "$cfg" <<'YAML'
sets:
  s: {source: templates/sets/unreadable, repositories: [listed-repo]}
YAML
check "unlistable set exits 4" 4 "" listed-repo
chmod 755 "$root/templates/sets/unreadable/locked"

shipped="$here/../../../config/template-sets.yml"
shipped_root="$(cd "$here/../../.." && pwd)"

# The shipped config validates as it is: every set, listed or not, is checked.
set +e; out="$(bash "$resolve" probe-repo "$shipped" 2>&1)"; rc=$?; set -e
if [[ "$rc" -eq 0 || "$rc" -eq 3 ]]; then echo "ok   shipped config validates"; else echo "FAIL shipped config: rc=$rc out='$out'"; fail=1; fi

# The shipped set sources have no colliding or reserved targets: enroll a probe
# repository in every set of a copy and resolve it.
probe="$(mktemp -d)"
mkdir "$probe/config"
cp -R "$shipped_root/templates" "$probe/templates"
yq '.sets[].repositories = ["probe-repo"]' "$shipped" > "$probe/config/template-sets.yml"
set +e; out="$(bash "$resolve" probe-repo "$probe/config/template-sets.yml" 2>&1)"; rc=$?; set -e
rm -rf "$probe"
if [[ "$rc" -eq 0 ]] && [[ -n "$out" ]]; then echo "ok   shipped set sources resolve"; else echo "FAIL shipped set sources: rc=$rc out='$out'"; fail=1; fi

if [[ "$fail" -ne 0 ]]; then echo "resolve-template-set tests FAILED"; exit 1; fi
echo "All resolve-template-set tests passed."
