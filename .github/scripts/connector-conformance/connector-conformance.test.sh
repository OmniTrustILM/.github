#!/usr/bin/env bash
# Runs steps of the reusable conformance workflow, taken from the workflow file,
# with stubs for docker, curl and sleep.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../../workflows/connector-conformance.yml"

command -v yq >/dev/null 2>&1 || { echo "yq required for these tests" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

mkdir "$tmp/bin"
# Each stub logs its call. curl prints the status of an endpoint: 503 before its
# V1_AFTER-th or V2_AFTER-th call, then V1 or V2.
cat > "$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
exit "${DOCKER_EXIT:-0}"
STUB
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl ${*: -1}" >> "$CALLS"
case "${*: -1}" in
  */v1) after="${V1_AFTER:-1}" status="${V1:-404}" ;;
  */v2/info) after="${V2_AFTER:-1}" status="${V2:-200}" ;;
esac
[ "$(grep -cxF "curl ${*: -1}" "$CALLS")" -ge "$after" ] || status=503
printf '%s' "$status"
STUB
printf '#!/bin/sh\n' > "$tmp/bin/sleep"
chmod +x "$tmp/bin/"*
touch "$tmp/connector.yaml"

# expect <case> <pass|fail> <step> <text> [VAR=value ...]: runs the step; the text
# must be in its log, its outputs or the logged calls. A text that starts with !
# must not be there.
expect() {
  local name="$1" want="$2" text="$4" script out got=pass found=no
  script="$(step="$3" yq '.jobs[].steps[] | select(.name == strenv(step)) | .run' "$workflow")"
  shift 4
  if [[ -z "$script" ]]; then echo "FAIL $name: no such step"; fail=1; return; fi
  : > "$tmp/output"; : > "$tmp/calls"
  out="$(cd "$tmp" && env PATH="$tmp/bin:$PATH" CALLS="$tmp/calls" GITHUB_OUTPUT="$tmp/output" \
    GITHUB_WORKSPACE=/work RUNNER_TEMP="$tmp" "$@" bash -e -c "$script" 2>&1)" || got=fail
  out+=$'\n'"$(cat "$tmp/output" "$tmp/calls")"$'\n'
  [[ "$out" == *"${text#!}"* ]] && found=yes
  if [[ "$got" == "$want" && ( "$text" == !* && "$found" == no || "$text" != !* && "$found" == yes ) ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: $got, expected $want with '$text': $out"; fail=1
  fi
}

start="Start the connector"
file=CONNECTOR_COMPOSE_FILE=connector.yaml
none=CONNECTOR_COMPOSE_FILE=missing.yaml
expect "no Compose file starts nothing" pass "$start" "!docker" "$none" URL=
expect "no Compose file keeps the given URL" pass "$start" "url=http://example.com" "$none" URL=http://example.com
expect "a Compose file is built and started" pass "$start" "docker compose --file connector.yaml up --build --detach --wait" "$file" URL=
expect "a Compose file has a default URL" pass "$start" "url=http://127.0.0.1:8080" "$file" URL=
expect "a given URL wins over the default" pass "$start" "url=http://127.0.0.1:9000" "$file" URL=http://127.0.0.1:9000
poll=$'curl http://127.0.0.1:8080/v1\ncurl http://127.0.0.1:8080/v2/info\n'
expect "a slow connector is waited for" pass "$start" "$poll$poll$poll" "$file" URL= V1_AFTER=3 V2_AFTER=3
expect "a slow v1 of a dual connector is waited for" pass "$start" "$poll$poll" "$file" URL= V1=200 V1_AFTER=2
expect "a slow v2 of a dual connector is waited for" pass "$start" "$poll$poll" "$file" URL= V1=200 V2_AFTER=2
expect "a connector that serves only v1 is found" pass "$start" "!$poll$poll" "$file" URL= V1=200 V2=404
expect "a v1 connector that answers 500 to v2 is found" pass "$start" "!$poll$poll" "$file" URL= V1=200 V2=500
expect "a connector that never answers fails" fail "$start" "not ready at http://127.0.0.1:8080: /v1 and /v2/info answer 503 503" "$file" URL= V1_AFTER=1000 V2_AFTER=1000
expect "a server that is no connector fails" fail "$start" "answer 404 404" "$file" URL= V2=404
expect "a failed start fails" fail "$start" "!url=" "$file" URL= DOCKER_EXIT=1

check="Run connector-check"
pins=(IMAGE=check VERSION=1.0.0 RULES=1.0.0 MODE=enforce)
expect "without a URL the check runs in its own network" pass "$check" "docker run --rm -v /work:/repo:ro check:1.0.0 check --rules 1.0.0 --format json /repo" "${pins[@]}" URL=
expect "with a URL the check reaches the host" pass "$check" "--network host check:1.0.0 check --rules 1.0.0 --format json --url http://127.0.0.1:8080 /repo" "${pins[@]}" URL=http://127.0.0.1:8080
expect "the exit code of the check is handed on" pass "$check" "exit-code=1" "${pins[@]}" URL= DOCKER_EXIT=1

exit "$fail"
