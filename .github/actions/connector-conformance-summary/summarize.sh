#!/usr/bin/env bash
# Reads connector-check JSON on stdin.
#   summarize.sh              writes a markdown findings table
#   summarize.sh annotations  writes one ::error or ::warning workflow command per finding
set -euo pipefail

mode="${1:-markdown}"

report="$(cat)"
if ! printf '%s' "$report" | jq -e '.findings | type == "array"' >/dev/null 2>&1; then
  echo "::error::connector-check produced no usable report: expected JSON with a findings array" >&2
  exit 1
fi

case "$mode" in
  markdown)
    printf '%s' "$report" | jq -r '
      def cell:
        (. // "") | tostring | gsub("[\r\n]+"; " ") | gsub("`"; "") | gsub("\\|"; "\\|")
        | if . == "" then . else "`\(.)`" end;
      def plural(n; word): "\(n) \(word)" + (if n == 1 then "" else "s" end);
      "### Connector conformance (rules \(.rulesVersion | cell))",
      "",
      (if (.findings | length) == 0 then "No findings."
       else
         "\(plural([.findings[] | select(.severity == "error")] | length; "error")), \(plural([.findings[] | select(.severity != "error")] | length; "warning"))",
         "",
         "| Severity | Rule | Path | Message |",
         "|---|---|---|---|",
         (.findings[] | "| \(.severity | cell) | \(.rule | cell) | \(.path | cell) | \(.message | cell) |")
       end)'
    ;;
  annotations)
    printf '%s' "$report" | jq -r '
      def data: gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A");
      def prop: data | gsub(":"; "%3A") | gsub(","; "%2C");
      .findings[]
      | (.path // "") as $path
      | (if ($path | startswith("/")) or $path == "" then "connector.yaml" else $path end) as $file
      | (if .severity == "error" then "error" else "warning" end) as $level
      | "::\($level) file=\($file | prop),title=\((.rule // "") | prop)::" + ("\($path): \(.message // "")" | data)'
    ;;
  *)
    echo "usage: summarize.sh [markdown|annotations]" >&2
    exit 2
    ;;
esac
