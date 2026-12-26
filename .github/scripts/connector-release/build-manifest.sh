#!/usr/bin/env bash
# Builds the release manifest of a connector release with connector-check
# release-manifest. The image, the chart and their signatures may still be on
# their way when the release is published, so a refusal (exit code 2) is
# retried every RETRY_INTERVAL seconds until TIMEOUT_MINUTES have passed. Check
# findings (exit code 1) and any other failure fail at once.
#
# Reads: IMAGE (connector-check image reference), SOURCE_DIR (full clone of
#        the source repository), TAG, REPOSITORY_URL, VISIBILITY, NOTES_FILE,
#        OUT (manifest path, in a directory of its own: the container may
#        write there), TIMEOUT_MINUTES, CHART_REPOSITORY (optional),
#        INSTALLERS_FILE (optional, the released installers),
#        RETRY_INTERVAL (optional, default 30), DOCKER_CONFIG_FILE (optional,
#        default ~/.docker/config.json, mounted read-only when it exists)
set -euo pipefail

: "${IMAGE:?}" "${SOURCE_DIR:?}" "${TAG:?}" "${REPOSITORY_URL:?}" "${VISIBILITY:?}"
: "${NOTES_FILE:?}" "${OUT:?}" "${TIMEOUT_MINUTES:?}"
interval="${RETRY_INTERVAL:-30}"
docker_config="${DOCKER_CONFIG_FILE:-$HOME/.docker/config.json}"

[[ "$TIMEOUT_MINUTES" =~ ^[0-9]+$ ]] || { echo "::error::timeout-minutes must be a whole number, got '$TIMEOUT_MINUTES'"; exit 1; }

mkdir -p "$(dirname "$OUT")"
out_dir="$(cd "$(dirname "$OUT")" && pwd)"
out_name="$(basename "$OUT")"

run=(docker run --rm --user "$(id -u):$(id -g)"
  -v "$(cd "$SOURCE_DIR" && pwd):/repo:ro"
  -v "$(cd "$(dirname "$NOTES_FILE")" && pwd)/$(basename "$NOTES_FILE"):/notes.md:ro"
  -v "$out_dir:/out")
if [[ -f "$docker_config" ]]; then
  run+=(-v "$docker_config:/tmp/.docker/config.json:ro")
fi
if [[ -n "${INSTALLERS_FILE:-}" ]]; then
  run+=(-v "$(cd "$(dirname "$INSTALLERS_FILE")" && pwd)/$(basename "$INSTALLERS_FILE"):/installers.json:ro")
fi
run+=("$IMAGE" release-manifest --ref "$TAG" --repository "$REPOSITORY_URL"
  --visibility "$VISIBILITY" --notes-file /notes.md)
if [[ -n "${CHART_REPOSITORY:-}" ]]; then
  run+=(--chart-repository "$CHART_REPOSITORY")
fi
if [[ -n "${INSTALLERS_FILE:-}" ]]; then
  run+=(--installers-file /installers.json)
fi
run+=(--out "/out/$out_name" /repo)

err="$(mktemp)"
trap 'rm -f "$err"' EXIT
deadline=$(($(date +%s) + TIMEOUT_MINUTES * 60))
attempt=0

while :; do
  attempt=$((attempt + 1))
  set +e
  "${run[@]}" 2>"$err"
  rc=$?
  set -e
  case "$rc" in
    0)
      echo "Release manifest for $TAG written after $attempt attempt(s)"
      exit 0
      ;;
    2)
      if (($(date +%s) >= deadline)); then
        cat "$err" >&2
        echo "::error::release-manifest still refuses $TAG after $TIMEOUT_MINUTES minute(s) ($attempt attempts); last error above"
        exit 1
      fi
      echo "Attempt $attempt: release-manifest refused $TAG ($(tail -n 1 "$err")); retrying in ${interval}s"
      sleep "$interval"
      ;;
    1)
      cat "$err" >&2
      echo "::error::$TAG does not pass connector-check; findings above"
      exit 1
      ;;
    *)
      cat "$err" >&2
      echo "::error::connector-check failed with exit code $rc"
      exit 1
      ;;
  esac
done
