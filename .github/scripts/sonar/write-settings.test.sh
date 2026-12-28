#!/usr/bin/env bash
# Tests write-settings.sh on a small repository made here: which commit the settings are read from, what is added to
# them for a push and for a pull request, and that a refusal leaves no settings file.
#
# Run locally: bash .github/scripts/sonar/write-settings.test.sh
set -euo pipefail

# The locale of the runners. Without any, Bash on a Mac asks the system for one, which can crash it in a subshell.
export LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/write-settings.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0

# eq <case> <expected> <got>; has <case> <text> <where it must be>; sets <case> <key> <lines>: exit 0, and the file sets
# the key with exactly these lines; refused <case> <error>: exit 1, one command in the log, and no settings file
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
has() { if [[ "$3" == *"$2"* ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q in %q\n' "$@"; failed=1; fi; }
sets() { eq "$1" "0 $3" "$rc $(grep "^$2" "$file" 2>&1)"; }
refused() {
  eq "$1" "1 1 " "$rc $(grep -cE '^::|##\[' "$tmp/log") $(ls "$file" 2> /dev/null)"
  has "$1: says why" "::error::$2" "$(< "$tmp/log")"
}

# -- The repository ----------------------------------------------------------
# It does not depend on the git settings of whoever runs this. Every commit has a project key of its own, so the key in
# the written file tells which commit was read.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com \
  GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
tree="$tmp/tree"
git init -q -b main "$tree"

# commit <content of sonar-project.properties, with escapes> [<tag>…]: the new commit is in $sha
commit() {
  local tag
  printf '%b' "$1" > "$tree/sonar-project.properties"
  git -C "$tree" add sonar-project.properties
  git -C "$tree" commit -q --allow-empty -m test
  sha="$(git -C "$tree" rev-parse HEAD)"
  for tag in "${@:2}"; do git -C "$tree" tag "$tag"; done
}

git -C "$tree" commit -q --allow-empty -m test
empty="$(git -C "$tree" rev-parse HEAD)"
commit 'sonar.projectKey=untagged\n'
untagged="$sha"
commit 'sonar.projectKey=first\n' v1.2.0
first="$sha"
commit 'sonar.projectKey=release\nsonar.sources=src\n' 2.21.0
release="$sha"
commit 'sonar.projectKey=candidate\n' 2.22.0-rc1
candidate="$sha"
commit 'sonar.projectKey=default-branch\n' release-1 vnext
default="$sha"
commit 'sonar.projectKey=fork\nsonar.sources=other\n'
forked="$sha"
git -C "$tree" update-ref refs/remotes/origin/main "$default"
git -C "$tree" update-ref refs/remotes/origin/empty "$empty"

# links <case> <expected address, or nothing>: the output of the last run
links() { eq "$1" "0 ${2:+url=$2}" "$rc $(< "$tmp/output")"; }

# run <name=value|name…> starts the script for a push of $release, with output folders that do not exist yet; an
# argument changes a variable, or removes it when it has no value. Exit code in $rc, stdout and stderr in log.
start=(main)
run() {
  local change
  out="$(mktemp -d "$tmp/out.XXXXXX")"
  file="$out/settings/scan.properties"
  : > "$tmp/summary"
  : > "$tmp/output"
  set +e
  (
    set -e
    unset SONAR_PR_NUMBER SONAR_PR_BRANCH SONAR_PR_BASE SONAR_JDK_HOME
    export SONAR_TREE="$tree" SONAR_SETTINGS_FILE="$file" SONAR_WORK_DIR="$out/work" SONAR_TRUSTED=true \
      SONAR_EVENT=push SONAR_HEAD_SHA="$release" SONAR_DEFAULT_BRANCH=main SONAR_ORGANIZATION=example-org \
      GITHUB_REPOSITORY=example/widget GITHUB_STEP_SUMMARY="$tmp/summary" GITHUB_OUTPUT="$tmp/output"
    for change in "$@"; do
      if [[ "$change" == *=* ]]; then export "${change?}"; else unset "$change"; fi
    done
    "${start[@]}"
  ) > "$tmp/log" 2>&1
  rc=$?
  set -e
}

pull=(SONAR_EVENT=pull_request SONAR_PR_NUMBER=7 SONAR_PR_BRANCH=topic SONAR_PR_BASE=release/1.0)
fork=("${pull[@]}" SONAR_TRUSTED=false SONAR_HEAD_SHA="$forked")

# -- The whole file ----------------------------------------------------------
# owned <commit> prints the lines that this workflow adds for every analysis
owned() {
  cat << LINES
sonar.host.url=https://sonarcloud.io
sonar.organization=example-org
sonar.scm.revision=$1
sonar.qualitygate.wait=true
sonar.scanner.autoconfig.enabled=false
sonar.rust.clippy.enabled=false
sonar.working.directory=$out/work
LINES
}
pull_lines="sonar.pullrequest.key=7
sonar.pullrequest.branch=topic
sonar.pullrequest.base=release/1.0
sonar.pullrequest.provider=github
sonar.pullrequest.github.repository=example/widget"

run
eq "push, without any pull request value: the whole file" "0 sonar.projectKey=release
sonar.sources=src


$(owned "$release")
sonar.branch.name=main
sonar.projectVersion=2.21.0" "$rc $(< "$file")"
eq "push: the log has the commit and the version, not the file" "Settings of the repository: commit $release, code: own
Project version: 2.21.0" "$(< "$tmp/log")"
eq "push with a version: nothing in the step summary" "" "$(< "$tmp/summary")"
eq "the scanner's folder is created" "yes" "$([[ -d "$out/work" ]] && echo yes)"

run "${pull[@]}"
eq "own pull request: the whole file, without a version" "0 sonar.projectKey=release
sonar.sources=src


$(owned "$release")
$pull_lines" "$rc $(< "$file")"

run "${fork[@]}" SONAR_JDK_HOME=/opt/jdk-21
eq "fork pull request with a JDK: the whole file" "0 sonar.projectKey=default-branch


$(owned "$forked")
$pull_lines
sonar.sca.enabled=false
sonar.java.jdkHome=/opt/jdk-21" "$rc $(< "$file")"
eq "fork: the log has the commit of the default branch" \
  "Settings of the repository: commit $default, code: fork" "$(< "$tmp/log")"

run SONAR_JDK_HOME=
sets "no JDK: an empty SONAR_JDK_HOME adds no line" sonar.java.jdkHome ""

run
earlier="$file"
run SONAR_SETTINGS_FILE="$earlier" SONAR_HEAD_SHA="$first"
file="$earlier"
sets "a second run replaces the file" sonar.projectKey sonar.projectKey=first

# -- The address of the analysis ---------------------------------------------
site="https://sonarcloud.io/dashboard?id="
run
links "push: the default branch" "${site}release&branch=main"
run "${pull[@]}"
links "own pull request: its number" "${site}release&pullRequest=7"
run "${fork[@]}"
links "fork pull request: the project of the default branch" "${site}default-branch&pullRequest=7"
commit '#sonar.projectKey=a\nsonar.projectKey=b\n sonar.projectKey : my_org:c.d-1 \r\nsonar.projectKeys=e\n'
run "${pull[@]}" SONAR_HEAD_SHA="$sha"
links "the last project key counts, without the blanks around it" "${site}my_org:c.d-1&pullRequest=7"
for key in 'a b' 'a&id=b' '\\u0061' ''; do
  commit "sonar.projectKey=$key\n"
  run "${pull[@]}" SONAR_HEAD_SHA="$sha"
  links "no address for the project key '$key'" ""
done
run GITHUB_OUTPUT
eq "GITHUB_OUTPUT is optional" 0 "$rc"

# -- The commit that the repository's lines come from ------------------------
echo sonar.projectKey=checked-out > "$tree/sonar-project.properties"
run SONAR_HEAD_SHA="$forked"
sets "the checked-out file is not read" sonar.projectKey sonar.projectKey=fork

for trusted in SONAR_TRUSTED SONAR_TRUSTED= SONAR_TRUSTED=True; do
  run "${fork[@]}" "$trusted"
  sets "'$trusted' is a fork: settings of the default branch" sonar.projectKey sonar.projectKey=default-branch
  sets "'$trusted' is a fork: no dependency analysis" sonar.sca.enabled sonar.sca.enabled=false
done

git -C "$tree" tag origin/main "$forked"
git -C "$tree" branch origin/main "$forked"
run "${fork[@]}"
sets "a tag and a branch named origin/main are not the default branch" sonar.projectKey sonar.projectKey=default-branch

run SONAR_HEAD_SHA="$empty"
refused "own code without a settings file" "commit $empty must hold a sonar-project.properties"
run "${fork[@]}" SONAR_DEFAULT_BRANCH=empty
refused "default branch without a settings file, a fork that has one" \
  "commit $empty must hold a sonar-project.properties"
run "${fork[@]}" SONAR_DEFAULT_BRANCH=gone
refused "default branch that was not fetched" "the checkout must hold refs/remotes/origin/gone"
run SONAR_HEAD_SHA=0123456789abcdef0123456789abcdef01234567
refused "commit that was not fetched" "the checkout must hold 0123456789abcdef0123456789abcdef01234567"

commit '#sonar.projectKey=a\nsonar.sources=src\n'
run SONAR_HEAD_SHA="$sha"
refused "no project key" "sonar-project.properties must set sonar.projectKey"
commit 'sonar.projectKey=a\nsonar.modules=one,two\n'
run SONAR_HEAD_SHA="$sha"
refused "modules" "sonar-project.properties must not set sonar.modules"

# -- The repository's bytes, and what ends them ------------------------------
hex() { od -An -v -tx1 | tr -d ' \n'; }

# kept <case> <content, with escapes>: the file has exactly these bytes, two line breaks and then the first owned line
kept() {
  local expected got
  commit "$2"
  run SONAR_HEAD_SHA="$sha"
  expected="$(printf '%b\n\nsonar.host.url=' "$2" | hex)"
  got="$(hex < "$file" || true)"
  eq "$1" "0 $expected" "$rc ${got:0:${#expected}}"
}
kept "a file without a final line break" 'sonar.projectKey=a\nsonar.sources=src'
kept "a file that ends with a backslash" 'sonar.projectKey=a\nsonar.sources=src,\\'
kept "a file that ends with several line breaks" 'sonar.projectKey=a\n\n\n'
kept "a file in ISO 8859-1, with Windows line endings and a NUL" 'sonar.projectKey=a\r\nsonar.projectName=\xe9\0\r\n'

# finds <yes|no> <line, with escapes>…: whether has_key finds sonar.modules when the line is in a file
finds() {
  local line answer
  for line in "${@:2}"; do
    printf 'sonar.sources=src\n%b' "$line" > "$tmp/lines"
    if has_key "$tmp/lines" sonar.modules; then answer=yes; else answer=no; fi
    eq "has_key: '$line'" "$1" "$answer"
  done
}
finds yes 'sonar.modules=a' 'sonar.modules:a' 'sonar.modules a' 'sonar.modules\ta' 'sonar.modules = a' ' \tsonar.modules=a' \
  'sonar.modules' 'sonar.modules\nsonar.tests=test' 'sonar.modules\r\n' 'sonar.modules=\xe9\r\n'
finds no '' '#sonar.modules=a' ' # sonar.modules=a' '!sonar.modules=a' 'sonar.modulesX=a' 'sonar.modules.a=b' \
  'my.sonar.modules=a' 'sonar-modules=a' 'sonar.tests=sonar.modules=a'

# -- The version of a push ---------------------------------------------------
run SONAR_HEAD_SHA="$first"
sets "tag v1.2.0, while a later commit has a newer one" sonar.projectVersion sonar.projectVersion=v1.2.0
run SONAR_HEAD_SHA="$candidate"
sets "a release candidate is passed over for the older release" sonar.projectVersion sonar.projectVersion=2.21.0
run SONAR_HEAD_SHA="$default"
sets "tags release-1 and vnext are no releases" sonar.projectVersion sonar.projectVersion=2.21.0

none="Project version: none, no release tag is reachable from the analysed commit"
run SONAR_HEAD_SHA="$untagged"
sets "no release tag: no version" sonar.projectVersion ""
eq "no release tag: one line in the step summary" "$none" "$(< "$tmp/summary")"
has "no release tag: the log says so" "$none" "$(< "$tmp/log")"
run SONAR_HEAD_SHA="$untagged" GITHUB_STEP_SUMMARY
sets "no release tag and no step summary" sonar.scm.revision "sonar.scm.revision=$untagged"
run "${pull[@]}" SONAR_HEAD_SHA="$untagged"
eq "pull request without a release tag: nothing in the step summary" "0 " "$rc $(< "$tmp/summary")"

commit 'sonar.projectKey=a\nsonar.projectVersion=9\n'
run SONAR_HEAD_SHA="$sha"
sets "a version of the repository's own stays the only one" sonar.projectVersion sonar.projectVersion=9
eq "a version of the repository's own: only the log says so" "Project version: set by the repository" \
  "$(tail -n 1 "$tmp/log")$(< "$tmp/summary")"

commit 'sonar.projectKey=a\n' '3.0$x'
run SONAR_HEAD_SHA="$sha"
refused "release tag with an unusual character" "sonar.projectVersion must hold only"

# -- Values from outside -----------------------------------------------------
for name in SONAR_TREE SONAR_SETTINGS_FILE SONAR_WORK_DIR SONAR_EVENT SONAR_HEAD_SHA SONAR_DEFAULT_BRANCH \
  SONAR_ORGANIZATION GITHUB_REPOSITORY SONAR_PR_NUMBER SONAR_PR_BRANCH SONAR_PR_BASE; do
  run "${pull[@]}" "$name="
  refused "$name is empty" "$name must be set"
done
run "${pull[@]}" SONAR_PR_NUMBER
refused "pull request without a number" "SONAR_PR_NUMBER must be set"

for change in SONAR_EVENT=pull_request_target SONAR_HEAD_SHA=main SONAR_HEAD_SHA=0123456789ab SONAR_PR_NUMBER=7x \
  SONAR_PR_NUMBER=x7; do
  run "${pull[@]}" "$change"
  refused "malformed $change" "${change%%=*} must be"
done

# What a value may hold is the same for all of them: <variable>:<name in the message>
for pair in SONAR_EVENT:SONAR_EVENT SONAR_HEAD_SHA:SONAR_HEAD_SHA SONAR_PR_NUMBER:SONAR_PR_NUMBER \
  SONAR_DEFAULT_BRANCH:SONAR_DEFAULT_BRANCH SONAR_ORGANIZATION:sonar.organization \
  SONAR_WORK_DIR:sonar.working.directory SONAR_JDK_HOME:sonar.java.jdkHome SONAR_PR_BRANCH:sonar.pullrequest.branch \
  SONAR_PR_BASE:sonar.pullrequest.base GITHUB_REPOSITORY:sonar.pullrequest.github.repository; do
  for value in 'a\' 'a b' $'a\n::error::forged ##[error]forged'; do
    run "${pull[@]}" "${pair%%:*}=$value"
    refused "${pair%%:*} is $(shown "$value")" "${pair#*:} must"
  done
done

# -- The file itself ---------------------------------------------------------
start=(bash "$here/write-settings.sh")
run
sets "write-settings.sh as a file" sonar.projectVersion sonar.projectVersion=2.21.0
run SONAR_HEAD_SHA="$empty"
refused "write-settings.sh as a file: a refusal" "commit $empty must hold a sonar-project.properties"

if [[ "$failed" -ne 0 ]]; then echo "write-settings tests FAILED"; exit 1; fi
echo "All write-settings tests passed."
