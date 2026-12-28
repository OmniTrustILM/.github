#!/usr/bin/env bash
# Writes the one settings file that the scanner reads: the repository's own sonar-project.properties, and after it the
# settings that this workflow owns. The last value of a key wins, so the repository cannot change an owned one.
#
# The repository's file is read from git, never from the checked-out files: from the analysed commit for the
# repository's own code, from the default branch for a fork, which therefore cannot change the settings.
#
# Reads: SONAR_TREE (the checkout, with the default branch and the release tags),
#        SONAR_TRUSTED (true for the repository's own code; any other value means a fork),
#        SONAR_EVENT (pull_request|push), SONAR_HEAD_SHA, SONAR_DEFAULT_BRANCH, SONAR_ORGANIZATION, GITHUB_REPOSITORY,
#        SONAR_PR_NUMBER, SONAR_PR_BRANCH, SONAR_PR_BASE (only for a pull request),
#        SONAR_WORK_DIR (the scanner's own folder), SONAR_JDK_HOME (may be empty)
# Writes: SONAR_SETTINGS_FILE; creates its folder and SONAR_WORK_DIR; a line in $GITHUB_STEP_SUMMARY when a push has no
#         version; url, the address the analysis will have, to $GITHUB_OUTPUT
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# repository_settings prints the repository's file as it is. Its log line goes to stderr, because stdout is the file.
# The default branch is named in full: a tag or a branch called origin/main would win over the short form.
repository_settings() {
  local code=own revision="$SONAR_HEAD_SHA" commit
  if [[ "${SONAR_TRUSTED:-}" != true ]]; then code=fork revision="refs/remotes/origin/$SONAR_DEFAULT_BRANCH"; fi
  commit="$(git -C "$SONAR_TREE" rev-parse --verify --quiet "$revision^{commit}")" ||
    fail "the checkout must hold $revision"
  echo "Settings of the repository: commit $commit, code: $code" >&2
  git -C "$SONAR_TREE" show "$commit:sonar-project.properties" ||
    fail "commit $commit must hold a sonar-project.properties"
}

# has_key <file> <key> tells whether a line sets the key, in the usual forms of the properties format: blanks may stand
# before the key, and "=", ":", a blank or the end of the line follows it.
has_key() { LC_ALL=C grep -Eaq "^[[:space:]]*${2//./[.]}([=:[:space:]]|\$)" "$1"; }

# release_version prints the latest release tag that the analysed commit contains. git describe fails when there is
# none; then nothing is printed.
release_version() {
  git -C "$SONAR_TREE" describe --tags --abbrev=0 --match '[0-9]*' --match 'v[0-9]*' --exclude '*-*' \
    "$SONAR_HEAD_SHA" 2> /dev/null || true
}

# setting <key> <value> prints an owned line whose value comes from outside. A line break or a backslash in the value
# could add or change a setting, so only safe characters pass.
setting() {
  is_safe_name "$2" || fail "$1 must hold only letters, digits and . _ / + = @ -, got $(shown "$2")"
  echo "$1=$2"
}

# owned_settings [<version>] prints the lines that this workflow owns.
owned_settings() {
  echo "sonar.host.url=https://sonarcloud.io"
  setting sonar.organization "$SONAR_ORGANIZATION"
  setting sonar.scm.revision "$SONAR_HEAD_SHA"
  echo "sonar.qualitygate.wait=true"
  echo "sonar.scanner.autoconfig.enabled=false"
  echo "sonar.rust.clippy.enabled=false"
  setting sonar.working.directory "$SONAR_WORK_DIR"
  if [[ "$SONAR_EVENT" == pull_request ]]; then
    setting sonar.pullrequest.key "$SONAR_PR_NUMBER"
    setting sonar.pullrequest.branch "$SONAR_PR_BRANCH"
    setting sonar.pullrequest.base "$SONAR_PR_BASE"
    echo "sonar.pullrequest.provider=github"
    setting sonar.pullrequest.github.repository "$GITHUB_REPOSITORY"
  else
    setting sonar.branch.name "$SONAR_DEFAULT_BRANCH"
    if [[ -n "${1:-}" ]]; then setting sonar.projectVersion "$1"; fi
  fi
  if [[ "${SONAR_TRUSTED:-}" != true ]]; then echo "sonar.sca.enabled=false"; fi
  if [[ -n "${SONAR_JDK_HOME:-}" ]]; then setting sonar.java.jdkHome "$SONAR_JDK_HOME"; fi
}

# analysis_url <file> prints the address that SonarCloud gives the analysis, or nothing when the project key in the file
# is not written plainly.
analysis_url() {
  local key
  key="$(LC_ALL=C sed -nE 's/^[[:space:]]*sonar[.]projectKey[[:space:]]*[=:][[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' \
    "$1" | tail -n 1)"
  [[ "$key" =~ ^[A-Za-z0-9_.:-]+$ ]] || return 0
  if [[ "$SONAR_EVENT" == pull_request ]]; then
    echo "https://sonarcloud.io/dashboard?id=$key&pullRequest=$SONAR_PR_NUMBER"
  else
    echo "https://sonarcloud.io/dashboard?id=$key&branch=$SONAR_DEFAULT_BRANCH"
  fi
}

check_environment() {
  require_env SONAR_TREE SONAR_SETTINGS_FILE SONAR_WORK_DIR SONAR_EVENT SONAR_HEAD_SHA SONAR_DEFAULT_BRANCH \
    SONAR_ORGANIZATION GITHUB_REPOSITORY
  is_commit "$SONAR_HEAD_SHA" ||
    fail "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $(shown "$SONAR_HEAD_SHA")"
  is_safe_name "$SONAR_DEFAULT_BRANCH" ||
    fail "SONAR_DEFAULT_BRANCH must hold only letters, digits and . _ / + = @ -, got $(shown "$SONAR_DEFAULT_BRANCH")"
  case "$SONAR_EVENT" in
    pull_request)
      require_env SONAR_PR_NUMBER SONAR_PR_BRANCH SONAR_PR_BASE
      [[ "$SONAR_PR_NUMBER" =~ ^[0-9]+$ ]] ||
        fail "SONAR_PR_NUMBER must be a number, got $(shown "$SONAR_PR_NUMBER")"
      ;;
    push) ;;
    *) fail "SONAR_EVENT must be pull_request or push, got $(shown "$SONAR_EVENT")" ;;
  esac
}

main() {
  local draft version="" owned url
  check_environment

  # The file gets its name when it is complete, so a failure leaves none for the scanner.
  draft="$SONAR_SETTINGS_FILE.draft"
  mkdir -p "$(dirname "$draft")" || fail "cannot create the folder of $(shown "$SONAR_SETTINGS_FILE")"
  repository_settings > "$draft" || fail "cannot write $(shown "$draft")"
  has_key "$draft" sonar.projectKey || fail "sonar-project.properties must set sonar.projectKey"
  if has_key "$draft" sonar.modules; then fail "sonar-project.properties must not set sonar.modules"; fi
  if [[ "$SONAR_EVENT" == push ]] && ! has_key "$draft" sonar.projectVersion; then version="$(release_version)"; fi

  # The first line break ends a last line without one, the second a last line that a backslash continues.
  owned="$(owned_settings "$version")" || exit 1
  printf '\n\n%s\n' "$owned" >> "$draft" || fail "cannot write $(shown "$draft")"
  mkdir -p "$SONAR_WORK_DIR" || fail "cannot create $(shown "$SONAR_WORK_DIR")"
  mv "$draft" "$SONAR_SETTINGS_FILE" || fail "cannot write $(shown "$SONAR_SETTINGS_FILE")"

  url="$(analysis_url "$SONAR_SETTINGS_FILE")"
  if [[ -n "$url" ]]; then echo "url=$url" >> "${GITHUB_OUTPUT:-/dev/null}"; fi

  [[ "$SONAR_EVENT" == push ]] || return 0
  if [[ -n "$version" ]]; then
    echo "Project version: $(shown "$version")"
  elif has_key "$SONAR_SETTINGS_FILE" sonar.projectVersion; then
    echo "Project version: set by the repository"
  else
    echo "Project version: none, no release tag is reachable from the analysed commit" |
      tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
