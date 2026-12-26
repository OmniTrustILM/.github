#!/usr/bin/env bash
# Tests build-manifest.sh with docker stubbed: success, retry on exit code 2,
# no retry on check findings, timeout, and the arguments passed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build="$here/build-manifest.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/source" "$tmp/out"
echo "# Notes" > "$tmp/notes.md"

# The stub takes its exit codes in turn from $RCS, one per line; the last one
# repeats. On exit code 0 it writes the manifest to the /out mount.
cat > "$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
n=$(wc -l < "$STUB_LOG" | tr -d " ")
rc=$(sed -n "${n}p" "$RCS")
[[ -n "$rc" ]] || rc=$(tail -n 1 "$RCS")
out_mount=""
prev=""
for a in "$@"; do
  if [[ "$prev" == -v && "$a" == *:/out ]]; then out_mount="${a%:/out}"; fi
  prev="$a"
done
case "$rc" in
  0) echo "kind: ReleaseManifest" > "$out_mount/manifest.yaml" ;;
  *) echo "refusal $n" >&2 ;;
esac
exit "$rc"
STUB
chmod +x "$tmp/bin/docker"

fail=0
pass() { echo "ok   $1"; }
flunk() { echo "FAIL $1"; fail=1; }

# run <timeout-minutes> <rc>... : runs the script with the stub returning rcs.
run() {
  local timeout="$1"; shift
  printf '%s\n' "$@" > "$tmp/rcs"
  : > "$tmp/docker.log"
  rm -f "$tmp/out/manifest.yaml"
  set +e
  PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/docker.log" RCS="$tmp/rcs" \
    IMAGE=registry.example.com/connector-check:1.1.0 SOURCE_DIR="$tmp/source" TAG=v1.2.0 \
    REPOSITORY_URL=https://github.com/OmniTrustILM/example-connector VISIBILITY=internal \
    NOTES_FILE="$tmp/notes.md" OUT="$tmp/out/manifest.yaml" TIMEOUT_MINUTES="$timeout" \
    RETRY_INTERVAL=0 DOCKER_CONFIG_FILE="${DOCKER_CONFIG_FILE:-$tmp/none.json}" \
    CHART_REPOSITORY="${CHART_REPOSITORY:-}" INSTALLERS_FILE="${INSTALLERS_FILE:-}" bash "$build" >"$tmp/log" 2>&1
  rc=$?
  set -e
  calls=$(wc -l < "$tmp/docker.log" | tr -d ' ')
}

run 1 0
if [[ "$rc" -eq 0 && "$calls" -eq 1 && -f "$tmp/out/manifest.yaml" ]]; then pass "first attempt succeeds"; else flunk "first attempt: rc=$rc calls=$calls"; fi
args="$(cat "$tmp/docker.log")"
for want in "release-manifest --ref v1.2.0 --repository https://github.com/OmniTrustILM/example-connector --visibility internal --notes-file /notes.md --out /out/manifest.yaml /repo" \
  "$tmp/source:/repo:ro" "--user $(id -u):$(id -g)"; do
  if [[ "$args" == *"$want"* ]]; then pass "passes '$want'"; else flunk "missing '$want' in: $args"; fi
done
if [[ "$args" != *"--chart-repository"* && "$args" != *"/tmp/.docker/config.json"* && "$args" != *"installers"* ]]; then
  pass "no chart repository, Docker config or installers file unless given"
else
  flunk "unexpected optional arguments: $args"
fi

echo '{}' > "$tmp/config.json"
DOCKER_CONFIG_FILE="$tmp/config.json" CHART_REPOSITORY=oci://registry.example.com/charts run 1 0
args="$(cat "$tmp/docker.log")"
if [[ "$args" == *"$tmp/config.json:/tmp/.docker/config.json:ro"* && "$args" == *"--chart-repository oci://registry.example.com/charts"* ]]; then
  pass "mounts the Docker config and passes the chart repository"
else
  flunk "optional arguments: $args"
fi

echo '[]' > "$tmp/installers.json"
INSTALLERS_FILE="$tmp/installers.json" run 1 0
args="$(cat "$tmp/docker.log")"
if [[ "$args" == *"$tmp/installers.json:/installers.json:ro"* && "$args" == *"--installers-file /installers.json --out"* ]]; then
  pass "mounts and passes the installers file"
else
  flunk "installers file: $args"
fi

run 1 2 2 0
if [[ "$rc" -eq 0 && "$calls" -eq 3 ]]; then pass "retries exit code 2, then succeeds"; else flunk "retry then success: rc=$rc calls=$calls"; fi

run 1 1
if [[ "$rc" -eq 1 && "$calls" -eq 1 ]] && grep -q "refusal 1" "$tmp/log"; then pass "exit code 1 fails at once with the findings"; else flunk "exit 1: rc=$rc calls=$calls"; fi

run 1 2 1
if [[ "$rc" -eq 1 && "$calls" -eq 2 ]]; then pass "findings after a retry fail at once"; else flunk "2 then 1: rc=$rc calls=$calls"; fi

run 1 125
if [[ "$rc" -eq 1 && "$calls" -eq 1 ]] && grep -q "exit code 125" "$tmp/log"; then pass "other exit codes fail at once"; else flunk "exit 125: rc=$rc calls=$calls"; fi

run 0 2
if [[ "$rc" -eq 1 && "$calls" -eq 1 ]] && grep -q "refusal 1" "$tmp/log" && grep -q "after 0 minute" "$tmp/log"; then
  pass "timeout fails with the last error"
else
  flunk "timeout: rc=$rc calls=$calls"; cat "$tmp/log"
fi

run x 0
if [[ "$rc" -eq 1 && "$calls" -eq 0 ]]; then pass "invalid timeout fails before running"; else flunk "invalid timeout: rc=$rc calls=$calls"; fi

if [[ "$fail" -ne 0 ]]; then echo "build-manifest tests FAILED"; exit 1; fi
echo "All build-manifest tests passed."
