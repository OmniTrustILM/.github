#!/usr/bin/env bash
# Ends an analysis with the SonarScanner for .NET: sends the results of the build to SonarCloud and waits for the quality
# gate. It starts in the folder outside the tree that the scanner began in. For the repository's own code the scanner
# keeps the runner's environment. For a fork it gets only PATH, HOME, LANG and DOTNET_ROOT, and its search path holds
# only a few tools.
#
# Reads: SONAR_DOTNET_BIN (the scanner), SONAR_TREE, SONAR_CWD (the folder in which dotnet-begin.sh started it),
#        SONAR_TRUSTED (true for the repository's own code; every other value means a fork), SONAR_TOKEN
#        Only for a fork: SONAR_FORK_PATH (the folder for its PATH, missing or empty), SONAR_FORK_TOOLS (see
#        run-scanner.sh), DOTNET_ROOT, HOME
# Exits with the scanner's exit code.
set -euo pipefail

folder="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=/dev/null
source "$folder/lib.sh"
# shellcheck source=/dev/null
source "$folder/run-scanner.sh"

main() {
  local tree code=0
  local -a start
  require_env SONAR_DOTNET_BIN SONAR_TREE SONAR_CWD SONAR_TOKEN
  tree="$(cd "$SONAR_TREE" && pwd -P)" || fail "SONAR_TREE must name an existing folder"
  # The scanner takes the token only as an argument. A fork's build, which could read it, has ended with its container.
  start=("$SONAR_DOTNET_BIN" end "/d:sonar.token=$SONAR_TOKEN")
  if [[ "${SONAR_TRUSTED:-}" != true ]]; then
    require_env SONAR_FORK_PATH DOTNET_ROOT HOME
    [[ "$SONAR_DOTNET_BIN" != *=* ]] || fail "SONAR_DOTNET_BIN must not contain ="
    empty_folder SONAR_FORK_PATH "$tree"
    make_fork_path "$SONAR_FORK_PATH"
    start=(env -i PATH="$SONAR_FORK_PATH" HOME="$HOME" LANG=C.UTF-8 DOTNET_ROOT="$DOTNET_ROOT" "${start[@]}")
  fi
  cd "$SONAR_CWD" || fail "cannot enter the folder of SONAR_CWD"
  MSYS2_ARG_CONV_EXCL='*' run_as_text "${start[@]}" || code=$?
  echo "The scanner ended with exit code $code"
  return "$code"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
