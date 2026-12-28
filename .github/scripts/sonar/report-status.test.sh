#!/usr/bin/env bash
# Tests report-status.sh with GitHub faked: the status every decision gives, the one call that sets it, and that an
# unknown word, a wrong environment and a failing call end with exit 1.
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
  SONAR_DECISION=analyse SONAR_REASON=ok SONAR_ANALYZE_RESULT=success

# eq <case> <expected> <got>; refused <case> <error>: exit 1, nothing but this error is printed, and nothing is sent
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
refused() { eq "$1" "1 ::error::$2" "$rc $(cat "$tmp/log" "$tmp/calls")"; }

# api stands in for gh api: it notes its arguments, one a line, answers the call that sets a status, and fails on any
# other one. With $error the call fails as gh does, which prints GitHub's answer and a message of its own.
reply='{"url":"https://api.github.com/repos/example/widget/statuses/-","id":41234567890,"state":"success"}'
error=""
api() {
  printf '%s\n' "$@" | tee -a "$tmp/calls" >> "$tmp/all"
  [[ "$*" == "repos/example/widget/statuses/$sha --method POST -f state="* ]] || error="unexpected call: $*"
  echo "$reply"
  [[ -z "$error" ]] || { echo "$error" >&2; return 1; }
}

# run <command…> runs it where set -e works as in production: exit code in $rc, output in log, arguments sent in calls
run() {
  : > "$tmp/calls"
  set +e
  (set -e; "$@") > "$tmp/log" 2>&1
  rc=$?
  set -e
}
without() { unset "$1"; main; }
with_empty() { export "$1="; main; }

# row <decision> <reason> <result> <state|description, or nothing>: what status_for prints, and what main sends
row() {
  local words="${1:-no decision}, ${2:-no reason}, ${3:-no result}" sent=""
  if [[ -n "$4" ]]; then
    sent="$(printf '%s\n' "repos/example/widget/statuses/$sha" --method POST -f "state=${4%%|*}" \
      -f "context=SonarQube Analysis" -f "description=${4#*|}" -f "target_url=$url")"
  fi
  run status_for "$1" "$2" "$3"
  eq "status_for: $words" "0 $4" "$rc $(< "$tmp/log")"
  SONAR_DECISION="$1" SONAR_REASON="$2" SONAR_ANALYZE_RESULT="$3" run main
  eq "main: $words" "0 $sent" "$rc $(< "$tmp/calls")"
}

# -- The status of every decision --------------------------------------------
row analyse ok success "success|Analysed"
row analyse ok failure "failure|The analysis failed or the quality gate did not pass"
row analyse ok running "pending|The analysis is running"
row analyse ok cancelled "error|The analysis was cancelled"
row analyse ok skipped "error|The analysis was cancelled"
row analyse "" success "success|Analysed"

row unsupported fork-needs-build skipped \
  "pending|Not analysed: C# needs a build, and code from a fork is not built here"
row unsupported "" "" "pending|Not analysed: C# needs a build, and code from a fork is not built here"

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

eq "each of the 8 descriptions has at most 140 characters, GitHub's limit" 8 \
  "$(($(grep -E '^description=.{1,140}$' "$tmp/all" | sort -u | wc -l)))"

# -- The call and the log ----------------------------------------------------
request="repos/example/widget/statuses/0123456789abcdef0123456789abcdef01234567
--method
POST
-f
state=success
-f
context=SonarQube Analysis
-f
description=Analysed
-f
target_url=https://github.com/example/widget/actions/runs/42"
run main
eq "the whole request, sent once" "0 $request" "$rc $(< "$tmp/calls")"
eq "the log says which status was set, and nothing of GitHub's answer" \
  "Commit status set on 0123456789abcdef0123456789abcdef01234567: success, Analysed" "$(< "$tmp/log")"

# links_to <case> <address of the analysis> <expected target>
links_to() {
  SONAR_ANALYSIS_URL="$2" run main
  eq "$1" "0 target_url=$3" "$rc $(grep '^target_url=' "$tmp/calls")"
}
analysis="https://sonarcloud.io/dashboard?id=Example_my.widget%3Ax&pullRequest=7"
links_to "the status links to the analysis" "$analysis" "$analysis"
SONAR_ANALYZE_RESULT=failure links_to "to the run when it failed, because there may be no analysis" "$analysis" "$url"
links_to "to the run when there is no analysis" "" "$url"
for other in "http://sonarcloud.io/dashboard?id=x" "https://example.com/dashboard?id=x" "$analysis x" \
  "$analysis"$'\n'"x" "https://sonarcloud.io/dashboard?id=<x>"; do
  links_to "to the run when the address is not one of an analysis: ${other@Q}" "$other" "$url"
done

SONAR_DECISION=skip SONAR_REASON=no-inputs SONAR_ANALYZE_RESULT=skipped run main
eq "the log says that no status was needed, and why" \
  "No commit status needed: decision skip, reason no-inputs, analysis skipped" "$(< "$tmp/log")"

reply='{"message":"Resource not accessible by integration","status":"403"}' \
  error="gh: Resource not accessible by integration (HTTP 403)" run main
eq "GitHub refuses the call: exit 1, and the log has the HTTP status alone" \
  "1 ::error::the commit status could not be set: HTTP 403" "$rc $(< "$tmp/log")"
reply="" error="error connecting to api.github.com" run main
eq "GitHub does not answer: exit 1" \
  "1 ::error::the commit status could not be set: no answer from GitHub" "$rc $(< "$tmp/log")"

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
eq "nor are they when no status is needed" \
  "No commit status needed: decision skip, reason $quoted, analysis $quoted" "$(< "$tmp/log")"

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
$request" "$rc $(< "$tmp/calls")"

if [[ "$failed" -ne 0 ]]; then echo "report-status tests FAILED"; exit 1; fi
echo "All report-status tests passed."
