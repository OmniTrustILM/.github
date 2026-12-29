#!/usr/bin/env bash
# Tests run-scanner.sh with a fake scanner: where it is started, with which arguments and in which environment, that its
# output lies between the lines that stop and resume the runner's commands, and that a refusal starts nothing.
#
# Run locally: bash .github/scripts/sonar/run-scanner.test.sh
set -euo pipefail

# Comes first, so that a real token of the caller's shell reaches neither the fake scanner nor a file.
export SONAR_TOKEN=fake-token
# The locale of the runners.
export LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/run-scanner.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0
runs=0
tree="$tmp/the tree"
mkdir -p "$tree/empty" "$tmp/empty cwd" "$tmp/empty tools" "$tmp/empty home"
touch "$tmp/the settings"
ln -s "$tree" "$tmp/link to the tree"

# eq <case> <expected> <got>; has <case> <text> <where it must be>
# refused <case> <error>: exit 1, the scanner was not started, and nothing was printed, so no stop line either
# started <case> <folder>: exit 0, and the scanner was started in this folder with its two arguments
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
has() { if [[ "$3" == *"$2"* ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q in %q\n' "$@"; failed=1; fi; }
refused() { eq "$1" "1 " "$rc $(cat "$tmp/started" "$tmp/log")"; has "$1: why" "::error::$2" "$(< "$tmp/errors")"; }
started() {
  eq "$1" "0 $(cd "$2" && pwd -P)
-Dproject.settings=$tmp/the settings
-Dsonar.projectBaseDir=$tree" "$rc $(< "$tmp/started")"
}

# scanner <commands> writes the fake scanner: it notes its folder and its arguments, then runs the commands. Like the
# real one, it finds its shell on the search path. A fork's path holds only SONAR_FORK_TOOLS, so whatever else it calls
# is built into the shell.
scanner() {
  cat > "$tmp/the scanner" <<FAKE
#!/usr/bin/env sh
tmp="$tmp"
{ pwd -P; printf '%s\n' "\$@"; } > "\$tmp/started"
$1
FAKE
  chmod +x "$tmp/the scanner"
}

# run <name=value|name…> starts the scanner for a fork, in folders that do not exist yet. An argument changes a
# variable, or removes it when it has no value. Exit code in $rc, stdout in log, stderr in errors, random word in $word.
entry=(main)
run() {
  local setting
  work="$tmp/run $((++runs))"
  : > "$tmp/started"
  set +e
  (
    set -e
    export SONAR_SCANNER_BIN="$tmp/the scanner" SONAR_SETTINGS_FILE="$tmp/the settings" SONAR_TREE="$tree" \
      SONAR_CWD="$work/the cwd" SONAR_TRUSTED=false SONAR_FORK_PATH="$work/the tools" SONAR_FORK_HOME="$work/the home" \
      GITHUB_TOKEN=runner SONAR_SCANNER_OPTS=runner SONARQUBE_SCANNER_PARAMS=runner
    unset SONAR_FORK_TOOLS
    for setting in "$@"; do
      if [[ "$setting" == *=* ]]; then export "${setting?}"; else unset "$setting"; fi
    done
    "${entry[@]}"
  ) > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
  word="$(sed -n 's/^::stop-commands:://p' "$tmp/log")"
  cat "$tmp/log" "$tmp/errors" >> "$tmp/all"
}
own=(SONAR_TRUSTED=true SONAR_FORK_PATH SONAR_FORK_HOME)

eq "no program can ask GitHub for an identity token" "" "$(ACTIONS_ID_TOKEN_REQUEST_URL=url ACTIONS_ID_TOKEN_REQUEST_TOKEN=token \
  bash -c 'source "$1/lib.sh"; env | grep ACTIONS_ID_TOKEN_REQUEST || true' _ "$here")"

# printed: the log, with WORD in place of the random word
printed() { local text; text="$(< "$tmp/log")"; echo "${text//"$word"/WORD}"; }

# -- A fork ------------------------------------------------------------------
scanner 'echo "$(basename /a/b) $(dirname /a/b) $(readlink "$tmp/link to the tree") $(sh -c "echo sh") $(uname -m)"'
run
started "fork: starts in SONAR_CWD with two arguments, the folders did not exist" "$work/the cwd"
eq "fork: its PATH holds five tools" $'basename\ndirname\nreadlink\nsh\nuname' "$(ls -A "$work/the tools")"
has "fork: the scanner finds the five by name, and they work" "b /a $tree sh $(uname -m)" "$(< "$tmp/log")"

scanner 'exit 0'
run SONAR_FORK_TOOLS="sh echo"
eq "SONAR_FORK_TOOLS replaces the five" $'0 echo\nsh' "$rc $(ls -A "$work/the tools")"
eq "SONAR_FORK_TOOLS may name a tool that the shell has built in" "it works" "$("$work/the tools/echo" it works)"
run SONAR_FORK_TOOLS="basename no-such-tool"
refused "a tool the runner does not have" "no-such-tool of SONAR_FORK_TOOLS is not on the runner's path"

run SONAR_CWD="$tmp/empty cwd" SONAR_FORK_PATH="$tmp/empty tools" SONAR_FORK_HOME="$tmp/empty home"
started "fork: takes empty folders that exist" "$tmp/empty cwd"

# This env stands first on the script's path and notes its arguments.
mkdir "$tmp/bin"
cat > "$tmp/bin/env" <<FAKE
#!/bin/sh
printf '%s\n' "\$@" > "$tmp/arguments of env"
exec /usr/bin/env "\$@"
FAKE
chmod +x "$tmp/bin/env"
run PATH="$tmp/bin:$PATH"
has "fork: env gets the path of the scanner as an argument" "$tmp/the scanner" "$(< "$tmp/arguments of env")"
eq "fork: env does not get the token as an argument" "" "$(grep -F fake-token "$tmp/arguments of env")"
eq "fork: env gets -S joined to its text" '-SSONAR_TOKEN=${SONAR_TOKEN}' "$(grep '^-S' "$tmp/arguments of env")"

# This fake is no shell, because a shell adds variables of its own. Two inherited variables have names that Bash cannot
# hold, but passes on.
cat > "$tmp/the scanner" <<FAKE
#!$(type -P perl)
open(my \$file, '>', '$tmp/environment') or die;
print \$file map { "\$_=\$ENV{\$_}\n" } sort keys %ENV;
FAKE
entry=(/usr/bin/env a-b=runner 'BASH_FUNC_x%%=() { :; }' bash "$here/run-scanner.sh")
run
eq "fork: the whole environment" "0 HOME=$work/the home
LANG=C.UTF-8
PATH=$work/the tools
SONAR_TOKEN=fake-token" "$rc $(< "$tmp/environment")"
odd=$' fake-token "a" \'b\' $HOME ${HOME} \\n # %s '
run SONAR_TOKEN="$odd"
eq "fork: a token of odd characters arrives unchanged" "0 $odd" "$rc $(sed -n 's/^SONAR_TOKEN=//p' "$tmp/environment")"
entry=(main)

scanner 'echo "GITHUB_TOKEN: ${GITHUB_TOKEN-not set}, SONAR_SCANNER_BIN: ${SONAR_SCANNER_BIN-not set}"'
for setting in SONAR_TRUSTED SONAR_TRUSTED= SONAR_TRUSTED=TRUE; do
  run "$setting"
  has "$setting means a fork" "GITHUB_TOKEN: not set" "$(< "$tmp/log")"
done

# -- The repository's own code -----------------------------------------------
run "${own[@]}"
started "own code: same folder and arguments, needs no variable of a fork" "$work/the cwd"
has "own code: keeps the runner's environment" "GITHUB_TOKEN: runner" "$(< "$tmp/log")"
has "own code: SONAR_SCANNER_BIN is not passed on" "SONAR_SCANNER_BIN: not set" "$(< "$tmp/log")"

# -- What the scanner prints -------------------------------------------------
scanner 'echo "::set-output name=x::y"; echo "::error::z" >&2; printf "a last line without an end"'
for mode in "false a fork" "true the repository's own code"; do
  run SONAR_TRUSTED="${mode%% *}"
  eq "output for ${mode#* }: all of it between the stop and the resume line" "Starting the scanner for ${mode#* }
::stop-commands::WORD
::set-output name=x::y
::error::z
a last line without an end
::WORD::
The scanner ended with exit code 0" "$(printed)"
  eq "output for ${mode#* }: nothing on stderr" "" "$(< "$tmp/errors")"
done
last="$word"
run
eq "the random word has 32 hexadecimal characters" "32 " "${#word} ${word//[0-9a-f]/}"
eq "the random word is new in every run" "new" "$([[ "$word" == "$last" ]] || echo new)"

# -- Its exit code -----------------------------------------------------------
for code in 0 1 3 126 127; do
  scanner "exit $code"
  case "$code" in
    126) chmod -x "$tmp/the scanner" ;;
    127) echo '#!/no/such/shell' > "$tmp/the scanner" ;;
  esac
  run
  eq "exit code $code comes back after the resume line, with nothing on stderr" "$code ::WORD::
The scanner ended with exit code $code" "$rc $(cat "$tmp/errors")$(printed | tail -n 2)"
done
scanner 'exit 3'
run "${own[@]}"
eq "own code: exit code 3 comes back after the resume line" "3 ::WORD::" "$rc $(printed | grep '^::WORD')"

# -- Refusals ----------------------------------------------------------------
scanner 'exit 0'
for name in SONAR_SCANNER_BIN SONAR_SETTINGS_FILE SONAR_TREE SONAR_CWD SONAR_TOKEN SONAR_FORK_PATH SONAR_FORK_HOME; do
  run "$name="
  refused "$name is empty" "$name must be set"
done
for name in SONAR_SCANNER_BIN SONAR_SETTINGS_FILE SONAR_TREE; do
  run "$name=$tmp/missing"
  refused "$name does not exist" "$name must name an existing"
done
mkdir "$tmp/a=b"
cp "$tmp/the scanner" "$tmp/a=b/scanner"
run SONAR_SCANNER_BIN="$tmp/a=b/scanner"
refused "a scanner's path that env would take for a variable" "SONAR_SCANNER_BIN must not contain ="

for name in SONAR_CWD SONAR_FORK_PATH SONAR_FORK_HOME; do
  for file in visible .hidden; do
    mkdir "$tmp/$name with $file"
    touch "$tmp/$name with $file/$file"
    run "$name=$tmp/$name with $file"
    refused "$name holds the file $file" "$name must be an empty folder"
    eq "$name holds the file $file: left as it was" "$file" "$(ls -A "$tmp/$name with $file")"
  done
  run "$name=$tree/empty"
  refused "$name lies inside the tree" "$name must lie outside the tree"
done
mkdir "$tmp/line break"
touch "$tmp/line break/"$'\n'
run SONAR_CWD="$tmp/line break"
refused "SONAR_CWD holds a file whose name is a line break" "SONAR_CWD must be an empty folder"
for name in SONAR_CWD SONAR_FORK_HOME; do
  run "$name=$tmp/$name with tools" SONAR_FORK_PATH="$tmp/$name with tools"
  refused "$name is the folder of the tools" "$name must be an empty folder"
done
run SONAR_CWD="$tmp/the settings/cwd"
refused "SONAR_CWD cannot be created" "cannot create the folder of SONAR_CWD"

for folder in "$tree/new" "$tmp/link to the tree/empty" "$tmp/empty cwd/../the tree/empty"; do
  run SONAR_CWD="$folder"
  refused "SONAR_CWD is '${folder#"$tmp/"}'" "SONAR_CWD must lie outside the tree"
done
run SONAR_TREE="$tree/empty" SONAR_CWD="$tree/empty"
refused "SONAR_CWD is the tree" "SONAR_CWD must lie outside the tree"
run SONAR_TREE="$tmp/link to the tree" SONAR_CWD="$tree/empty"
refused "SONAR_CWD lies inside a tree given by a link" "SONAR_CWD must lie outside the tree"
run SONAR_TREE=/ "${own[@]}"
refused "the tree is the root folder" "SONAR_CWD must lie outside the tree"
run SONAR_CWD="$tree-cwd"
started "SONAR_CWD is a neighbour whose name starts like the tree's" "$tree-cwd"

# -- The file itself ---------------------------------------------------------
entry=(bash "$here/run-scanner.sh")
scanner 'exit 3'
run
eq "run-scanner.sh as a file: the scanner's exit code" "3 ::WORD::" "$rc $(printed | grep '^::WORD')"
run SONAR_TOKEN=
refused "run-scanner.sh as a file: refuses an empty token" "SONAR_TOKEN must be set"

eq "the token is in no output of all these runs" "" "$(grep -F fake-token "$tmp/all")"

if [[ "$failed" -ne 0 ]]; then echo "run-scanner tests FAILED"; exit 1; fi
echo "All run-scanner tests passed."
