#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
summarize="$here/summarize.sh"

command -v jq >/dev/null 2>&1 || { echo "jq required for these tests" >&2; exit 1; }

fail=0
# expect <name> <haystack> <needle>
expect() {
  local name="$1" haystack="$2" needle="$3"
  if grep -qF -- "$needle" <<<"$haystack"; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected to find '$needle' in:"; printf '%s\n' "$haystack"; fail=1
  fi
}

two='{"rulesVersion":"1.0.0","findings":[
 {"rule":"DESC-005","severity":"error","path":"/metadata/icon","message":"icon is 70000 bytes | too big"},
 {"rule":"DESC-003","severity":"warning","path":"README.md","message":"line one\nline two, 100%"},
 {"rule":"X-1","severity":"error","path":"a:b,c.md","message":"m"}],
 "errors":2,"warnings":1}'
none='{"rulesVersion":"1.0.0","findings":[],"errors":0,"warnings":0}'

md="$(printf '%s' "$two" | bash "$summarize")"
rows="$(printf '%s\n' "$md" | grep -c '^| `\(error\|warning\)` |')"
if [[ "$rows" -eq 3 ]]; then echo "ok   table has three rows"; else echo "FAIL table rows: $rows, expected 3"; fail=1; fi
expect "counts line" "$md" "2 errors, 1 warning"
expect "rules version" "$md" "1.0.0"
expect "pipe escaped as \\|" "$md" '70000 bytes \| too big'

empty="$(printf '%s' "$none" | bash "$summarize")"
expect "empty list" "$empty" "No findings"

ann="$(printf '%s' "$two" | bash "$summarize" annotations)"
expect "error annotation on descriptor" "$ann" "::error file=connector.yaml,title=DESC-005::"
expect "pointer kept in message" "$ann" "/metadata/icon"
expect "warning annotation on file" "$ann" "::warning file=README.md,title=DESC-003::"
expect "newline escaped" "$ann" "line one%0Aline two"
expect "percent escaped" "$ann" "100%25"
expect "property separators escaped" "$ann" "file=a%3Ab%2Cc.md,title=X-1::"
if [[ "$(printf '%s\n' "$ann" | wc -l | tr -d ' ')" -eq 3 ]]; then echo "ok   one line per finding"; else echo "FAIL annotation line count"; fail=1; fi
if [[ -z "$(printf '%s' "$none" | bash "$summarize" annotations)" ]]; then echo "ok   no annotations when clean"; else echo "FAIL annotations for clean run"; fail=1; fi

odd='{"rulesVersion":"1.0.0","findings":[
 {"rule":"A-1","severity":"error","path":null,"message":"no path"},
 {"rule":"A-2","severity":"info","path":"","message":"odd severity"}]}'
oddann="$(printf '%s' "$odd" | bash "$summarize" annotations)"
expect "null path annotates descriptor" "$oddann" "::error file=connector.yaml,title=A-1::"
expect "unknown severity becomes warning" "$oddann" "::warning file=connector.yaml,title=A-2::"
oddmd="$(printf '%s' "$odd" | bash "$summarize")"
expect "markdown survives null path" "$oddmd" "no path"
expect "unknown severity counted as warning" "$oddmd" "1 error, 1 warning"

link='{"rulesVersion":"1.0.0","findings":[
 {"rule":"L-1","severity":"error","path":"README.md","message":"see [docs](https://evil.example) and `code` here"}]}'
linkmd="$(printf '%s' "$link" | bash "$summarize")"
expect "message rendered as one code span" "$linkmd" '| `see [docs](https://evil.example) and code here` |'

for bad in "" "{}" "not json" '{"findings":null}'; do
  for m in markdown annotations; do
    set +e; printf '%s' "$bad" | bash "$summarize" "$m" >/dev/null 2>&1; rc=$?; set -e
    if [[ "$rc" -eq 1 ]]; then echo "ok   unusable report '$bad' fails ($m)"; else echo "FAIL unusable report '$bad' ($m): rc=$rc"; fail=1; fi
  done
done

if [[ "$fail" -ne 0 ]]; then echo "summarize tests FAILED"; exit 1; fi
echo "All summarize tests passed."
