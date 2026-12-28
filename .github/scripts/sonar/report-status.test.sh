#!/usr/bin/env bash
# Tests report-status.sh with GitHub faked: the check every decision gives, the one call that reports it, and that
# an unknown word, a wrong environment and a failing call end with exit 1.
#
# Run locally: bash .github/scripts/sonar/report-status.test.sh
set -euo pipefail

# The locale of the runners. Without any, Bash on a Mac asks the system for one, which can crash it in a subshell.
export LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/report-status.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0
sha=0123456789abcdef0123456789abcdef01234567
url=https://github.com/example/widget/actions/runs/42
export GH_TOKEN=unused GITHUB_REPOSITORY=example/widget SONAR_HEAD_SHA="$sha" SONAR_RUN_URL="$url" \
  SONAR_DECISION=analyse SONAR_REASON=ok SONAR_ANALYZE_RESULT=success SONAR_CHECK_RUN=41 GITHUB_OUTPUT="$tmp/output"

# eq <case> <expected> <got>; refused <case> <error>: exit 1, nothing but this error is printed, and nothing is sent
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
refused() { eq "$1" "1 ::error::$2" "$rc $(cat "$tmp/log" "$tmp/calls")"; }

# api stands in for gh api: it notes its arguments, one a line, answers the call that reports a check, and fails on any
# other one. With $error the call fails as gh does, which prints GitHub's answer and a message of its own.
reply=41234567890
error=""
warning=""
api() {
  printf '%s\n' "$@" | tee -a "$tmp/calls" >> "$tmp/all"
  [[ "$1" == repos/example/widget/check-runs || "$1" == repos/example/widget/check-runs/41 ]] ||
    error="unexpected call: $*"
  echo "$reply"
  [[ -z "$warning" ]] || echo "$warning" >&2
  [[ -z "$error" ]] || { echo "$error" >&2; return 1; }
}

# run <command…> runs it where set -e works as in production: exit code in $rc, output in log, arguments sent in calls
run() {
  : > "$tmp/calls"
  : > "$tmp/output"
  set +e
  (set -e; "$@") > "$tmp/log" 2>&1
  rc=$?
  set -e
}
without() { unset "$1"; main; }
with_empty() { export "$1="; main; }

# new_run and known_run print the start of the call that creates the check, or changes the one that shows as running
new_run() {
  printf '%s\n' repos/example/widget/check-runs --method POST -f "name=SonarQube Analysis" -f "head_sha=$sha"
}
known_run() { printf '%s\n' repos/example/widget/check-runs/41 --method PATCH; }

# sent <state|title> prints the rest of the call
sent() {
  if [[ "$1" == in_progress* ]]; then
    printf '%s\n' -f status=in_progress
  else
    printf '%s\n' -f status=completed -f "conclusion=${1%%|*}"
  fi
  printf '%s\n' -f "details_url=$url" -f "output[title]=${1#*|}" -f "output[summary]=[Open the steps and the log]($url)" --jq .id
}

# row <decision> <reason> <result> <state|title, or nothing>: what status_for prints, and what main sends
row() {
  local words="${1:-no decision}, ${2:-no reason}, ${3:-no result}" expected=""
  if [[ "$3" == running ]]; then
    expected="$(new_run; sent "$4")"
  elif [[ -n "$4" ]]; then
    expected="$(known_run; sent "$4")"
  fi
  run status_for "$1" "$2" "$3"
  eq "status_for: $words" "0 $4" "$rc $(< "$tmp/log")"
  SONAR_DECISION="$1" SONAR_REASON="$2" SONAR_ANALYZE_RESULT="$3" run main
  eq "main: $words" "0 $expected" "$rc $(< "$tmp/calls")"
}

# -- The check of every decision ---------------------------------------------
row analyse ok success "success|Analysed"
row analyse ok failure "failure|The analysis failed or the quality gate did not pass"
row analyse ok running "in_progress|The analysis is running"
row analyse ok cancelled "cancelled|The analysis was cancelled"
row analyse ok skipped "cancelled|The analysis was cancelled"
row analyse "" success "success|Analysed"

row unsupported fork-needs-build skipped \
  "action_required|Not analysed: C# needs a build, and code from a fork is not built here"
row unsupported "" "" "action_required|Not analysed: C# needs a build, and code from a fork is not built here"

row refuse too-many-inputs skipped "failure|Not analysed: more than 10 handed-over artifacts"
row refuse inputs-too-large skipped "failure|Not analysed: the handed-over files are too large"
row refuse unusual-base-branch skipped "failure|Not analysed: the base branch name is not supported"
row refuse too-many-inputs "" "failure|Not analysed: more than 10 handed-over artifacts"

for reason in head-repository-unknown event-not-supported not-default-branch not-the-tip no-open-pull-request \
  commit-of-this-repository no-inputs ""; do
  row skip "$reason" skipped ""
done
row skip no-inputs success ""
row "" "" "" ""
row "" ok success ""

# -- The call and the log ----------------------------------------------------
SONAR_ANALYZE_RESULT=running run main
eq "a running analysis: the log, and the number of the check as output" \
  "Check reported on $sha: in_progress, The analysis is running check_run=41234567890" \
  "$(< "$tmp/log") $(< "$tmp/output")"
warning="A new release of gh is available" SONAR_ANALYZE_RESULT=running run main
eq "a warning of gh does not get into the number" "0 check_run=41234567890" "$rc $(< "$tmp/output")"
SONAR_CHECK_RUN=41 SONAR_ANALYZE_RESULT=running run main
eq "a running analysis is always a new check" repos/example/widget/check-runs "$(head -n 1 "$tmp/calls")"

run main
eq "the log says what was reported, and there is no output" "Check reported on $sha: success, Analysed " \
  "$(< "$tmp/log") $(< "$tmp/output")"
for change in "without SONAR_CHECK_RUN" "with_empty SONAR_CHECK_RUN"; do
  run ${change}
  eq "$change: a new check, completed at once" "0 $(new_run; sent "success|Analysed")" "$rc $(< "$tmp/calls")"
done
SONAR_CHECK_RUN=41/x run main
refused "a check that is not a number" "SONAR_CHECK_RUN must be a number, got 41/x"

for reply in "" null '{"id":1}' $'1\nx=2'; do
  SONAR_ANALYZE_RESULT=running run main
  eq "an answer without a number gives no output: ${reply@Q}" "1 " "$rc $(< "$tmp/output")"
done

SONAR_DECISION=skip SONAR_REASON=no-inputs SONAR_ANALYZE_RESULT=skipped run main
eq "the log says that no check was needed, and why" \
  "No check needed: decision skip, reason no-inputs, analysis skipped" "$(< "$tmp/log")"

reply='{"message":"Resource not accessible by integration","status":"403"}' \
  error="gh: Resource not accessible by integration (HTTP 403)" run main
eq "GitHub refuses the call: exit 1, and the log has the HTTP status alone" \
  "1 ::error::the check could not be reported: HTTP 403" "$rc $(< "$tmp/log")"
reply="" error="error connecting to api.github.com" run main
eq "GitHub does not answer: exit 1" \
  "1 ::error::the check could not be reported: no answer from GitHub" "$rc $(< "$tmp/log")"

# -- Unknown words -----------------------------------------------------------
decisions="the decision must be analyse, skip, unsupported, refuse or empty"
reasons="the reason of refuse must be too-many-inputs, inputs-too-large or unusual-base-branch"
results="the result of the analysis must be running, success, failure, cancelled or skipped"

SONAR_DECISION=analyze run main
refused "an unknown decision" "$decisions, got analyze"
SONAR_DECISION=refuse run main
refused "refuse with an unknown reason" "$reasons, got ok"
SONAR_DECISION=refuse SONAR_REASON="" run main
refused "refuse without a reason" "$reasons, got ''"
SONAR_ANALYZE_RESULT=neutral run main
refused "analyse with an unknown result" "$results, got neutral"
SONAR_ANALYZE_RESULT="" run main
refused "analyse without a result" "$results, got ''"

# The log of each of these is one line, in which the line breaks and the "##[" of the word are escaped.
hostile=$'x\n::error::forged\n##[error]forged'
quoted="\$'x\\n::error::forged\\n#\\043[error]forged'"
SONAR_DECISION="$hostile" run main
refused "a decision with commands in it is not printed raw" "$decisions, got $quoted"
SONAR_DECISION=refuse SONAR_REASON="$hostile" run main
refused "a reason with commands in it is not printed raw" "$reasons, got $quoted"
SONAR_ANALYZE_RESULT="$hostile" run main
refused "a result with commands in it is not printed raw" "$results, got $quoted"
SONAR_DECISION=skip SONAR_REASON="$hostile" SONAR_ANALYZE_RESULT="$hostile" run main
eq "nor are they when no check is needed" \
  "No check needed: decision skip, reason $quoted, analysis $quoted" "$(< "$tmp/log")"

# -- Environment -------------------------------------------------------------
for name in GH_TOKEN GITHUB_REPOSITORY SONAR_HEAD_SHA SONAR_RUN_URL; do
  run without "$name"
  refused "$name is missing" "$name must be set and not empty"
  run with_empty "$name"
  refused "$name is empty" "$name must be set and not empty"
done
for name in SONAR_DECISION SONAR_REASON SONAR_ANALYZE_RESULT; do
  run without "$name"
  refused "$name may be empty, but not missing" "$name must be set, even when it is empty"
done

SONAR_HEAD_SHA=0123abc run main
refused "a short commit" "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got 0123abc"
SONAR_HEAD_SHA="$sha/../main" run main
refused "a commit with a path behind it" "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $sha/../main"
SONAR_HEAD_SHA="$hostile" run main
refused "a commit with commands in it is not printed raw" \
  "SONAR_HEAD_SHA must be a commit, 40 characters 0-9a-f, got $quoted"

# -- The file itself, with a gh on the path that notes its arguments ----------
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$CALLS"
STUB
chmod +x "$tmp/bin/gh"
CALLS="$tmp/calls" run env PATH="$tmp/bin:$PATH" bash "$here/report-status.sh"
eq "report-status.sh as a file calls gh api" "0 api
$(known_run; sent "success|Analysed")" "$rc $(< "$tmp/calls")"

if [[ "$failed" -ne 0 ]]; then echo "report-status tests FAILED"; exit 1; fi
echo "All report-status tests passed."
