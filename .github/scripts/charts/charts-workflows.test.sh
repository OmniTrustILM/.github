#!/usr/bin/env bash
# Runs steps of the reusable chart workflows, taken from the workflow files, on
# small sample charts.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflows="$(cd "$here/../../workflows" && pwd)"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

release_step="Check for non-develop versions (release PRs)"
select_step="Select charts to publish"
umbrella_step="Select the umbrella chart"
branch_step="Check the branch"

# chart <name> <version> [<dependency> <version>]: writes a sample chart, with a lock
# when it has a dependency.
chart() {
  local name="$1" version="$2" dependency="${3:-}" dependency_version="${4:-}"
  local file="$tmp/charts/$name/Chart.yaml"
  mkdir -p "$tmp/charts/$name"
  printf 'apiVersion: v2\nname: %s\nversion: %s\n' "$name" "$version" > "$file"
  if [[ -n "$dependency" ]]; then
    dependencies "$dependency" "$dependency_version" | tee -a "$file" > "$tmp/charts/$name/Chart.lock"
  fi
}

dependencies() {
  local name="$1" version="$2"
  printf 'dependencies:\n  - name: %s\n    version: "%s"\n    repository: oci://example.com/charts\n' "$name" "$version"
}

# expect <case> <pass|refuse> <text> <workflow> <step> [VAR=value ...]: runs the step
# with the variables; the text must be in its log or in the files it writes.
expect() {
  local name="$1" want="$2" text="$3" script out got=pass
  script="$(step="$5" yq '.jobs[].steps[] | select(.name == strenv(step)) | .run' "$workflows/$4")"
  shift 5
  if [[ -z "$script" ]]; then echo "FAIL $name: no such step"; fail=1; return; fi
  : > "$tmp/env"; : > "$tmp/summary"
  out="$(cd "$tmp" && env GITHUB_ENV="$tmp/env" GITHUB_STEP_SUMMARY="$tmp/summary" "$@" bash -e -c "$script" 2>&1)" || got=refuse
  out+=$'\n'"$(cat "$tmp/env" "$tmp/summary")"
  if [[ "$got" == "$want" && "$out" == *"$text"* ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: $got, expected $want with '$text': $out"; fail=1
  fi
}

chart plain 1.0.0
chart released 1.0.0 base 2.1.0
chart develop-dependency 1.0.0 base 2.1.0-1-develop
chart floating-dependency 1.0.0 base 0.0.0
chart range 1.0.0 base ">=2.0.0-0"
dependencies base 2.1.0-develop > "$tmp/charts/range/Chart.lock"
chart unlocked 1.0.0 base ">=2.0.0-0"
rm "$tmp/charts/unlocked/Chart.lock"
chart development 1.1.0-develop base 2.1.0-1-develop

for case in "charts-test.yml|$release_step" "charts-publish.yml|$select_step"; do
  workflow="${case%%|*}"; step="${case#*|}"
  run() {
    local name="$1" want="$2" text="$3" charts="$4"
    expect "$workflow: $name" "$want" "$text" "$workflow" "$step" GITHUB_REF_TYPE=tag GITHUB_REF_NAME=1.0.0 changed_charts="$charts"
  }
  run "a chart without dependencies" pass "" charts/plain
  run "a released dependency" pass "" charts/released
  run "a -develop dependency" refuse "base 2.1.0-1-develop" charts/develop-dependency
  run "a 0.0.0 dependency" refuse "base 0.0.0" charts/floating-dependency
  run "a range locked to a -develop version" refuse "base 2.1.0-develop" charts/range
  run "dependencies without a lock" refuse "no Chart.lock" charts/unlocked
  run "one refused chart among others" refuse "base 2.1.0-1-develop" $'charts/plain\ncharts/develop-dependency'
done

expect "a branch publishes a development chart with a -develop dependency" pass "charts/development" \
  charts-publish.yml "$select_step" GITHUB_REF_TYPE=branch changed_charts=charts/development

tag() {
  local name="$1" want="$2" text="$3" tag="$4" charts="$5"
  expect "tag $tag: $name" "$want" "$text" charts-publish.yml "$select_step" \
    GITHUB_REF_TYPE=tag GITHUB_REF_NAME="$tag" changed_charts="$charts"
}
tag "publishes the chart of that version" pass "charts/plain" 1.0.0 charts/plain
tag "refuses a chart of another version" refuse "does not match the version '1.0.0' of chart plain" 1.0.1 charts/plain
tag "refuses a prefixed tag" refuse "does not match" v1.0.0 charts/plain
tag "refuses a development chart" refuse "does not match the version '1.1.0-develop'" 1.1.0 charts/development
tag "refuses one other version among the charts" refuse "of chart development" 1.0.0 $'charts/plain\ncharts/development'
tag "skips a development version" pass "a tag publishes only release versions" 1.1.0-develop charts/development

branch() {
  local name="$1" want="$2" text="$3" ref="$4" default="${5-main}"
  expect "branch run: $name" "$want" "$text" charts-publish.yml "$branch_step" \
    DEFAULT_BRANCH="$default" GITHUB_REF="$ref"
}
branch "passes on the default branch" pass "" refs/heads/main
branch "refuses another branch" refuse "not from refs/heads/feature" refs/heads/feature
branch "refuses a branch that only starts like the default one" refuse "not from" refs/heads/main-2
branch "refuses a pull request" refuse "not from" refs/pull/1/merge
branch "refuses a tag named like the default branch" refuse "not from" refs/tags/main
branch "refuses when the default branch is unknown" refuse "not from" refs/heads/main ""

umbrella() {
  local name="$1" want="$2" text="$3" chart="$4" ref="$5"
  expect "manual run: $name" "$want" "$text" charts-publish.yml "$umbrella_step" \
    DEFAULT_BRANCH=main UMBRELLA_CHART="$chart" GITHUB_REF="$ref"
}
umbrella "publishes only the umbrella" pass $'changed=true\numbrella=charts/development\nchanged_charts=charts/development' \
  ./charts/development/ refs/heads/main
umbrella "needs an umbrella" refuse "umbrella-chart" "" refs/heads/main
umbrella "needs a chart in the umbrella directory" refuse "has no Chart.yaml" charts/missing refs/heads/main
umbrella "refuses another branch" refuse "only from main" charts/development refs/heads/feature
umbrella "refuses a tag" refuse "only from main" charts/development refs/tags/main

exit "$fail"
