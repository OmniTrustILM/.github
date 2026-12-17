#!/usr/bin/env bash
# Tests guard.sh with gh stubbed: catalog and visibility checks, and the
# consent rule for a repository that is not public.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
guard="$here/guard.sh"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[[ "$*" == *"contents/consent.yaml?ref=main"* ]] || { echo "unexpected gh call: $*" >&2; exit 99; }
[[ -f "$CONSENT" ]] || { echo "HTTP 404" >&2; exit 1; }
cat "$CONSENT"
STUB
chmod +x "$tmp/bin/gh"

fail=0
url="https://github.com/OmniTrustILM/example-connector"

# check <name> <expected-rc> <expected-output-or-empty> <catalog> <visibility> [tag]
check() {
  local name="$1" exp_rc="$2" exp_out="$3" rc out
  : > "$tmp/output"
  : > "$tmp/gh.log"
  set +e
  PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/gh.log" CONSENT="$tmp/consent.yaml" \
    GITHUB_OUTPUT="$tmp/output" CATALOG="$4" VISIBILITY="$5" TAG="${6-v1.0.0}" \
    REPOSITORY_URL="$url" GH_TOKEN=unused bash "$guard" >"$tmp/log" 2>&1
  rc=$?
  set -e
  out="$(cat "$tmp/output")"
  if [[ "$rc" -ne "$exp_rc" ]]; then
    echo "FAIL $name: rc=$rc, expected $exp_rc"; cat "$tmp/log"; fail=1; return
  fi
  if [[ "$out" != "$exp_out" ]]; then
    echo "FAIL $name: output '$out', expected '$exp_out'"; fail=1; return
  fi
  echo "ok   $name"
}

private="catalog-repository=OmniTrustILM/connector-catalog-private
catalog-name=connector-catalog-private"
public="catalog-repository=OmniTrustILM/connector-catalog
catalog-name=connector-catalog"

rm -f "$tmp/consent.yaml"
check "private repository to private catalog passes" 0 "$private" private private
if [[ -s "$tmp/gh.log" ]]; then echo "FAIL private catalog read consent"; fail=1; else echo "ok   private catalog reads no consent"; fi
check "public repository to public catalog passes" 0 "$public" public public
if [[ -s "$tmp/gh.log" ]]; then echo "FAIL public repository read consent"; fail=1; else echo "ok   public repository reads no consent"; fi
check "public repository to private catalog passes" 0 "$private" private public

check "invalid catalog fails" 1 "" internal public
check "empty catalog fails" 1 "" "" public
check "unknown visibility fails" 1 "" private secret
check "missing tag fails" 1 "" private private ""

check "consent.yaml unreadable fails" 1 "" public internal

cat > "$tmp/consent.yaml" <<'YAML'
apiVersion: catalog.otilm.com/v1
kind: ConsentList
entries:
  - repository: https://github.com/OmniTrustILM/other-connector
    approvedBy: maintainer
    date: "2026-12-14T00:00:00Z"
YAML
check "non-public repository to public catalog without consent fails" 1 "" public internal
check "private repository to public catalog without consent fails" 1 "" public private
if grep -q "does not list" "$tmp/log"; then echo "ok   refusal names the missing consent"; else echo "FAIL refusal message"; fail=1; fi

cat > "$tmp/consent.yaml" <<'YAML'
apiVersion: catalog.otilm.com/v1
kind: ConsentList
entries:
  - repository: https://github.com/OmniTrustILM/other-connector
    approvedBy: maintainer
    date: "2026-12-14T00:00:00Z"
  - repository: https://github.com/OmniTrustILM/example-connector.git/
    approvedBy: maintainer
    date: "2026-12-14T00:00:00Z"
YAML
check "non-public repository with consent passes" 0 "$public" public internal

cat > "$tmp/consent.yaml" <<'YAML'
apiVersion: catalog.otilm.com/v1
kind: ConsentList
entries:
  - repository: https://github.com/OmniTrustILM/example-connector-fork
    approvedBy: maintainer
    date: "2026-12-14T00:00:00Z"
YAML
check "consent for a longer name does not match" 1 "" public internal

echo 'entries: [unclosed' > "$tmp/consent.yaml"
check "unparseable consent.yaml fails" 1 "" public internal

if [[ "$fail" -ne 0 ]]; then echo "guard tests FAILED"; exit 1; fi
echo "All guard tests passed."
