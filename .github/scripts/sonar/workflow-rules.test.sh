#!/usr/bin/env bash
# Tests the fixed rules of the reusable Sonar workflow and of the sonar-inputs
# action. Every rule is a jq filter that prints whatever breaks it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "jq required for these tests" >&2; exit 1; }

fail=0

pass() { echo "ok   $1"; }
flunk() { echo "FAIL $1"; fail=1; }

# load <path>: sets file, label and json for the checks that follow.
load() {
  file="$root/$1"
  label="${1##*/}"
  [[ -f "$file" ]] || { flunk "$1 exists"; return 1; }
  if ! json="$(yq -o=json '.' "$file")" ||
    ! jq -es 'length == 1 and (.[0] | type == "object")' <<<"$json" >/dev/null; then
    flunk "$1 is a YAML mapping"; return 1
  fi
}

defs='
def values_of(key): [.. | objects | select(has(key)) | .[key]];
def uses(prefix): (.uses // "") | ascii_downcase | startswith(prefix);
def title: .name // .uses // .run;
'

# check <case> <filter>: no output passes; output or a jq error fails.
check() {
  local out
  if out="$(jq -c "$defs $2" <<<"$json" 2>&1)" && [[ -z "$out" ]]; then
    pass "$label: $1"
  else
    flunk "$label: $1: ${out//$'\n'/ }"
  fi
}

common_checks() {
  local out rc

  check "no expression inside run" '
    values_of("run") | map(strings)
    | if . == [] then "no run text" else .[] | select(contains("${{")) end'

  check "every uses is pinned to a commit and not local" '
    values_of("uses")
    | if . == [] then "no uses"
      else .[] | select((test("@[0-9a-f]{40}\\z") | not) or startswith("./")) end'

  check "no cache action" '
    values_of("uses")
    | if . == [] then "no uses" else .[] | select(ascii_downcase | startswith("actions/cache")) end'

  # Reads the raw file, so that comments count too.
  rc=0
  out="$(grep -nE 'secrets: *inherit' "$file" 2>&1)" || rc=$?
  if [[ "$rc" -eq 1 ]]; then
    pass "$label: no inherited secrets"
  else
    flunk "$label: no inherited secrets: ${out//$'\n'/ }"
  fi
}

workflow_checks() {
  check "the inputs, each a text that may be left out" '
    (.on.workflow_call.inputs // {} | map_values([.required, .type, .default]))
    | select(. != {
        "java-version": [false, "string", ""], "organization": [false, "string", "ilm"],
        "scanner": [false, "string", "cli"], "project-key": [false, "string", ""],
        "dotnet-version": [false, "string", ""], "runs-on": [false, "string", "ubuntu-latest"],
        "after-job": [false, "string", ""]
      })'

  check "jobs are decide, analyze and report" '
    (.jobs // {} | keys) | select(. != ["analyze", "decide", "report"])'

  check "every job has a numeric timeout" '
    .jobs // {}
    | if . == {} then "no jobs"
      else to_entries[] | select(.value["timeout-minutes"] | type != "number") | .key end'

  check "analyze has the permissions of the caller, so nothing sets them" '
    (select(has("permissions")) | "at the top level"),
    (.jobs.analyze | if . == null then "no job analyze" elif has("permissions") then "on analyze" else empty end)'

  check "permissions of decide" '
    .jobs.decide.permissions
    | select(. != {"actions": "read", "contents": "read", "pull-requests": "read"})'

  check "permissions of report" '
    .jobs.report.permissions | select(. != {})'

  check "no concurrency on the workflow or on decide" '
    (select(has("concurrency")) | "on the workflow"),
    (.jobs.decide
     | if . == null then "no job decide"
       elif has("concurrency") then "on decide"
       else empty end)'

  check "a run that did not succeed is considered only when it failed and a job is named" '
    .jobs.decide.if // "" | gsub("\\s+"; " ")
    | select(startswith("(github.event.workflow_run.conclusion == '\''success'\'' || (inputs.after-job != '\'''\'' && "
        + "github.event.workflow_run.conclusion == '\''failure'\'')) && ") | not)'

  check "decide.sh is told the result of the run and the job" '
    [.jobs.decide.steps[]?
     | select(.run == "bash \"$RUNNER_TEMP/sonar/scripts/decide.sh\"") | .env | [.SONAR_RUN_CONCLUSION, .SONAR_AFTER_JOB]]
    | select(. != [["${{ github.event.workflow_run.conclusion }}", "${{ inputs.after-job }}"]])'

  check "decide.sh is told the scanner and the runner" '
    [.jobs.decide.steps[]?
     | select(.run == "bash \"$RUNNER_TEMP/sonar/scripts/decide.sh\"") | .env | [.SONAR_SCANNER, .SONAR_RUNS_ON]]
    | select(. != [["${{ inputs.scanner }}", "${{ inputs.runs-on }}"]])'

  check "decide shows that the analysis is running, and only then" '
    [.jobs.decide.steps[]?
     | select(.run == "bash \"$RUNNER_TEMP/sonar/scripts/report-status.sh\"")
     | [.id, .if, .env.SONAR_ANALYZE_RESULT, .["continue-on-error"]]]
    | select(. != [["running", "steps.decide.outputs.decision == '\''analyse'\''", "running", true]])'

  check "report runs whenever there is a decision other than skip, also after a cancelled job" '
    .jobs.report
    | [.needs, .if]
    | select(. != [["decide", "analyze"], "always() && !contains(fromJSON('\''[\"\", \"skip\"]'\''), needs.decide.outputs.decision)"])'

  check "report completes the check that decide created" '
    [.jobs.decide.outputs.check_run, (.jobs.report.steps[]?
      | select(.run == "bash \"$RUNNER_TEMP/sonar/scripts/report-status.sh\"") | .env.SONAR_CHECK_RUN)]
    | select(. != ["${{ steps.running.outputs.check_run }}", "${{ needs.decide.outputs.check_run }}"])'

  # The key of the app must never be on the runner that gets the files of a pull request.
  check "only decide and report create a token of the app, which may do nothing but report checks" '
    [.jobs // {} | to_entries[] | .key as $job | .value.steps[]?
     | select(uses("actions/create-github-app-token@")) | [$job, .id, .with]]
    | select(. != [["decide", "report"][] | [., "app", {
        "app-id": "${{ secrets.SONAR_GH_APP_ID }}",
        "private-key": "${{ secrets.SONAR_GH_APP_PRIVATE_KEY }}",
        "permission-checks": "write"
      }]])'

  check "the check is reported with the token of the app" '
    [.jobs[]?.steps[]? | select(.run == "bash \"$RUNNER_TEMP/sonar/scripts/report-status.sh\"") | .env.GH_TOKEN]
    | select(. != ["${{ steps.app.outputs.token }}", "${{ steps.app.outputs.token }}"])'

  check "analyze runs on the chosen runner, the other jobs on ubuntu-latest" '
    .jobs // {} | map_values(.["runs-on"])
    | select(. != {"decide": "ubuntu-latest", "analyze": "${{ inputs.runs-on }}", "report": "ubuntu-latest"})'

  check "concurrency of analyze" '
    .jobs.analyze.concurrency
    | select(. != {
        "group": "sonar-${{ needs.decide.outputs.event }}-${{ needs.decide.outputs.pr_number }}",
        "cancel-in-progress": false
      })'

  check "analyze runs only on the decision to analyse" '
    .jobs.analyze
    | [.needs, .if]
    | select(. != ["decide", "needs.decide.outputs.decision == '\''analyse'\''"])'

  # A step over its limit fails the job, and the check says so; a job over its own ends as cancelled.
  # The runner sets no limit for a number below 1.
  check "every step of analyze has a limit, and all end before the job" '
    def limit: .["timeout-minutes"] | numbers | select(. >= 1);
    (.jobs.analyze.steps // []) as $steps
    | .jobs.analyze["timeout-minutes"] as $job
    | ([$steps[] | limit] | add) as $sum
    | if $steps == [] then "no step in analyze"
      else ($steps[] | select([limit] == []) | title),
        ({$sum, $job} | select(($job | type) != "number" or $sum >= $job))
      end'

  check "only the steps of the scanners get the token, never the build" '
    ([.jobs // {} | to_entries[] | .key as $job | .value.steps[]?
      | select(.env | objects | has("SONAR_TOKEN"))
      | [$job, .run // title, .env.SONAR_TOKEN]]
     | select(. != [("run-scanner", "dotnet-begin", "dotnet-end")
         | ["analyze", "bash \"$RUNNER_TEMP/sonar/scripts/\(.).sh\"",
             "${{ secrets.SONAR_TOKEN || steps.sonarcloud.outputs.sonar-token }}"]])
     | {steps_with_token: .}),
    ([.. | strings | select(test("\\bsecrets\\b"; "i"))] | sort
     | select(. != (["SONAR_TOKEN != '\'''\''", ("SONAR_TOKEN || steps.sonarcloud.outputs.sonar-token" | ., ., .),
         "SONAR_GH_APP_ID", "SONAR_GH_APP_ID", "SONAR_GH_APP_PRIVATE_KEY",
         "SONAR_GH_APP_PRIVATE_KEY"] | map("${{ secrets." + . + " }}") | sort))
     | {values_with_secrets: .})'

  check "a token is asked for only without a stored one, and does not get into the environment of the job" '
    [.jobs.analyze.env, (.jobs[]?.steps[]? | select(uses("sonarsource/sonarqube-auth-action@")) | [.id, .if, .with])]
    | select(. != [{"HAS_STORED_TOKEN": "${{ secrets.SONAR_TOKEN != '\'''\'' }}"},
        ["sonarcloud", "env.HAS_STORED_TOKEN != '\''true'\''", {"export-env": false}]])'

  check "the token that was asked for goes nowhere else" '
    [.. | strings | select(test("steps\\.sonarcloud|steps\\[|toJSON\\(steps"; "i"))]
    | select(length != 3 or unique != ["${{ secrets.SONAR_TOKEN || steps.sonarcloud.outputs.sonar-token }}"])'

  check "a caller may leave out the stored token, but not the key of the app" '
    .on.workflow_call.secrets | map_values(.required)
    | select(. != {"SONAR_TOKEN": false, "SONAR_GH_APP_ID": true, "SONAR_GH_APP_PRIVATE_KEY": true})'

  check "each step of a scanner runs only for it, in this order" '
    def step: (.run // "") | capture("\\Abash \"\\$RUNNER_TEMP/sonar/scripts/(?<name>[a-z-]+)\\.sh\"\\z") | .name;
    [.jobs.analyze.steps[]? | .if as $if | step | [., $if]]
    | select(. != [
        ["prepare-tree", null], ["write-settings", "inputs.scanner == '\''cli'\''"],
        ["run-scanner", "inputs.scanner == '\''cli'\''"], ["dotnet-begin", "inputs.scanner == '\''dotnet'\''"],
        ["dotnet-build", "inputs.scanner == '\''dotnet'\''"], ["dotnet-end", "inputs.scanner == '\''dotnet'\''"]
      ])'

  check "each tool is installed for its scanner" '
    def tool: (.uses // "" | ascii_downcase | capture("\\A(?<name>sonarsource/[a-z-]+|actions/setup-[a-z]+)@") | .name),
      (.run // "" | capture("\\A(?<name>dotnet tool install) ") | .name);
    [.jobs.analyze.steps[]? | .if as $if | tool | [., $if]]
    | select(. != [
        ["sonarsource/sonarqube-scan-action", "inputs.scanner == '\''cli'\''"],
        ["actions/setup-java", "inputs.java-version != '\'''\''"],
        ["actions/setup-dotnet", "inputs.scanner == '\''dotnet'\''"], ["dotnet tool install", "inputs.scanner == '\''dotnet'\''"],
        ["sonarsource/sonarqube-auth-action", "env.HAS_STORED_TOKEN != '\''true'\''"]
      ])'

  check "every script of analyze learns from decide whether the code is trusted" '
    [.jobs.analyze.steps[]? | select((.run // "") | startswith("bash ")) | .env.SONAR_TRUSTED]
    | select(length != 6 or unique != ["${{ needs.decide.outputs.trusted }}"])'

  # Without an id, no later step can read an output of the scan.
  check "the steps with the token have no id" '
    [.jobs[]?.steps[]? | select(.env | objects | has("SONAR_TOKEN"))]
    | if . == [] then "no step with SONAR_TOKEN" else .[] | select(has("id")) | title end'

  # A script from another commit would run with the key of the app or the token.
  check "every job takes its scripts from the commit of this workflow" '
    [.jobs // {} | to_entries[]
     | [.key, ([.value.steps[]? | select(uses("actions/checkout@") and .with.path == "tooling")
         | [.with.repository, .with.ref]])]]
    | select(. != [("decide", "analyze", "report")
        | [., [["${{ fromJSON(toJSON(job)).workflow_repository }}", "${{ fromJSON(toJSON(job)).workflow_sha }}"]]]])'

  check "the only other checkout is the analysed commit" '
    [.jobs // {} | to_entries[] | .key as $job | .value.steps[]?
     | select(uses("actions/checkout@") and .with.path != "tooling") | [$job, .with.repository, .with.ref]]
    | select(. != [["analyze", null, "${{ github.event.workflow_run.head_sha }}"]])'

  check "checkouts keep no credentials" '
    [.jobs[]?.steps[]? | select(uses("actions/checkout@"))]
    | if . == [] then "no checkout"
      else .[] | select(.with["persist-credentials"] != false) | title end'

  check "setup actions use no cache" '
    [.jobs[]?.steps[]? | select(uses("actions/setup-"))]
    | if . == [] then "no setup action"
      else .[] | select(.with // {} | has("cache")) | title end'

  # Once a file of a pull request is on the runner, only the scripts run.
  check "tools are installed before the files of a pull request arrive" '
    def download: uses("actions/download-artifact@");
    def checkout_head:
      uses("actions/checkout@") and .with.ref == "${{ github.event.workflow_run.head_sha }}";
    def script:
      (.run // "") | test("\\Abash \"\\$RUNNER_TEMP/sonar/scripts/[a-z-]+\\.sh\"\\z");
    (.jobs.analyze.steps // [])
    | [to_entries[] | select(.value | download) | .key] as $downloads
    | [to_entries[] | select(.value | checkout_head) | .key] as $checkouts
    | if $downloads == [] then "no download of the handed-over files"
      elif $checkouts == [] then "no checkout of the analysed commit"
      else ($downloads + $checkouts | min) as $first
        | .[$first:][] | select((download or checkout_head or script) | not) | title
      end'

  check "no script of analyze starts in the workspace" '
    .jobs.analyze
    | [.defaults.run["working-directory"], (.steps[]? | .["working-directory"] // empty)]
    | select(. != [".."])'

  local folders='{
    "SONAR_TREE": "${{ github.workspace }}",
    "SONAR_INPUTS": "${{ runner.temp }}/sonar/inputs",
    "SONAR_WORK_DIR": "${{ runner.temp }}/sonar/work",
    "SONAR_CWD": "${{ runner.temp }}/sonar/cwd",
    "SONAR_FORK_PATH": "${{ runner.temp }}/sonar/bin",
    "SONAR_FORK_HOME": "${{ runner.temp }}/sonar/home",
    "SONAR_BUILD_DIR": "${{ runner.temp }}/sonar/build",
    "SONAR_DOTNET_BIN": "${{ runner.temp }}/sonar/dotnet/dotnet-sonarscanner"
  }'

  check "analyze keeps its folders apart" "$folders"' as $folders
    | [.jobs.analyze.steps[]?.env | objects] as $envs
    | $folders | to_entries[] | . as $folder
    | [$envs[] | select(has($folder.key)) | .[$folder.key]]
    | select(. == [] or any(.[]; . != $folder.value))
    | {($folder.key): .}'

  check "the settings files have a folder of their own" '
    [.jobs.analyze.steps[]?.env | objects | .SONAR_SETTINGS_FILE | values] | unique
    | select(. != [("SonarQube.Analysis.xml", "sonar-project.properties")
        | "${{ runner.temp }}/sonar/settings/" + .])'

  check "the files are downloaded into the inputs folder" "$folders"' as $folders
    | [.jobs.analyze.steps[]? | select(uses("actions/download-artifact@")) | .with.path]
    | select(. == [] or any(.[]; . != $folders.SONAR_INPUTS))'

  check "report reads only results, decision, reason and check of other jobs" '
    .jobs.report
    | if . == null then "no job report"
      else .. | strings
        | select(
            gsub("\\bneeds\\.(decide\\.(result|outputs\\.(decision|reason|check_run))|analyze\\.result)(?![\\w.\\[-])"; "")
            | test("\\bneeds\\b"; "i"))
      end'
}

if load .github/workflows/sonar.yml; then
  common_checks
  workflow_checks
fi
if load .github/actions/sonar-inputs/action.yml; then
  common_checks
fi

if [[ "$fail" -ne 0 ]]; then echo "workflow-rules tests FAILED"; exit 1; fi
echo "All workflow-rules tests passed."
