#!/usr/bin/env bash
# Tests publish-installer.sh with gh, oras and cosign stubbed: the pushed
# files, the installers file, reruns, and the refusals.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
publish="$here/publish-installer.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/assets" "$tmp/state"

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STATE/log"
case "$1 $2" in
  "release view") echo "2027-03-01T10:00:00Z" ;;
  "release download")
    while [[ $# -gt 0 ]]; do [[ "$1" == --dir ]] && dir="$2"; shift; done
    cp "$ASSETS"/* "$dir" ;;
  *) echo "unexpected gh call: $*" >&2; exit 99 ;;
esac
STUB
# oras keeps the manifest of the one pushed tag in $STATE/manifest.
cat > "$tmp/bin/oras" <<'STUB'
#!/usr/bin/env bash
echo "oras $*" >> "$STATE/log"
case "$1" in
  resolve)
    [[ -f "$STATE/oras-error" ]] && { cat "$STATE/oras-error" >&2; exit 1; }
    [[ -f "$STATE/manifest" ]] || { echo "Error: ref: not found" >&2; exit 1; }
    echo "sha256:feed" ;;
  manifest)
    [[ "$*" == *"@sha256:feed" ]] || { echo "not read by digest: $*" >&2; exit 99; }
    cat "$STATE/manifest" ;;
  push)
    shift
    layers=()
    for a in "$@"; do
      f="${a%%:*}"
      [[ "$a" != *=* && -f "$f" ]] || continue
      sum="$(sha256sum "$f" | cut -d' ' -f1)"
      layers+=("{\"digest\":\"sha256:$sum\",\"annotations\":{\"org.opencontainers.image.title\":\"$f\"}}")
    done
    (IFS=,; echo "{\"layers\":[${layers[*]}]}") > "$STATE/manifest"
    echo '{"digest":"sha256:feed"}' ;;
  *) echo "unexpected oras call: $*" >&2; exit 99 ;;
esac
STUB
cat > "$tmp/bin/cosign" <<'STUB'
#!/usr/bin/env bash
echo "cosign $*" >> "$STATE/log"
case "$1" in
  public-key) echo "PUBLIC KEY" ;;
  verify) [[ -f "$STATE/signed" ]] ;;
  sign) touch "$STATE/signed" ;;
  *) echo "unexpected cosign call: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$tmp/bin/"*

fail=0
pass() { echo "ok   $1"; }
flunk() { echo "FAIL $1"; cat "$tmp/log"; fail=1; }

# assets <content of the MSI>: the files of the release, checksums with the
# Windows line ends that the build writes.
assets() {
  rm -f "$tmp/assets/"*
  echo "$1" > "$tmp/assets/example-1.2.0.msi"
  echo "script" > "$tmp/assets/Install.ps1"
  (cd "$tmp/assets" && sha256sum example-1.2.0.msi Install.ps1 | sed 's/$/\r/' > "$tmp/sums" && mv "$tmp/sums" SHA256SUMS)
}

run() {
  : > "$tmp/state/log"
  rm -f "$tmp/installers.json"
  set +e
  PATH="$tmp/bin:$PATH" STATE="$tmp/state" ASSETS="$tmp/assets" \
    INSTALLER="${INSTALLER-installer=*.msi}" INSTALLER_SIGNED="${INSTALLER_SIGNED-false}" \
    INSTALLER_REPOSITORY="${INSTALLER_REPOSITORY-ilm-private/example}" REGISTRY=registry.example.com \
    TAG=v1.2.0 GITHUB_REPOSITORY=OmniTrustILM/example GH_TOKEN=unused \
    COSIGN_PRIVATE_KEY="${COSIGN_PRIVATE_KEY-key}" COSIGN_PASSWORD=unused \
    OUT="$tmp/installers.json" bash "$publish" >"$tmp/log" 2>&1
  rc=$?
  set -e
}
count() {
  local call="$1"
  grep -c "^$call" "$tmp/state/log" || true
}
# refused <name> <message>: the last run failed with message and pushed nothing.
refused() {
  local name="$1" message="$2"
  if [[ "$rc" -eq 1 && "$(count 'oras push')" -eq 0 && ! -f "$tmp/installers.json" ]] && grep -q "$message" "$tmp/log"; then pass "$name"; else flunk "$name: rc=$rc"; fi
}

assets one
sum="$(sha256sum "$tmp/assets/example-1.2.0.msi" | cut -d' ' -f1)"
run
want="[{\"name\":\"installer\",\"url\":\"https://registry.example.com/v2/ilm-private/example/blobs/sha256:$sum\",\"sha256\":\"$sum\",\"signed\":false}]"
if [[ "$rc" -eq 0 && "$(jq -c . "$tmp/installers.json")" == "$want" ]]; then pass "writes the installers file"; else flunk "installers file: rc=$rc"; fi
if [[ "$(jq -c '[.layers[].annotations[]]' "$tmp/state/manifest")" == '["Install.ps1","SHA256SUMS","example-1.2.0.msi"]' ]] &&
  grep -q "^oras push .*registry.example.com/ilm-private/example:1.2.0 " "$tmp/state/log"; then
  pass "pushes every release file under the version"
else
  flunk "push"
fi
if [[ "$(count 'cosign sign')" -eq 1 ]] && grep -q "^cosign sign .*registry.example.com/ilm-private/example@sha256:feed" "$tmp/state/log"; then pass "signs the digest"; else flunk "sign"; fi

INSTALLER_SIGNED=true run
if [[ "$rc" -eq 0 && "$(count 'oras push')" -eq 0 && "$(count 'cosign sign')" -eq 0 && "$(jq '.[0].signed' "$tmp/installers.json")" == true ]]; then
  pass "a rerun with the same files pushes and signs nothing"
else
  flunk "rerun: rc=$rc"
fi

(cd "$tmp/assets" && sha256sum --binary example-1.2.0.msi Install.ps1 | awk '{print toupper($1) " " $2}' > "$tmp/sums")
cp "$tmp/assets/SHA256SUMS" "$tmp/sums.text"
mv "$tmp/sums" "$tmp/assets/SHA256SUMS"
rm "$tmp/state/manifest"
run
if [[ "$rc" -eq 0 && "$(jq -r '.[0].sha256' "$tmp/installers.json")" == "$sum" ]]; then pass "accepts upper case and binary checksum lines"; else flunk "upper case and binary lines: rc=$rc"; fi
mv "$tmp/sums.text" "$tmp/assets/SHA256SUMS"
rm "$tmp/state/manifest"
run

rm "$tmp/state/signed"
run
if [[ "$rc" -eq 0 && "$(count 'oras push')" -eq 0 && "$(count 'cosign sign')" -eq 1 ]]; then pass "a rerun adds a missing signature"; else flunk "missing signature: rc=$rc"; fi

assets two
run
refused "other files under a published version are refused" "already published with other files"

rm "$tmp/state/manifest"
echo "Error: unauthorized" > "$tmp/state/oras-error"
run
refused "an unreadable registry is refused" "unauthorized"
rm "$tmp/state/oras-error"

echo changed > "$tmp/assets/example-1.2.0.msi"
run
refused "a file that does not match SHA256SUMS is refused" "SHA256SUMS"

assets one
echo extra > "$tmp/assets/unlisted.msi"
run
refused "two matching files are refused" "2 files"
INSTALLER="installer=unlisted.msi" run
refused "an installer missing from SHA256SUMS is refused" "does not list unlisted.msi"
mv "$tmp/assets/unlisted.msi" "$tmp/assets/Unlisted.ps1"
run
refused "another file missing from SHA256SUMS is refused" "does not list Unlisted.ps1"
mv "$tmp/assets/Unlisted.ps1" "$tmp/assets/unlisted.msi"
INSTALLER="installer=*.exe" run
refused "no matching file is refused" "0 files"
rm "$tmp/assets/unlisted.msi" "$tmp/assets/SHA256SUMS"
run
refused "a release without SHA256SUMS is refused" "no SHA256SUMS"

assets one
INSTALLER="*.msi" run
refused "an installer without a name is refused" "must be <name>="
INSTALLER_SIGNED=maybe run
refused "an unknown signing state is refused" "true or false"
INSTALLER_REPOSITORY="" run
refused "a missing repository is refused" "installer-repository"
COSIGN_PRIVATE_KEY="" run
refused "a missing signing key is refused" "COSIGN_PRIVATE_KEY"

if [[ "$fail" -ne 0 ]]; then echo "publish-installer tests FAILED"; exit 1; fi
echo "All publish-installer tests passed."
