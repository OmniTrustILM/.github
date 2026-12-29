#!/usr/bin/env bash
# Decides whether the commit of a finished CI run is analysed, from that run's event and from what GitHub answers now: a
# push only while it is the tip of the default branch, a pull request only while it is open and at this commit. The
# commit may come from a fork, so its names are data; trusted says whether the code is this repository's own.
#
# The decision is
#   analyse      reason ok
#   skip         there is nothing to analyse, the reason says why
#   unsupported  the code is a fork's, and the analysis does not run on Linux
#   refuse       the base branch or the artifacts with the inputs are out of bounds
# and each of them exits 0. A wrong environment, a failing call and an unusable answer exit 1 and write no output.
#
# Reads: GH_TOKEN (read access), GITHUB_REPOSITORY,
#        SONAR_EVENT, SONAR_RUN_ID, SONAR_RUN_CONCLUSION, SONAR_HEAD_SHA (of the finished run),
#        SONAR_AFTER_JOB (the job that has to succeed when the run failed; empty when the whole run has to),
#        SONAR_HEAD_BRANCH, SONAR_HEAD_REPO, SONAR_HEAD_REPO_ID (of the finished run; empty when GitHub no longer
#        knows the repository), SONAR_BASE_REPO_ID, SONAR_DEFAULT_BRANCH (of this repository),
#        SONAR_SCANNER (cli|dotnet), SONAR_RUNS_ON (the runner of the analysis),
#        SONAR_MAX_INPUT_BYTES (default 2147483648)
# Writes: trusted, event, pr_number, pr_base, pr_branch, reason and, last, decision to $GITHUB_OUTPUT; those without
#         a value are left out
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

is_number() { local LC_ALL=C; [[ "$1" =~ ^[0-9]+$ ]]; }

is_repository() { local LC_ALL=C; [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; }

url_encoded() { jq -rn --arg text "$1" '$text | @uri'; }

# ask <path> <pattern> <jq arguments…> prints what jq makes of GitHub's answer, which has to match the pattern as a
# whole. jq's own messages can quote the answer, so they are dropped.
ask() {
  local path="$1" pattern="$2" answer
  shift 2
  answer="$(api "$path" | jq -r "$@" 2> /dev/null)" && [[ "$answer" =~ ^($pattern)$ ]] ||
    fail "GitHub gave no usable answer to $(shown "$path")"
  printf '%s\n' "$answer"
}

result() { decision="$1" reason="$2"; }

# decide sets the variables that main writes, and input_count, input_bytes and unlisted for the log. One without a
# value is empty.
decide() {
  trusted=false event="" pr_number="" pr_base="" pr_branch="" input_count="" input_bytes="" unlisted=0
  if is_number "$SONAR_HEAD_REPO_ID" && [[ "$SONAR_HEAD_REPO_ID" == "$SONAR_BASE_REPO_ID" ]]; then trusted=true; fi
  if [[ "$SONAR_EVENT" == pull_request || "$SONAR_EVENT" == push ]]; then event="$SONAR_EVENT"; fi

  if [[ -z "$SONAR_HEAD_REPO_ID" || -z "$SONAR_HEAD_REPO" ]]; then
    result skip head-repository-unknown
  elif [[ "$event" == pull_request ]]; then
    decide_pull_request
  elif [[ "$event" == push ]]; then
    decide_push
  else
    result skip event-not-supported
  fi
}

decide_pull_request() {
  local head found base tips
  # The colon is encoded, too: gh replaces :owner, :repo, :branch and {word} in a path.
  head="$(url_encoded "${SONAR_HEAD_REPO%%/*}:$SONAR_HEAD_BRANCH")" || exit 1
  # GitHub ignores a head filter it cannot read and lists every open pull request, so each one is compared. The one
  # into the default branch comes first, then the lowest number.
  found="$(ask "repos/$GITHUB_REPOSITORY/pulls?state=open&head=$head&per_page=100" 'none|[0-9]+ .*' \
    --arg repository "$SONAR_HEAD_REPO_ID" --arg branch "$SONAR_HEAD_BRANCH" --arg commit "$SONAR_HEAD_SHA" \
    --arg default "$SONAR_DEFAULT_BRANCH" '
      map(select((.head.repo.id | tostring) == $repository and .head.ref == $branch and .head.sha == $commit))
      | sort_by(.base.ref != $default, .number)
      | if length == 0 then "none" else .[0] | "\(.number) " + .base.ref end')" || exit 1
  if [[ "$found" == none ]]; then
    result skip no-open-pull-request
    return
  fi
  pr_number="${found%% *}"
  base="${found#* }"
  if is_safe_name "$base"; then pr_base="$base"; fi
  if is_safe_name "$SONAR_HEAD_BRANCH"; then pr_branch="$SONAR_HEAD_BRANCH"; else pr_branch="pr-$pr_number"; fi

  if [[ "$trusted" != true ]]; then
    tips="$(ask "repos/$GITHUB_REPOSITORY/commits/$SONAR_HEAD_SHA/branches-where-head" '[0-9]+' \
      'map(.name) | length')" || exit 1
    if [[ "$tips" != 0 ]]; then
      result skip commit-of-this-repository
      return
    fi
  fi
  decide_inputs
}

decide_push() {
  local tip
  if [[ "$trusted" != true || "$SONAR_HEAD_BRANCH" != "$SONAR_DEFAULT_BRANCH" ]]; then
    result skip not-default-branch
    return
  fi
  tip="$(ask "repos/$GITHUB_REPOSITORY/branches/$(url_encoded "$SONAR_DEFAULT_BRANCH")" '[0-9a-f]{40}' \
    .commit.sha)" || exit 1
  if [[ "$tip" != "$SONAR_HEAD_SHA" ]]; then
    result skip not-the-tip
    return
  fi
  decide_inputs
}

# decide_run accepts a run that succeeded, and one that failed when the jobs of the given name succeeded in its latest
# attempt. When the jobs cannot be read, or GitHub lists only the first 100 of them, the result of the run stands. It
# returns 1 when the run is not accepted.
decide_run() {
  local succeeded
  if [[ "$SONAR_RUN_CONCLUSION" == success ]]; then return 0; fi
  if [[ "$SONAR_RUN_CONCLUSION" != failure || -z "$SONAR_AFTER_JOB" ]]; then
    result skip run-not-succeeded
    return 1
  fi
  succeeded="$(api "repos/$GITHUB_REPOSITORY/actions/runs/$SONAR_RUN_ID/jobs?filter=latest&per_page=100" |
    jq -r --arg job "$SONAR_AFTER_JOB" '
      if (.jobs | length) < .total_count then "unknown"
      else [.jobs[] | select(.name == $job) | .conclusion == "success"] | . != [] and all end' 2> /dev/null)" ||
    succeeded=unknown
  case "$succeeded" in
    true) return 0 ;;
    false) result skip after-job-not-succeeded ;;
    *) result skip after-job-unknown ;;
  esac
  return 1
}

# decide_inputs makes the checks that come last for a push and for a pull request. An artifact counts when its name
# starts with sonar-input and it has not expired; of one name only the newest does, because that is the one a download
# takes. GitHub lists at most 100 artifacts: what it does not list is unknown and counts as too many. The limit is a
# decimal number (10#), also with a leading zero.
decide_inputs() {
  local inputs
  decide_run || return 0
  inputs="$(ask "repos/$GITHUB_REPOSITORY/actions/runs/$SONAR_RUN_ID/artifacts?per_page=100" '[0-9]+ [0-9]+ -?[0-9]+' '
    (.total_count - (.artifacts | length)) as $unlisted
    | [.artifacts[] | select((.name | startswith("sonar-input")) and .expired == false)]
    | group_by(.name) | map(max_by(.id))
    | "\(length) \(map(.size_in_bytes) | add // 0) \($unlisted)"')" || exit 1
  read -r input_count input_bytes unlisted <<< "$inputs"

  if (( input_count == 0 && unlisted <= 0 )); then
    result skip no-inputs
  elif [[ "$trusted" != true && "$SONAR_RUNS_ON" != ubuntu-* ]]; then
    result unsupported fork-needs-linux
  elif [[ "$event" == pull_request && -z "$pr_base" ]]; then
    result refuse unusual-base-branch
  elif (( input_count > 10 || unlisted > 0 )); then
    result refuse too-many-inputs
  elif (( input_bytes > 10#$SONAR_MAX_INPUT_BYTES )); then
    result refuse inputs-too-large
  else
    result analyse ok
  fi
}

check_environment() {
  local name
  require_env GH_TOKEN GITHUB_REPOSITORY GITHUB_OUTPUT SONAR_EVENT SONAR_HEAD_SHA SONAR_BASE_REPO_ID \
    SONAR_DEFAULT_BRANCH SONAR_RUN_ID SONAR_RUN_CONCLUSION SONAR_SCANNER SONAR_RUNS_ON
  for name in SONAR_HEAD_BRANCH SONAR_HEAD_REPO SONAR_HEAD_REPO_ID SONAR_AFTER_JOB; do
    [[ -v "$name" ]] || fail "$name must be set, even when it is empty"
  done
  SONAR_MAX_INPUT_BYTES="${SONAR_MAX_INPUT_BYTES:-2147483648}"

  is_commit "$SONAR_HEAD_SHA" ||
    fail "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $(shown "$SONAR_HEAD_SHA")"
  is_number "$SONAR_RUN_ID" || fail "SONAR_RUN_ID must be a number, got $(shown "$SONAR_RUN_ID")"
  is_number "$SONAR_MAX_INPUT_BYTES" ||
    fail "SONAR_MAX_INPUT_BYTES must be a number, got $(shown "$SONAR_MAX_INPUT_BYTES")"
  [[ "$SONAR_SCANNER" == cli || "$SONAR_SCANNER" == dotnet ]] ||
    fail "SONAR_SCANNER must be cli or dotnet, got $(shown "$SONAR_SCANNER")"
  [[ "$SONAR_SCANNER" == dotnet || "$SONAR_RUNS_ON" == ubuntu-* ]] ||
    fail "SONAR_RUNS_ON must be a Linux runner for the scanner cli, got $(shown "$SONAR_RUNS_ON")"
  [[ -z "$SONAR_HEAD_REPO" ]] || is_repository "$SONAR_HEAD_REPO" ||
    fail "SONAR_HEAD_REPO must be owner/name or empty, got $(shown "$SONAR_HEAD_REPO")"
}

# log_decision says what was decided and on what. No analysis is a notice, so that it is seen on the run's page.
log_decision() {
  local code=fork text
  if [[ "$trusted" == true ]]; then code=own; fi
  text="Decision: $decision, reason: $reason, code: $code"
  if [[ -n "$pr_number" ]]; then text+=", pull request: $pr_number"; fi
  if [[ -n "$input_count" ]]; then text+=", inputs: $input_count, bytes: $input_bytes"; fi
  if (( unlisted > 0 )); then text+=", artifacts not listed: $unlisted"; fi
  if [[ "$decision" == analyse ]]; then echo "$text"; else notice "$text"; fi
}

main() {
  check_environment
  echo "Run $SONAR_RUN_ID: event $(shown "$SONAR_EVENT"), commit $SONAR_HEAD_SHA of branch" \
    "$(shown "$SONAR_HEAD_BRANCH") of $(shown "$SONAR_HEAD_REPO")"
  decide
  log_decision
  set_output trusted "$trusted"
  [[ -z "$event" ]] || set_output event "$event"
  [[ -z "$pr_number" ]] || set_output pr_number "$pr_number"
  [[ -z "$pr_base" ]] || set_output pr_base "$pr_base"
  [[ -z "$pr_branch" ]] || set_output pr_branch "$pr_branch"
  set_output reason "$reason"
  set_output decision "$decision"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
