#!/usr/bin/env bash
# Sets the commit status "SonarQube Analysis" on the analysed commit: that the analysis is running, how it ended, or
# why there was none. It links to the analysis when that succeeded, and otherwise to the run. GitHub does not list a
# run that another run has started on the pull request, so without this status nobody sees there that it runs or broke.
#
# Nothing of the pull request is read, and no text from outside is part of a description.
#
# Reads: GH_TOKEN (statuses: write), GITHUB_REPOSITORY, SONAR_HEAD_SHA, SONAR_RUN_URL, SONAR_ANALYSIS_URL (optional),
#        SONAR_DECISION, SONAR_REASON (outputs of decide.sh), SONAR_ANALYZE_RESULT (running, or the job's result); these
#        three may be empty
# Writes: at most one commit status, on GitHub
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# status_for <decision> <reason> <result of the analysis> prints state|description, or nothing when the commit gets no
# status. GitHub takes at most 140 characters as a description.
status_for() {
  case "$1" in
    analyse)
      case "$3" in
        success) echo "success|Analysed" ;;
        failure) echo "failure|The analysis failed or the quality gate did not pass" ;;
        running) echo "pending|The analysis is running" ;;
        cancelled | skipped) echo "error|The analysis was cancelled" ;;
        *) fail "the result of the analysis must be running, success, failure, cancelled or skipped," \
          "got $(shown "$3")" ;;
      esac
      ;;
    unsupported) echo "pending|Not analysed: C# needs a build, and code from a fork is not built here" ;;
    refuse)
      case "$2" in
        too-many-inputs) echo "failure|Not analysed: more than 10 handed-over artifacts" ;;
        inputs-too-large) echo "failure|Not analysed: the handed-over files are too large" ;;
        unusual-base-branch) echo "failure|Not analysed: the base branch name is not supported" ;;
        *) fail "the reason of refuse must be too-many-inputs, inputs-too-large or unusual-base-branch," \
          "got $(shown "$2")" ;;
      esac
      ;;
    skip | "") ;;
    *) fail "the decision must be analyse, skip, unsupported, refuse or empty, got $(shown "$1")" ;;
  esac
}

main() {
  local name status state description message link
  require_env GH_TOKEN GITHUB_REPOSITORY SONAR_HEAD_SHA SONAR_RUN_URL
  for name in SONAR_DECISION SONAR_REASON SONAR_ANALYZE_RESULT; do
    [[ -v "$name" ]] || fail "$name must be set, even when it is empty"
  done
  is_commit "$SONAR_HEAD_SHA" ||
    fail "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $(shown "$SONAR_HEAD_SHA")"

  status="$(status_for "$SONAR_DECISION" "$SONAR_REASON" "$SONAR_ANALYZE_RESULT")" || exit 1
  if [[ -z "$status" ]]; then
    echo "No commit status needed: decision $(shown "$SONAR_DECISION"), reason $(shown "$SONAR_REASON")," \
      "analysis $(shown "$SONAR_ANALYZE_RESULT")"
    return
  fi

  IFS='|' read -r state description <<< "$status"
  link="$SONAR_RUN_URL"
  if [[ "$state" == success && "${SONAR_ANALYSIS_URL:-}" =~ ^https://sonarcloud\.io/dashboard\?[A-Za-z0-9_.:%=\&-]+$ ]]; then
    link="$SONAR_ANALYSIS_URL"
  fi
  # gh's own message quotes GitHub's answer, so only the HTTP status in it is shown.
  message="$(api "repos/$GITHUB_REPOSITORY/statuses/$SONAR_HEAD_SHA" --method POST -f state="$state" \
    -f context="SonarQube Analysis" -f description="$description" -f target_url="$link" \
    2>&1 > /dev/null)" ||
    fail "the commit status could not be set:" \
      "$(grep -oE 'HTTP [0-9]{3}' <<< "$message" || echo "no answer from GitHub")"
  echo "Commit status set on $SONAR_HEAD_SHA: $state, $description"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
