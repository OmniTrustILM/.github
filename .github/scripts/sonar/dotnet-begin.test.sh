#!/usr/bin/env bash
# Tests dotnet-begin.sh with a fake scanner on a small repository made here: the arguments, the folder it starts in,
# which commit the settings file is read from, and that a refusal starts nothing.
#
# Run locally: bash .github/scripts/sonar/dotnet-begin.test.sh
set -euo pipefail

export SONAR_TOKEN=fake-token LANG=C.UTF-8
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com \
  GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/dotnet-begin.sh"

tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
failed=0
runs=0

# eq <case> <expected> <got>; refused <case> <error>: exit 1, and the scanner was not started
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
refused() {
  eq "$1" "1 " "$rc $(cat "$tmp/started" 2> /dev/null)"
  if grep -qF -- "::error::$2" "$tmp/errors"; then echo "ok   $1: why"; else echo "FAIL $1: why"; failed=1; fi
}

# commit <text of the settings file>: the new commit is in $sha
tree="$tmp/tree"
git init -q -b main "$tree"
commit() {
  echo "$1" > "$tree/SonarQube.Analysis.xml"
  git -C "$tree" add .
  git -C "$tree" commit -q -m test
  sha="$(git -C "$tree" rev-parse HEAD)"
}
git -C "$tree" commit -q --allow-empty -m test
empty="$(git -C "$tree" rev-parse HEAD)"
commit '<own/>'
own="$sha"
git -C "$tree" tag 1.4.0
commit '<default/>'
git -C "$tree" update-ref refs/remotes/origin/main "$sha"
commit '<fork/>'
forked="$sha"
echo '<changed after the checkout/>' > "$tree/SonarQube.Analysis.xml"

cat > "$tmp/scanner" <<FAKE
#!/bin/sh
{ pwd -P; printf '%s\n' "\$@"; } > "$tmp/started"
echo "::error::from the scanner"
exit \${FAKE_EXIT:-0}
FAKE
chmod +x "$tmp/scanner"

# run <name=value…> starts the script for a push of $own. Exit code in $rc, the folder of the run in $work.
run() {
  local setting
  work="$tmp/run $((++runs))"
  rm -f "$tmp/started"
  set +e
  (
    set -e
    export SONAR_DOTNET_BIN="$tmp/scanner" SONAR_TREE="$tree" SONAR_CWD="$work/cwd" \
      SONAR_SETTINGS_FILE="$work/settings/file.xml" SONAR_TRUSTED=true SONAR_EVENT=push SONAR_HEAD_SHA="$own" \
      SONAR_DEFAULT_BRANCH=main SONAR_ORGANIZATION=example-org SONAR_PROJECT_KEY=example_widget \
      GITHUB_REPOSITORY=example/widget
    for setting in "$@"; do export "${setting?}"; done
    main
  ) > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
}
pull=(SONAR_EVENT=pull_request SONAR_PR_NUMBER=7 SONAR_PR_BRANCH=topic SONAR_PR_BASE=main)

# arguments <commit> <further lines>: what the scanner notes
arguments() {
  cat << LINES
$work/cwd
begin
/k:example_widget
/o:example-org
/s:$work/settings/file.xml
/d:sonar.projectBaseDir=$tree
/d:sonar.cs.opencover.reportsPaths=$tree/**/coverage.opencover.xml
/d:sonar.host.url=https://sonarcloud.io
/d:sonar.scm.revision=$1
/d:sonar.qualitygate.wait=true
/d:sonar.scanner.autoconfig.enabled=false
/d:sonar.rust.clippy.enabled=false
$2
/d:sonar.token=fake-token
LINES
}
pull_lines="/d:sonar.pullrequest.key=7
/d:sonar.pullrequest.branch=topic
/d:sonar.pullrequest.base=main
/d:sonar.pullrequest.provider=github
/d:sonar.pullrequest.github.repository=example/widget"

run
eq "push: folder and arguments, with the release as version" "$(arguments "$own" "/d:sonar.branch.name=main
/v:1.4.0")" "$(< "$tmp/started")"
eq "push: the settings of the analysed commit" "0 <own/>" "$rc $(< "$work/settings/file.xml")"
word="$(sed -n 's/^::stop-commands:://p' "$tmp/log")"
eq "what the scanner prints is no command" "::stop-commands::$word
::error::from the scanner

::$word::
The scanner ended with exit code 0" "$(sed -n '/^::stop/,$p' "$tmp/log")"
eq "the token is not in the log" "" "$(cat "$tmp/log" "$tmp/errors" | grep -F fake-token)"

run "${pull[@]}"
eq "own pull request: arguments" "$(arguments "$own" "$pull_lines")" "$(< "$tmp/started")"
run "${pull[@]}" SONAR_TRUSTED=false SONAR_HEAD_SHA="$forked"
eq "fork: arguments" "$(arguments "$forked" "$pull_lines
/d:sonar.sca.enabled=false")" "$(< "$tmp/started")"
eq "fork: the settings of the default branch" "0 <default/>" "$rc $(< "$work/settings/file.xml")"

git -C "$tree" tag -d 1.4.0 > /dev/null
run
eq "push without a release: no version" "0 " "$rc $(grep '^/v:' "$tmp/started")"
git -C "$tree" tag '1.5.0;x' "$own"
run
refused "a release tag with an unusual name" "the release tag has an unusual name"
git -C "$tree" tag -d '1.5.0;x' > /dev/null

run SONAR_PROJECT_KEY=example:widget
eq "a project key may have a colon" "0 /k:example:widget" "$rc $(grep '^/k:' "$tmp/started")"

run FAKE_EXIT=3
eq "the scanner's exit code comes back" "3" "$rc"

# The tree of a Windows runner has backslashes; here that is one odd folder name.
mv "$tree" "$tmp/D:\\a"
run SONAR_TREE="$tmp/D:\\a"
eq "Windows: the pattern of the reports has backslashes only" \
  "/d:sonar.cs.opencover.reportsPaths=${tmp//\//\\}\\D:\\a\\**\\coverage.opencover.xml" \
  "$(grep reportsPaths "$tmp/started")"
mv "$tmp/D:\\a" "$tree"

for name in SONAR_DOTNET_BIN SONAR_CWD SONAR_PROJECT_KEY SONAR_TOKEN SONAR_TREE SONAR_EVENT; do
  run "$name="
  refused "$name is empty" "$name must be set"
done
for name in "SONAR_PROJECT_KEY=a b" "SONAR_PROJECT_KEY=:" "SONAR_ORGANIZATION=a:b"; do
  run "$name"
  refused "$name" "the project key and the organization must hold only"
done
run SONAR_TREE="$tmp/missing"
refused "no tree" "SONAR_TREE must name an existing folder"
run SONAR_HEAD_SHA="$empty"
refused "a commit without the settings file" "commit $empty must hold a SonarQube.Analysis.xml"
run SONAR_CWD="$tree/new"
refused "SONAR_CWD lies inside the tree" "SONAR_CWD must lie outside the tree"
run SONAR_SETTINGS_FILE="$tmp/scanner/x"
refused "the settings folder cannot be created" "cannot create the folder of"
run "${pull[@]}" SONAR_PR_BRANCH="a b"
refused "an unusual branch" "sonar.pullrequest.branch must hold only"

if [[ "$failed" -ne 0 ]]; then echo "dotnet-begin tests FAILED"; exit 1; fi
echo "All dotnet-begin tests passed."
