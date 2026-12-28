#!/usr/bin/env bash
# Tests collect.sh in a workspace of its own: which artifact names and patterns it takes, what it writes for the upload,
# and that a refusal changes nothing.
#
# Run locally: bash .github/actions/sonar-inputs/collect.test.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/collect.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
failed=0

# eq <case> <expected> <got>
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }

# The files that a pattern must not reach exist, so a missing check would let the pattern through.
ws="$tmp/work space"
for file in coverage.out a..b b a/c reports/unit.xml "unit tests/all reports.xml" mod/deep/target/classes/A.class \
  build/B.class C:/abs .coverage .reports/x.xml .github/x.xml sub/.hidden/x.xml .git/config sub/.GIT/config \
  dots/.only 'win\.hidden\x.xml' '!x' '#x' '~'; do
  mkdir -p "$ws/$(dirname "$file")"
  echo data > "$ws/$file"
done
mkdir "$ws/empty"
echo data > "$tmp/x"

run=(main)
workspace="$ws"
output="$tmp/output"

# collect <paths> [name]: runs the script with an output file that holds a line already; sets rc.
collect() {
  echo "earlier=1" > "$tmp/output"
  set +e
  (
    set -e
    export INPUT_PATHS="$1" INPUT_NAME="${2-sonar-input}" GITHUB_WORKSPACE="$workspace" GITHUB_OUTPUT="$output"
    "${run[@]}"
  ) > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
}

# paths_output prints the value of paths as the runner reads it: the lines after paths<<delimiter, up to the delimiter.
paths_output() {
  local line delimiter=""
  while IFS= read -r line; do
    if [[ -z "$delimiter" ]]; then
      [[ "$line" != "paths<<"* ]] || delimiter="${line#"paths<<"}"
    elif [[ "$line" == "$delimiter" ]]; then
      return 0
    else
      printf '%s\n' "$line"
    fi
  done < "$tmp/output"
  echo "(no end of the value)"
}

# snapshot prints a checksum of everything in the workspace: names, contents, links and times.
snapshot() { tar -cf - -C "$ws" . | cksum; }

# accepted <case> <paths> <lines> [name]: exit 0 without an error, the marker, and the lines as the value of paths.
accepted() {
  collect "$2" "${4-sonar-input}"
  eq "$1" "0 marker:1 paths:$3" "$rc marker:$(cat "$ws/sonar-input.txt") paths:$(paths_output)$(cat "$tmp/errors")"
  rm -f "$ws/sonar-input.txt"
}

# refused <case> <message> <paths> [name]: exit 1 with this error alone, the workspace and the output as they were.
refused() {
  local before state="changed"
  before="$(snapshot)"
  collect "$3" "${4-sonar-input}"
  [[ "$(snapshot)" != "$before" ]] || state="unchanged"
  eq "$1" "1 unchanged earlier=1 ::error::$2" "$rc $state $(cat "$tmp/output" "$tmp/log") $(cat "$tmp/errors")"
}

# -- Artifact names ------------------------------------------------------------
accepted "name sonar-input" coverage.out $'coverage.out\nsonar-input.txt' sonar-input
accepted "name sonar-input-lint" coverage.out $'coverage.out\nsonar-input.txt' sonar-input-lint
for name in "" inputs my-sonar-input "sonar-input x" $'sonar-input\nx'; do
  shown="$(printf '%q' "$name")"
  refused "name refused: $shown" 'the artifact name must match ^sonar-input[A-Za-z0-9._-]*$, got '"$shown" \
    coverage.out "$name"
done

# -- Patterns refused by their text --------------------------------------------
refused "no pattern" "no file pattern given; list one per line" ""
refused "only blank lines" "no file pattern given; list one per line" $'\n  \n\t\r\n\r\n'
absolute="is absolute; patterns start at the repository root"
for pattern in /abs C:/abs d:reports; do
  refused "absolute: $pattern" "pattern $pattern $absolute" "$pattern"
done
for pattern in '!x' '#x' '~'; do
  refused "special start: $pattern" "pattern $(printf '%q' "$pattern") starts with !, # or ~; list only files to add" \
    "$pattern"
done
component="has a .. or .git component"
for pattern in ../x a/../b a/.. .git/config sub/.GIT/config; do
  refused "component: $pattern" "pattern $pattern $component" "$pattern"
done
refused "absolute with a backslash" "pattern \\\\abs $absolute" '\abs'
refused "component between backslashes" "pattern a\\\\..\\\\b $component" 'a\..\b'
refused "component after a byte that is not UTF-8" "pattern \$'\\377/../x' $component" $'\xff/../x'

# -- Patterns without a file to hand over --------------------------------------
nothing="matches no file; hidden files and folders are not handed over"
for pattern in missing.xml empty .coverage .reports .reports/x.xml .github/x.xml sub/.hidden/x.xml sub dots; do
  refused "no file: $pattern" "pattern $pattern $nothing" "$pattern"
done
refused "no file: a wildcard without a match" "pattern reports/\\*.json $nothing" 'reports/*.json'
refused "no file: a wildcard in a hidden folder" "pattern .reports/\\*.xml $nothing" '.reports/*.xml'
refused "no file: a wildcard that finds .git" "pattern .gi\\?/config $nothing" '.gi?/config'
refused "no file: a hidden part between backslashes" "pattern win\\\\.hidden\\\\x.xml $nothing" 'win\.hidden\x.xml'
refused "no file: the second of three patterns" "pattern missing/\\*.xml $nothing" \
  $'coverage.out\nmissing/*.xml\nreports/*.xml'
refused "a command as a pattern is not run" "pattern \\\$\\(touch\\ pwned\\) $nothing" '$(touch pwned)'
refused "a command as an array index is not run" "pattern \\[\\\$\\(touch\\ pwned\\)\\]=1 $nothing" '[$(touch pwned)]=1'

# -- Patterns with a file ------------------------------------------------------
accepted "two dots inside a name" a..b $'a..b\nsonar-input.txt'
accepted "a leading ./" ./coverage.out $'./coverage.out\nsonar-input.txt'
accepted "a wildcard with one match" 'reports/*.xml' $'reports/*.xml\nsonar-input.txt'
accepted "** finds a nested folder" '**/target/classes' $'**/target/classes\nsonar-input.txt'
accepted "** finds a folder at the top" '**/build' $'**/build\nsonar-input.txt'
accepted "a folder with files further down" mod $'mod\nsonar-input.txt'
accepted "blanks inside a pattern" $'unit tests/all reports.xml\nunit tests/*.xml' \
  $'unit tests/all reports.xml\nunit tests/*.xml\nsonar-input.txt'
accepted "blank lines, padding and carriage returns" $'\n  reports/*.xml \t\r\n\r\n   \n\tcoverage.out\r\n' \
  $'reports/*.xml\ncoverage.out\nsonar-input.txt'

# -- The marker ----------------------------------------------------------------
collect coverage.out
eq "the marker is 1 and a line break" $'1\n.' "$(cat "$ws/sonar-input.txt"; echo .)"
accepted "the marker of an earlier handoff" coverage.out $'coverage.out\nsonar-input.txt'
reserved="the name is reserved for the marker of the upload"
for content in "" 1 $'1\n\n' $'1\r\n' $'report\n'; do
  printf '%s' "$content" > "$ws/sonar-input.txt"
  refused "another file in place of the marker: $(printf '%q' "$content")" \
    "sonar-input.txt is there already with other content; $reserved" coverage.out
done
echo 1 > "$ws/right"
for target in right nowhere; do
  ln -sf "$target" "$ws/sonar-input.txt"
  refused "a link in place of the marker: $target" "sonar-input.txt is a link; $reserved" coverage.out
done
rm "$ws/sonar-input.txt"

# -- The output and the log ----------------------------------------------------
collect $'coverage.out\nreports/*.xml' sonar-input-lint
first="$(sed -n 's/^paths<<//p' "$tmp/output")"
eq "the output follows the earlier line" \
  $'earlier=1\npaths<<'"$first"$'\ncoverage.out\nreports/*.xml\nsonar-input.txt\n'"$first" "$(cat "$tmp/output")"
eq "the delimiter has 32 digits" "32 " "${#first} ${first//[0-9a-f]/}"
eq "one log line with name and count" "Patterns handed over as the artifact sonar-input-lint: 2" "$(cat "$tmp/log")"
collect coverage.out
second="$(sed -n 's/^paths<<//p' "$tmp/output")"
eq "each run has its own delimiter" "different" "$([[ "$first" == "$second" ]] || echo different)"
echo data > "$ws/$first"
accepted "a pattern that is an earlier delimiter" "$first"$'\ncoverage.out' "$first"$'\ncoverage.out\nsonar-input.txt'
output="$tmp" collect coverage.out
eq "an output that cannot be written" "1 " "$rc $(cat "$tmp/log")"
rm "$ws/sonar-input.txt"

# -- The runner's variables ----------------------------------------------------
workspace="" refused "no workspace" "GITHUB_WORKSPACE and GITHUB_OUTPUT must be set" coverage.out
output="" refused "no output file" "GITHUB_WORKSPACE and GITHUB_OUTPUT must be set" coverage.out
workspace="$tmp/none" refused "a missing workspace" "cannot enter the workspace $tmp/none" coverage.out

# -- The calling shell and the file itself -------------------------------------
options="$(
  export INPUT_PATHS='**/target/classes' INPUT_NAME=sonar-input GITHUB_WORKSPACE="$ws" GITHUB_OUTPUT="$tmp/output"
  before="$BASHOPTS $SHELLOPTS $IFS"
  main > /dev/null
  [[ "$BASHOPTS $SHELLOPTS $IFS" != "$before" ]] || echo unchanged
)"
eq "the options of the calling shell" "unchanged" "$options"
rm "$ws/sonar-input.txt"
run=(bash "$here/collect.sh")
accepted "the file itself" coverage.out $'coverage.out\nsonar-input.txt'
refused "the file itself refuses" "pattern missing.xml $nothing" missing.xml

if [[ "$failed" -ne 0 ]]; then echo "collect tests FAILED"; exit 1; fi
echo "All collect tests passed."
