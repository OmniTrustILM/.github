#!/usr/bin/env bash
# Reports the check "SonarQube Analysis" on the analysed commit, with a link to the run: that the analysis is running,
# how it ended, or why there was none. GitHub does not list a run that another run has started on the pull request, so
# without this check nobody sees there that it runs, or that it broke before the scanner could report.
#
# It is a check run and not a commit status, because only a check run can show as running. GitHub links it to a page of
# its own, so the link to the run is in the text of that page.
#
# Nothing of the pull request is read, and no text from outside is part of the check.
#
# Reads: GH_TOKEN (of the GitHub App that owns the check), GITHUB_REPOSITORY, SONAR_HEAD_SHA,
#        SONAR_RUN_URL (the run to link to),
#        SONAR_DECISION, SONAR_REASON (outputs of decide.sh), SONAR_ANALYZE_RESULT (running, or the job's result);
#        these three may be empty
#        SONAR_CHECK_RUN (optional: the number of the check that shows as running, which then gets the result)
# Writes: at most one check, on GitHub; for a running analysis check_run, its number, to $GITHUB_OUTPUT
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# status_for <decision> <reason> <result of the analysis> prints state|title, or nothing when the commit gets no
# check. The state is in_progress or the conclusion of a completed check.
status_for() {
  case "$1" in
    analyse)
      case "$3" in
        success) echo "success|Analysed" ;;
        failure) echo "failure|The analysis failed or the quality gate did not pass" ;;
        running) echo "in_progress|The analysis is running" ;;
        cancelled | skipped) echo "cancelled|The analysis was cancelled" ;;
        *) fail "the result of the analysis must be running, success, failure, cancelled or skipped," \
          "got $(shown "$3")" ;;
      esac
      ;;
    unsupported) echo "action_required|Not analysed: C# needs a build, and code from a fork is not built here" ;;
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
  local name status state title answer errors
  local -a request
  require_env GH_TOKEN GITHUB_REPOSITORY SONAR_HEAD_SHA SONAR_RUN_URL
  for name in SONAR_DECISION SONAR_REASON SONAR_ANALYZE_RESULT; do
    [[ -v "$name" ]] || fail "$name must be set, even when it is empty"
  done
  is_commit "$SONAR_HEAD_SHA" ||
    fail "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $(shown "$SONAR_HEAD_SHA")"
  [[ "${SONAR_CHECK_RUN:-}" =~ ^[0-9]*$ ]] ||
    fail "SONAR_CHECK_RUN must be a number, got $(shown "$SONAR_CHECK_RUN")"

  status="$(status_for "$SONAR_DECISION" "$SONAR_REASON" "$SONAR_ANALYZE_RESULT")" || exit 1
  if [[ -z "$status" ]]; then
    echo "No check needed: decision $(shown "$SONAR_DECISION"), reason $(shown "$SONAR_REASON")," \
      "analysis $(shown "$SONAR_ANALYZE_RESULT")"
    return
  fi
  IFS='|' read -r state title <<< "$status"

  request=("repos/$GITHUB_REPOSITORY/check-runs" --method POST -f name="SonarQube Analysis"
    -f head_sha="$SONAR_HEAD_SHA")
  if [[ "$state" == in_progress ]]; then
    request+=(-f status=in_progress)
  else
    if [[ -n "${SONAR_CHECK_RUN:-}" ]]; then
      request=("repos/$GITHUB_REPOSITORY/check-runs/$SONAR_CHECK_RUN" --method PATCH)
    fi
    request+=(-f status=completed -f conclusion="$state")
  fi
  # gh's own message quotes GitHub's answer, so only the HTTP status in it is shown.
  errors="$(mktemp)" || fail "cannot create a temporary file"
  answer="$(api "${request[@]}" -f details_url="$SONAR_RUN_URL" -f "output[title]=$title" \
    -f "output[summary]=[Open the steps and the log]($SONAR_RUN_URL)" --jq .id 2> "$errors")" ||
    fail "the check could not be reported:" \
      "$(grep -oE 'HTTP [0-9]{3}' "$errors" || echo "no answer from GitHub")"
  echo "Check reported on $SONAR_HEAD_SHA: $state, $title"

  if [[ "$state" == in_progress ]]; then
    [[ "$answer" =~ ^[0-9]+$ ]] || fail "GitHub's answer must be the number of the check"
    echo "check_run=$answer" >> "$GITHUB_OUTPUT"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
