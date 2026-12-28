#!/usr/bin/env bash
# Starts an analysis with the SonarScanner for .NET. This first of its three steps gets the quality profile and the
# analysers from SonarCloud, for the compiler to use in the build. It needs the token and runs no code of the repository.
#
# The scanner starts in an empty folder outside the tree and keeps its files there. The settings are the repository's
# own SonarQube.Analysis.xml, read from git like the settings of the other scanner, and those that this workflow owns.
# The owned ones are arguments, which win over the file.
#
# Reads: SONAR_DOTNET_BIN (the scanner), SONAR_CWD (the folder to start in, missing or empty), SONAR_PROJECT_KEY,
#        SONAR_TOKEN and what write-settings.sh reads, except SONAR_WORK_DIR and SONAR_JDK_HOME
# Writes: SONAR_CWD; SONAR_SETTINGS_FILE, the repository's file
# Exits with the scanner's exit code.
set -euo pipefail

folder="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=/dev/null
source "$folder/lib.sh"
# shellcheck source=/dev/null
source "$folder/write-settings.sh"
# shellcheck source=/dev/null
source "$folder/run-scanner.sh"

main() {
  local tree owned line version reports code=0
  local -a arguments
  require_env SONAR_DOTNET_BIN SONAR_CWD SONAR_PROJECT_KEY SONAR_TOKEN
  check_environment
  is_safe_name "${SONAR_PROJECT_KEY//:/}" && is_safe_name "$SONAR_ORGANIZATION" ||
    fail "the project key and the organization must hold only letters, digits and . _ / + = @ -, the key also :"
  tree="$(cd "$SONAR_TREE" && pwd -P)" || fail "SONAR_TREE must name an existing folder"

  mkdir -p "$(dirname "$SONAR_SETTINGS_FILE")" || fail "cannot create the folder of $(shown "$SONAR_SETTINGS_FILE")"
  repository_settings SonarQube.Analysis.xml > "$SONAR_SETTINGS_FILE" || exit 1
  owned="$(owned_settings)" || exit 1

  # A relative path would start at SONAR_CWD. On Windows the tree has backslashes, and a pattern must not mix the two.
  reports="$SONAR_TREE/**/coverage.opencover.xml"
  if [[ "$SONAR_TREE" == *\\* ]]; then reports="${reports//\//\\}"; fi
  arguments=("/k:$SONAR_PROJECT_KEY" "/o:$SONAR_ORGANIZATION" "/s:$SONAR_SETTINGS_FILE"
    "/d:sonar.projectBaseDir=$SONAR_TREE" "/d:sonar.cs.opencover.reportsPaths=$reports")
  while IFS= read -r line; do arguments+=("/d:$line"); done <<< "$owned"
  if [[ "$SONAR_EVENT" == push ]]; then
    version="$(release_version)"
    if [[ -n "$version" ]]; then
      is_safe_name "$version" || fail "the release tag has an unusual name: $(shown "$version")"
      arguments+=("/v:$version")
    fi
    echo "Project version: $(shown "${version:-none}")"
  fi

  empty_folder SONAR_CWD "$tree"
  cd "$SONAR_CWD" || fail "cannot enter the folder of SONAR_CWD"
  # The scanner takes the token only as an argument. MSYS2_ARG_CONV_EXCL is for Bash on Windows, which would turn an
  # argument that starts with a slash into a path.
  MSYS2_ARG_CONV_EXCL='*' run_as_text "$SONAR_DOTNET_BIN" begin "${arguments[@]}" "/d:sonar.token=$SONAR_TOKEN" || code=$?
  echo "The scanner ended with exit code $code"
  return "$code"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
