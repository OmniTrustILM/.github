#!/usr/bin/env bash
# Starts the SonarScanner CLI on the analysed tree. The tree is data: the scanner starts in an empty folder outside it,
# so that it finds nothing of the tree in its working folder, and the runner takes nothing the scanner prints for a
# command. For the repository's own code the scanner keeps the runner's environment. For a fork it gets only the token,
# PATH, HOME and LANG, and its search path is a folder that holds only the tools which its own start script calls.
#
# Reads: SONAR_SCANNER_BIN (the scanner's start script), SONAR_SETTINGS_FILE, SONAR_TREE, SONAR_CWD (the folder to start
#        in), SONAR_TRUSTED (true for the repository's own code; every other value means a fork), SONAR_TOKEN
#        Only for a fork: SONAR_FORK_PATH and SONAR_FORK_HOME (the folders for its PATH and HOME), SONAR_FORK_TOOLS
#        (the tools in its PATH; default: basename dirname readlink sh uname)
# Writes: the folders SONAR_CWD, SONAR_FORK_PATH and SONAR_FORK_HOME, which must be missing or empty
# Exits with the scanner's exit code.
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# empty_folder <variable> <real path of the tree> creates the folder that the variable names when it is missing. It
# refuses one that holds something or lies inside the tree, by its real path, which neither a link nor .. can hide.
empty_folder() {
  local folder entry
  mkdir -p "${!1}" || fail "cannot create the folder of $1"
  folder="$(cd "${!1}" && pwd -P)" || fail "cannot enter the folder of $1"
  [[ "$folder/" != "${2%/}/"* ]] || fail "$1 must lie outside the tree"
  entry="$(cd "$folder" && find . -mindepth 1 -print -quit)" || fail "cannot read the folder of $1"
  [[ -z "$entry" ]] || fail "$1 must be an empty folder"
}

# make_fork_path <folder> links the tools of SONAR_FORK_TOOLS into the folder.
make_fork_path() {
  local tool path
  for tool in ${SONAR_FORK_TOOLS:-basename dirname readlink sh uname}; do
    path="$(type -P "$tool")" || fail "$(shown "$tool") of SONAR_FORK_TOOLS is not on the runner's path"
    ln -s "$path" "$1/$tool" || fail "cannot link $(shown "$tool") into the folder of SONAR_FORK_PATH"
  done
}

main() {
  local tree origin word code=0
  local -a start
  require_env SONAR_SCANNER_BIN SONAR_SETTINGS_FILE SONAR_TREE SONAR_CWD SONAR_TOKEN
  [[ -f "$SONAR_SCANNER_BIN" ]] || fail "SONAR_SCANNER_BIN must name an existing file"
  [[ -f "$SONAR_SETTINGS_FILE" ]] || fail "SONAR_SETTINGS_FILE must name an existing file"
  tree="$(cd "$SONAR_TREE" && pwd -P)" || fail "SONAR_TREE must name an existing folder"

  start=("$SONAR_SCANNER_BIN" "-Dproject.settings=$SONAR_SETTINGS_FILE" "-Dsonar.projectBaseDir=$SONAR_TREE")
  if [[ "${SONAR_TRUSTED:-}" == true ]]; then
    origin="the repository's own code"
  else
    origin="a fork"
    require_env SONAR_FORK_PATH SONAR_FORK_HOME
    # env takes a command with = in it for one more variable, and then prints them all.
    [[ "$SONAR_SCANNER_BIN" != *=* ]] || fail "SONAR_SCANNER_BIN must not contain ="
    empty_folder SONAR_FORK_PATH "$tree"
    make_fork_path "$SONAR_FORK_PATH"
    empty_folder SONAR_FORK_HOME "$tree"
    # With -S, env itself puts the value in place of ${SONAR_TOKEN}. The value must not be an argument, because every
    # user of a machine can read the arguments of its programs. Some versions of env take the text only joined to -S.
    start=(env -i '-SSONAR_TOKEN=${SONAR_TOKEN}' PATH="$SONAR_FORK_PATH" HOME="$SONAR_FORK_HOME" LANG=C.UTF-8
      "${start[@]}")
  fi
  # Comes after the other folders, so that none of them can be in it.
  empty_folder SONAR_CWD "$tree"
  cd "$SONAR_CWD" || fail "cannot enter the folder of SONAR_CWD"

  # This one is for this script only; the scanner takes every variable named SONAR_SCANNER_… for a setting of its own.
  export -n SONAR_SCANNER_BIN
  printf -v word '%08x%08x%08x%08x' "$SRANDOM" "$SRANDOM" "$SRANDOM" "$SRANDOM"
  echo "Starting the scanner for $origin"
  echo "::stop-commands::$word"
  "${start[@]}" 2>&1 || code=$?
  # The line break in front ends a last line that the scanner left open.
  printf '\n::%s::\n' "$word"
  echo "The scanner ended with exit code $code"
  return "$code"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
