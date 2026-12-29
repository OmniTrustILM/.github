#!/usr/bin/env bash
# Tests decide.sh and the helpers of lib.sh with GitHub's answers faked: what is decided for a push and for a pull
# request, what is asked and written for it, and that a failure writes no output.
#
# Run locally: bash .github/scripts/sonar/decide.test.sh
set -euo pipefail

# The locale of the runners. Without any, Bash on a Mac asks the system for one, which can crash it in a subshell.
export LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/decide.sh"

command -v jq >/dev/null 2>&1 || { echo "jq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0
sha=0123456789abcdef0123456789abcdef01234567
other=89abcdef0123456789abcdef0123456789abcdef

# eq <case> <expected> <got>; has <case> <text> <where it must be>; decided <case> <these outputs, exit 0>;
# refused <case> <error>: exit 1, and no output at all
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
has() { if [[ "$3" == *"$2"* ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q in %q\n' "$@"; failed=1; fi; }
decided() { eq "$1" "0 $2 " "$rc $(grep -E '^(trusted|reason|decision)=' "$tmp/output" | tr '\n' ' ')"; }
refused() { eq "$1" "1 " "$rc $(< "$tmp/output")"; has "$1: says why" "::error::$2" "$(< "$tmp/errors")"; }

# pull <number> <base> [<owner> <repository id> <branch> <commit>]: an open pull request as GitHub lists it
pull() {
  local owner="${3-forker}" id="${4-2222}" branch="${5-topic}" commit="${6-$sha}"
  printf '{"number":%s,"state":"open","head":{"label":"%s:%s","ref":"%s",' "$1" "$owner" "$branch" "$branch"
  printf '"sha":"%s","repo":{"id":%s,"full_name":"%s/widget"}},' "$commit" "$id" "$owner"
  printf '"base":{"ref":"%s","repo":{"id":1111}}}' "$2"
}

# artifact <id> <name> <bytes> [expired]; several <number> <name> <bytes>: as many, each with a name of its own
artifact() {
  printf '{"id":%s,"name":"%s","size_in_bytes":%s,"expired":%s,"created_at":"2026-12-22T22:31:01Z"}' \
    "$1" "$2" "$3" "${4-false}"
}
several() {
  local i
  for ((i = 1; i < $1; i++)); do artifact "$i" "$2-$i" "$3"; echo ,; done
  artifact "$1" "$2-$1" "$3"
}

# The answers of GitHub: branch <tip>, pulls <pull…>, heads <branch…>, artifacts <total count> <artifact…>,
# run_jobs <name=conclusion…>
branch() { printf '{"name":"main","commit":{"sha":"%s"},"protected":true}' "$1" > "$tmp/branch"; }
pulls() { local IFS=,; printf '[%s]' "$*" > "$tmp/pulls"; }
heads() {
  jq -n --arg sha "$sha" '[$ARGS.positional[] | {name: ., commit: {sha: $sha, url: "-"}, protected: true}]' \
    --args "$@" > "$tmp/heads"
}
artifacts() { local IFS=,; printf '{"total_count":%s,"artifacts":[%s]}' "$1" "${*:2}" > "$tmp/artifacts"; }
run_jobs() {
  jq -n '{total_count: ($ARGS.positional | length), jobs: [$ARGS.positional[] | split("=")
    | {name: .[0], status: "completed", conclusion: .[1]}]}' --args "$@" > "$tmp/run_jobs"
}
defaults() {
  branch "$sha"
  pulls "$(pull 7 main)"
  echo '[]' > "$tmp/heads"
  artifacts 1 "$(artifact 17601427132 sonar-input 4100425)"
  run_jobs Package=success Pin=failure
}

# github stands in for gh and GitHub: it notes every call, answers those for this commit and this run, and fails on any
# other one. Like gh it also fails on a path with a placeholder: :owner, :repo, :branch as whole words, or {word}.
# $query and $default are the parts of a call that differ between cases. The answer named by $failing is printed as
# well, so that only the exit code says that the call failed.
failing="" query=forker%3Atopic default=main
github() {
  local answer placeholder=':(owner|repo|branch)([^0-9A-Za-z_]|$)|[{][a-z]+[}]'
  echo "$*" >> "$tmp/calls"
  if [[ "$*" =~ $placeholder ]]; then echo "unable to expand placeholder in path: $*" >&2; return 1; fi
  case "$*" in
    "repos/example/widget/branches/$default") answer=branch ;;
    "repos/example/widget/pulls?state=open&head=$query&per_page=100") answer=pulls ;;
    "repos/example/widget/commits/$sha/branches-where-head") answer=heads ;;
    "repos/example/widget/actions/runs/42/artifacts?per_page=100") answer=artifacts ;;
    "repos/example/widget/actions/runs/42/jobs?filter=latest&per_page=100") answer=run_jobs ;;
    *) echo "unexpected call: $*" >&2; return 1 ;;
  esac
  cat "$tmp/$answer"
  [[ "$answer" != "$failing" ]]
}
api() { github "$@"; }

# call <command…> runs it where set -e works as in production: exit code in $rc, stdout in log, stderr in errors
call() {
  set +e
  (set -e; "$@") > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
}

# with <name=value|name…> starts the script for the commit of a fork's pull request; an argument changes a variable,
# or removes it when it has no value
start=(main)
with() {
  local setting
  export GH_TOKEN=unused GITHUB_REPOSITORY=example/widget GITHUB_OUTPUT="$tmp/output" SONAR_EVENT=pull_request \
    SONAR_HEAD_SHA="$sha" SONAR_HEAD_BRANCH=topic SONAR_HEAD_REPO=forker/widget SONAR_HEAD_REPO_ID=2222 \
    SONAR_BASE_REPO_ID=1111 SONAR_DEFAULT_BRANCH=main SONAR_RUN_ID=42 SONAR_SCANNER=cli SONAR_RUNS_ON=ubuntu-latest \
    SONAR_RUN_CONCLUSION=success SONAR_AFTER_JOB=
  unset SONAR_MAX_INPUT_BYTES
  for setting in "$@"; do
    if [[ "$setting" == *=* ]]; then export "${setting?}"; else unset "$setting"; fi
  done
  "${start[@]}"
}

# run <name=value|name…> does so with empty files, and puts the default answers back for the next case
run() {
  : > "$tmp/output"
  : > "$tmp/calls"
  call with "$@"
  defaults
}

defaults
own=(SONAR_HEAD_REPO=example/widget SONAR_HEAD_REPO_ID=1111)
push=(SONAR_EVENT=push SONAR_HEAD_BRANCH=main "${own[@]}")

# -- Pushes ------------------------------------------------------------------
run "${push[@]}"
decided "push at the tip of the default branch" "trusted=true reason=ok decision=analyse"
eq "push: the whole output" "trusted=true
event=push
reason=ok
decision=analyse" "$(< "$tmp/output")"
eq "push: asks for the tip and the artifacts" "repos/example/widget/branches/main
repos/example/widget/actions/runs/42/artifacts?per_page=100" "$(< "$tmp/calls")"

branch "$other"
run "${push[@]}"
decided "push that is no longer the tip" "trusted=true reason=not-the-tip decision=skip"
eq "a skip is a notice with its reason" "::notice::Decision: skip, reason: not-the-tip, code: own" \
  "$(tail -n 1 "$tmp/log")"

run "${push[@]}" SONAR_HEAD_BRANCH=topic
decided "push to another branch" "trusted=true reason=not-default-branch decision=skip"
eq "push to another branch: asks nothing" "" "$(< "$tmp/calls")"

run "${push[@]}" SONAR_HEAD_REPO=forker/widget SONAR_HEAD_REPO_ID=2222
decided "push whose head repository differs" "trusted=false reason=not-default-branch decision=skip"
eq "push whose head repository differs: asks nothing" "" "$(< "$tmp/calls")"

default=release%2F2.x run "${push[@]}" SONAR_DEFAULT_BRANCH=release/2.x SONAR_HEAD_BRANCH=release/2.x
decided "the default branch is URL-encoded in the call" "trusted=true reason=ok decision=analyse"

default=repo%2F%7Bbranch%7D run "${push[@]}" "SONAR_DEFAULT_BRANCH=repo/{branch}" "SONAR_HEAD_BRANCH=repo/{branch}"
decided "default branch repo/{branch} is no placeholder for gh" "trusted=true reason=ok decision=analyse"

run "${push[@]}" SONAR_SCANNER=dotnet SONAR_RUNS_ON=windows-latest
decided "push with dotnet on Windows" "trusted=true reason=ok decision=analyse"

# -- Pull requests of this repository ----------------------------------------
pulls "$(pull 7 main example 1111)"
query=example%3Atopic run "${own[@]}"
decided "pull request of this repository" "trusted=true reason=ok decision=analyse"
eq "own pull request: the whole output" "trusted=true
event=pull_request
pr_number=7
pr_base=main
pr_branch=topic
reason=ok
decision=analyse" "$(< "$tmp/output")"
eq "own pull request: does not ask whether the commit is a branch tip" \
  "repos/example/widget/pulls?state=open&head=example%3Atopic&per_page=100
repos/example/widget/actions/runs/42/artifacts?per_page=100" "$(< "$tmp/calls")"

pulls "$(pull 7 main example 1111)"
query=example%3Atopic run "${own[@]}" SONAR_SCANNER=dotnet SONAR_RUNS_ON=windows-latest
decided "own branch with dotnet on Windows" "trusted=true reason=ok decision=analyse"

# -- Pull requests of a fork -------------------------------------------------
run
decided "fork pull request" "trusted=false reason=ok decision=analyse"
eq "fork pull request: the whole output" "trusted=false
event=pull_request
pr_number=7
pr_base=main
pr_branch=topic
reason=ok
decision=analyse" "$(< "$tmp/output")"
eq "fork pull request: asks whether the commit is a branch tip" \
  "repos/example/widget/pulls?state=open&head=forker%3Atopic&per_page=100
repos/example/widget/commits/$sha/branches-where-head
repos/example/widget/actions/runs/42/artifacts?per_page=100" "$(< "$tmp/calls")"
eq "the log says what is decided, and on what" \
  "Run 42: event pull_request, commit $sha of branch topic of forker/widget
Decision: analyse, reason: ok, code: fork, pull request: 7, inputs: 1, bytes: 4100425" "$(< "$tmp/log")"

pulls "$(pull 7 main forker 2222 main)"
query=forker%3Amain run SONAR_HEAD_BRANCH=main
decided "fork pull request from its branch main" "trusted=false reason=ok decision=analyse"
has "fork pull request from its branch main: keeps the name" "pr_branch=main" "$(< "$tmp/output")"

pulls "$(pull 7 main forker 2222 repo-cleanup)"
query=forker%3Arepo-cleanup run SONAR_HEAD_BRANCH=repo-cleanup
decided "head branch repo-cleanup is no placeholder for gh" "trusted=false reason=ok decision=analyse"

pulls "$(pull 7 main forker 2222 "a'\$(x)")"
query=forker%3Aa%27%24%28x%29 run "SONAR_HEAD_BRANCH=a'\$(x)"
decided "unusual head branch, URL-encoded in the call" "trusted=false reason=ok decision=analyse"
has "unusual head branch: replaced by the number" "pr_branch=pr-7" "$(< "$tmp/output")"
has "unusual head branch: quoted in the log" "branch a\\'\\\$\\(x\\) of" "$(< "$tmp/log")"

heads main
run
decided "fork pull request whose commit is a branch tip here" \
  "trusted=false reason=commit-of-this-repository decision=skip"

run SONAR_SCANNER=dotnet
decided "fork with dotnet" "trusted=false reason=ok decision=analyse"
run SONAR_SCANNER=dotnet SONAR_RUNS_ON=windows-latest
decided "fork on Windows" "trusted=false reason=fork-needs-linux decision=unsupported"
has "an unsupported pull request is a notice" "::notice::Decision: unsupported" "$(< "$tmp/log")"

# -- Finding the pull request ------------------------------------------------
pulls "$(pull 7 main forker 2222 topic "$other")"
run
decided "pull request whose head moved on" "trusted=false reason=no-open-pull-request decision=skip"

pulls
run
decided "closed pull request" "trusted=false reason=no-open-pull-request decision=skip"

query=forker%3A run SONAR_HEAD_BRANCH=
decided "no head branch, so GitHub lists every pull request" \
  "trusted=false reason=no-open-pull-request decision=skip"

pulls "$(pull 7 release/1.0)" "$(pull 9 main)"
run
decided "two pull requests with one head" "trusted=false reason=ok decision=analyse"
has "two with one head: the one into the default branch wins" $'pr_number=9\npr_base=main\n' "$(< "$tmp/output")"

pulls "$(pull 10 release/2.0)" "$(pull 9 release/1.0)"
run
decided "two pull requests with one head, none into the default branch" \
  "trusted=false reason=ok decision=analyse"
has "two with one head: else the lowest number wins" $'pr_number=9\npr_base=release/1.0\n' "$(< "$tmp/output")"

strangers=("$(pull 1 main other 3333)" "$(pull 2 main forker 2222 other-topic)"
  "$(pull 3 main forker 2222 topic "$other")" "$(pull 4 main | jq -c '.head.repo = null')")
pulls "${strangers[@]}" "$(pull 7 main)"
run
decided "among pull requests of other repositories, branches and commits" \
  "trusted=false reason=ok decision=analyse"
has "among others: repository, branch and commit are compared" "pr_number=7" "$(< "$tmp/output")"

pulls "${strangers[@]}"
run
decided "only pull requests of others" "trusted=false reason=no-open-pull-request decision=skip"

pulls "$(pull 7 rel#ease)"
run
decided "unusual base branch" "trusted=false reason=unusual-base-branch decision=refuse"
eq "unusual base branch: the whole output, without pr_base" "trusted=false
event=pull_request
pr_number=7
pr_branch=topic
reason=unusual-base-branch
decision=refuse" "$(< "$tmp/output")"

# -- Events and repositories that are not analysed ---------------------------
for event in pull_request_target pull_request_review schedule workflow_dispatch; do
  run SONAR_EVENT="$event" "${own[@]}"
  decided "event $event" "trusted=true reason=event-not-supported decision=skip"
  eq "event $event: not written, nothing asked" "" "$(grep '^event=' "$tmp/output")$(< "$tmp/calls")"
done

run SONAR_HEAD_REPO_ID=
decided "empty head repository id" "trusted=false reason=head-repository-unknown decision=skip"
eq "empty head repository id: asks nothing" "" "$(< "$tmp/calls")"
run SONAR_HEAD_REPO= SONAR_HEAD_REPO_ID=1111
decided "empty head repository name" "trusted=true reason=head-repository-unknown decision=skip"
run SONAR_HEAD_REPO_ID= SONAR_EVENT=schedule
decided "empty head repository id comes before the event" \
  "trusted=false reason=head-repository-unknown decision=skip"
run "${push[@]}" SONAR_HEAD_REPO_ID=none SONAR_BASE_REPO_ID=none
decided "equal ids that are no numbers are not trusted" \
  "trusted=false reason=not-default-branch decision=skip"

# -- Inputs ------------------------------------------------------------------
artifacts 0
run
decided "no artifact" "trusted=false reason=no-inputs decision=skip"
artifacts 0
run "${push[@]}"
decided "push without an artifact" "trusted=true reason=no-inputs decision=skip"

artifacts 2 "$(artifact 1 sonar-input 5 true)" "$(artifact 2 sonar-input-java 5 true)"
run
decided "only expired artifacts" "trusted=false reason=no-inputs decision=skip"

artifacts 2 "$(artifact 1 coverage 5)" "$(artifact 2 my-sonar-input 5)"
run
decided "only artifacts of other names" "trusted=false reason=no-inputs decision=skip"

artifacts 3 "$(artifact 1 coverage 3000000000)" "$(artifact 2 sonar-input 5)" \
  "$(artifact 3 sonar-input 3000000000 true)"
run
decided "other and expired artifacts do not count" "trusted=false reason=ok decision=analyse"

artifacts 2 "$(artifact 12 sonar-input 5)" "$(artifact 11 sonar-input 3000000000)"
run
decided "re-run: the older artifact of one name does not count" "trusted=false reason=ok decision=analyse"
has "re-run: one input with the bytes of the newest" "inputs: 1, bytes: 5" "$(< "$tmp/log")"

artifacts 2 "$(artifact 11 sonar-input 5)" "$(artifact 12 sonar-input 3000000000)"
run
decided "re-run: the newest is the one with the highest id" \
  "trusted=false reason=inputs-too-large decision=refuse"

artifacts 11 "$(several 10 sonar-input 100)" "$(artifact 11 sonar-input-1 100)"
run SONAR_MAX_INPUT_BYTES=1000
decided "10 artifacts and exactly the limit" "trusted=false reason=ok decision=analyse"

artifacts 11 "$(several 11 sonar-input 100)"
run
decided "11 artifacts" "trusted=false reason=too-many-inputs decision=refuse"
artifacts 11 "$(several 11 sonar-input 100)"
run "${push[@]}"
decided "push with 11 artifacts" "trusted=true reason=too-many-inputs decision=refuse"

artifacts 10 "$(several 10 sonar-input 100)"
run SONAR_MAX_INPUT_BYTES=0999
decided "one byte more than the limit, a decimal number" "trusted=false reason=inputs-too-large decision=refuse"

artifacts 1 "$(artifact 1 sonar-input 2147483648)"
run
decided "exactly the default limit" "trusted=false reason=ok decision=analyse"
artifacts 1 "$(artifact 1 sonar-input 2147483649)"
run SONAR_MAX_INPUT_BYTES=
decided "one byte more than the default limit" "trusted=false reason=inputs-too-large decision=refuse"

artifacts 150 "$(several 100 coverage 5)"
run
decided "100 listed of 150, none of them an input" "trusted=false reason=too-many-inputs decision=refuse"
has "100 listed of 150: the log names the rest" "artifacts not listed: 50" "$(< "$tmp/log")"
artifacts 150 "$(several 99 coverage 5)" "$(artifact 100 sonar-input 5)"
run
decided "100 listed of 150, one of them an input" "trusted=false reason=too-many-inputs decision=refuse"

# -- Runs that did not succeed -----------------------------------------------
failed_run=(SONAR_RUN_CONCLUSION=failure SONAR_AFTER_JOB=Package)
run "${failed_run[@]}"
decided "the run failed, the job succeeded" "trusted=false reason=ok decision=analyse"
eq "the run failed: asks for the jobs of its latest attempt" \
  "repos/example/widget/actions/runs/42/jobs?filter=latest&per_page=100" "$(grep /jobs "$tmp/calls")"
run "${push[@]}" "${failed_run[@]}"
decided "push whose run failed, the job succeeded" "trusted=true reason=ok decision=analyse"

run SONAR_AFTER_JOB=Package
decided "the run succeeded" "trusted=false reason=ok decision=analyse"
eq "the run succeeded: does not ask for the jobs" "" "$(grep /jobs "$tmp/calls")"

for listed in Package=failure Package=skipped Package=cancelled "Package (1)=success" package=success; do
  run_jobs "$listed" Pin=success
  run "${failed_run[@]}"
  decided "the run failed, the job is $listed" "trusted=false reason=after-job-not-succeeded decision=skip"
done
run_jobs Package=success Package=failure
run "${failed_run[@]}"
decided "the run failed, one of two jobs of the name succeeded" \
  "trusted=false reason=after-job-not-succeeded decision=skip"
run_jobs
run "${failed_run[@]}"
decided "the run failed and has no job" "trusted=false reason=after-job-not-succeeded decision=skip"
run_jobs 'a"b=success'
run "${failed_run[@]}" 'SONAR_AFTER_JOB=a"b'
decided "the name of the job is data" "trusted=false reason=ok decision=analyse"

failing=run_jobs run "${failed_run[@]}"
decided "the run failed, the jobs cannot be read" "trusted=false reason=after-job-unknown decision=skip"
for text in '<html>' '' '{"message":"Not Found"}'; do
  printf '%s' "$text" > "$tmp/run_jobs"
  run "${failed_run[@]}"
  decided "the run failed, the jobs are '$text'" "trusted=false reason=after-job-unknown decision=skip"
done
run_jobs Package=success
jq '.total_count = 101' "$tmp/run_jobs" > "$tmp/more" && mv "$tmp/more" "$tmp/run_jobs"
run "${failed_run[@]}"
decided "the run failed, not every job is listed" "trusted=false reason=after-job-unknown decision=skip"

run SONAR_RUN_CONCLUSION=failure
decided "the run failed, no job is named" "trusted=false reason=run-not-succeeded decision=skip"
run SONAR_RUN_CONCLUSION=cancelled SONAR_AFTER_JOB=Package
decided "the run was cancelled" "trusted=false reason=run-not-succeeded decision=skip"
eq "the run was cancelled: does not ask for the jobs" "" "$(grep /jobs "$tmp/calls")"

# -- Where two reasons apply, the first check decides ------------------------
branch "$other"
run "${push[@]}" SONAR_HEAD_BRANCH=topic
decided "another branch, not its tip" "trusted=true reason=not-default-branch decision=skip"

branch "$other"
artifacts 0
run "${push[@]}"
decided "not the tip, no inputs" "trusted=true reason=not-the-tip decision=skip"

pulls
heads main
run
decided "no pull request, a branch tip here" "trusted=false reason=no-open-pull-request decision=skip"

heads main topic
artifacts 0
run
decided "a branch tip here, no inputs" "trusted=false reason=commit-of-this-repository decision=skip"

heads main
artifacts 11 "$(several 11 sonar-input 100)"
run
decided "a branch tip here, 11 artifacts" "trusted=false reason=commit-of-this-repository decision=skip"

artifacts 0
run SONAR_SCANNER=dotnet SONAR_RUNS_ON=windows-latest
decided "no inputs, a fork on Windows" "trusted=false reason=no-inputs decision=skip"

pulls "$(pull 7 rel#ease)"
run SONAR_SCANNER=dotnet SONAR_RUNS_ON=windows-latest
decided "a fork on Windows, unusual base branch" "trusted=false reason=fork-needs-linux decision=unsupported"

pulls "$(pull 7 rel#ease)"
artifacts 11 "$(several 11 sonar-input 100)"
run
decided "unusual base branch, 11 artifacts" "trusted=false reason=unusual-base-branch decision=refuse"

artifacts 11 "$(several 11 sonar-input 100)"
run SONAR_MAX_INPUT_BYTES=1
decided "11 artifacts, too many bytes" "trusted=false reason=too-many-inputs decision=refuse"

# -- Failures: exit 1, and nothing is written --------------------------------
for name in GH_TOKEN GITHUB_REPOSITORY GITHUB_OUTPUT SONAR_EVENT SONAR_HEAD_SHA SONAR_BASE_REPO_ID \
  SONAR_DEFAULT_BRANCH SONAR_RUN_ID SONAR_RUN_CONCLUSION SONAR_SCANNER SONAR_RUNS_ON; do
  run "$name="
  refused "$name is empty" "$name must be set"
done
for name in SONAR_HEAD_BRANCH SONAR_HEAD_REPO SONAR_HEAD_REPO_ID SONAR_AFTER_JOB; do
  run "$name"
  refused "$name may be empty, but not missing" "$name must be set"
done

for setting in SONAR_HEAD_SHA=0123abc SONAR_RUN_ID=42/x SONAR_RUN_ID=x/42 SONAR_MAX_INPUT_BYTES=2GB \
  SONAR_SCANNER=gradle SONAR_RUNS_ON=windows-latest SONAR_HEAD_REPO=forker "SONAR_HEAD_REPO=forker/widget&x" "SONAR_HEAD_REPO=x&forker/widget"; do
  run "$setting"
  refused "malformed $setting" "${setting%%=*} must be"
  eq "malformed $setting: asks nothing" "" "$(< "$tmp/calls")"
done

# unusable <answer> <call> <name=value…>: the call fails, and it answers something else than expected
unusable() {
  local answer="$1" call="$2" text
  shift 2
  failing="$answer" run "$@"
  refused "$answer: the call fails" "GitHub gave no usable answer to repos/example/widget/$call"
  for text in '<html>' '' '{"message":"Not Found"}'; do
    printf '%s' "$text" > "$tmp/$answer"
    run "$@"
    refused "$answer: the answer is '$text'" "GitHub gave no usable answer to repos/example/widget/$call"
  done
}
unusable branch branches/main "${push[@]}"
unusable pulls pulls
unusable heads "commits/$sha/branches-where-head"
unusable artifacts actions/runs/42/artifacts

for commit in "x$sha" "${sha}0"; do
  branch "$commit"
  run "${push[@]}"
  refused "branch: the tip is $commit" "GitHub gave no usable answer to repos/example/widget/branches/main"
done

pulls "$(pull null main)"
run
refused "a pull request without a number" "GitHub gave no usable answer to repos/example/widget/pulls"

# -- Names from outside in the log -------------------------------------------
hostile=$'x\n::error::forged\n##[error]forged'
run SONAR_EVENT="$hostile" SONAR_HEAD_BRANCH="$hostile"
decided "hostile names" "trusted=false reason=event-not-supported decision=skip"
eq "hostile names: no command in the log" "" "$(grep -E '^::error|##\[' "$tmp/log")"
run SONAR_HEAD_SHA="$hostile"
eq "hostile commit: one line, no command in it" "1 " \
  "$(($(wc -l < "$tmp/errors"))) $(grep -F '##[' "$tmp/errors")"

# -- lib.sh ------------------------------------------------------------------
call fail two words
eq "fail: exit 1, the error on stderr" "1||::error::two words" "$rc|$(< "$tmp/log")|$(< "$tmp/errors")"
call notice two words
eq "notice: goes to stdout" "0|::notice::two words|" "$rc|$(< "$tmp/log")|$(< "$tmp/errors")"

unset EXAMPLE_ONE EXAMPLE_TWO
call require_env EXAMPLE_ONE
eq "require_env: names an unset variable" "1 ::error::EXAMPLE_ONE must be set and not empty" "$rc $(< "$tmp/errors")"
EXAMPLE_ONE=x EXAMPLE_TWO="" call require_env EXAMPLE_ONE EXAMPLE_TWO
eq "require_env: names an empty variable" "1 ::error::EXAMPLE_TWO must be set and not empty" "$rc $(< "$tmp/errors")"
EXAMPLE_ONE=x EXAMPLE_TWO=y call require_env EXAMPLE_ONE EXAMPLE_TWO
eq "require_env: says nothing when all are set" "0 " "$rc $(< "$tmp/errors")"

export GITHUB_OUTPUT="$tmp/output"
: > "$tmp/output"
call set_output name $'a\nforged=b'
eq "set_output: refuses a line break and writes nothing" "1 " "$rc $(< "$tmp/output")"
call set_output name é
eq "set_output: refuses other characters and writes nothing" "1 " "$rc $(< "$tmp/output")"
call set_output empty ""
call set_output name aZ09._/+=@:-
eq "set_output: appends an empty and a safe value" $'0 empty=\nname=aZ09._/+=@:-' "$rc $(< "$tmp/output")"
GITHUB_OUTPUT="$tmp/missing/output" call set_output name value
eq "set_output: fails when it cannot write" "1" "$rc"

for name in é $'main\n' $'main\nx' "" "a b" a:b "a'b" 'a$b' a#b; do
  call is_safe_name "$name"
  eq "is_safe_name: refuses $(printf '%q' "$name")" 1 "$rc"
done
call is_safe_name aZ09._/+=@-
eq "is_safe_name: accepts every safe character" 0 "$rc"

for name in "${sha:1}" "${sha}0" "${sha^^}" "$sha"$'\n' "x$sha" ""; do
  call is_commit "$name"
  eq "is_commit: refuses $(printf '%q' "$name")" 1 "$rc"
done
call is_commit "$sha"
eq "is_commit: accepts 40 hexadecimal digits" 0 "$rc"

eq "shown: one line without a command" "\$'a\\n#\\043[error]x'" "$(shown $'a\n##[error]x')"
eq "shown: breaks up every command" "\$'\\n#\\043[a]##\\043[b]'" "$(shown $'\n##[a]###[b]')"
eq "shown: a safe name stays as it is" "feature/A-1" "$(shown feature/A-1)"
eq "shown: an empty value can be seen" "''" "$(shown "")"
eq "shown: the same in every locale" "\$'\\303\\251'" "$( (LC_ALL=C.UTF-8; shown é) 2> /dev/null)"

# -- The file itself, with a gh on the path that passes its call to github ----
mkdir "$tmp/bin"
printf '#!/usr/bin/env bash\n[[ "$1" == api ]] && shift && github "$@"\n' > "$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
export tmp sha failing query default
export -f github
start=(env PATH="$tmp/bin:$PATH" bash "$here/decide.sh")
run
decided "decide.sh as a file, gh answers" "trusted=false reason=ok decision=analyse"
eq "decide.sh as a file: decision is the last line" "decision=analyse" "$(tail -n 1 "$tmp/output")"
failing=artifacts run
refused "decide.sh as a file, gh fails" "GitHub gave no usable answer to repos/example/widget/actions/runs/42/artifacts"

if [[ "$failed" -ne 0 ]]; then echo "decide tests FAILED"; exit 1; fi
echo "All decide tests passed."
