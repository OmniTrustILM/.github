#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/unsafe-destination.sh"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/repo/.github/workflows" "$root/repo/dir/sub" "$root/outside"
echo x > "$root/repo/.github/workflows/real.yml"
echo x > "$root/outside/target.yml"
ln -s "$root/outside/target.yml" "$root/repo/.github/workflows/link.yml"
ln -s "$root/outside" "$root/repo/linked-dir"
mkdir "$root/repo/.github/workflows/asdir.yml"

fail=0
# expect <name> <unsafe|safe> <relative path>
expect() {
  local name="$1" want="$2" rel="$3" got=safe
  if unsafe_destination "$root/repo" "$rel"; then got=unsafe; fi
  if [[ "$got" = "$want" ]]; then echo "ok   $name"; else echo "FAIL $name: $got, expected $want"; fail=1; fi
}

expect "existing regular file is safe"        safe   .github/workflows/real.yml
expect "missing file in existing dir is safe" safe   .github/workflows/new.yml
expect "missing parents are safe"             safe   deep/er/new.yml
expect "symlinked file is unsafe"             unsafe .github/workflows/link.yml
expect "file behind a symlinked dir is unsafe" unsafe linked-dir/new.yml
expect "directory destination is unsafe"      unsafe .github/workflows/asdir.yml
expect "file under a regular file is unsafe"   unsafe .github/workflows/real.yml/sample.yml
expect "file deep under a regular file is unsafe" unsafe .github/workflows/real.yml/a/b.yml

if [[ "$fail" -ne 0 ]]; then echo "unsafe-destination tests FAILED"; exit 1; fi
echo "All unsafe-destination tests passed."
