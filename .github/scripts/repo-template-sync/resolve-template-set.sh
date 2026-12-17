#!/usr/bin/env bash
# List the template-set files a repo receives, from config/template-sets.yml.
#
# Usage: resolve-template-set.sh <repo-name> <path-to-template-sets.yml>
# Prints one line per file: <source path>\t<target path>. The source path is
# relative to the repository root (the parent of the config's directory); the
# target path is relative to the set's source directory.
# Exit 0 = lines printed. Exit 3 = repo is in no set (caller must leave the
# target untouched). Exit 1 = malformed config, a source outside templates/, a
# symlink in a set, two files with one target path, or a target path owned by
# another sync task. Exit 2 = yq missing. Exit 4 = a set could not be listed.
set -euo pipefail

repo="${1:?repo name required}"
cfg="${2:?path to template-sets.yml required}"

die() { echo "resolve-template-set: $*" >&2; exit 1; }

# Written by the other sync tasks, which may deliberately skip them.
reserved=(
  .github/release.yml
  .github/workflows/issue-automation.yml
  .github/workflows/release-automation.yml
  .github/CODEOWNERS
  CODEOWNERS
  docs/CODEOWNERS
)

command -v yq >/dev/null 2>&1 || { echo "resolve-template-set: yq not found on PATH" >&2; exit 2; }
[[ -f "$cfg" ]] || die "no such config: $cfg"
root="$(cd "$(dirname "$cfg")/.." && pwd)"

yq -e '.sets | tag == "!!map"' "$cfg" >/dev/null 2>&1 || die "'sets' must be a map in $cfg"

lines=()
while IFS= read -r set; do
  yq -e ".sets.\"$set\" | tag == \"!!map\"" "$cfg" >/dev/null 2>&1 || die "set '$set' must be a map"
  yq -e ".sets.\"$set\".repositories | tag == \"!!seq\"" "$cfg" >/dev/null 2>&1 || die "set '$set': repositories must be a list"
  src="$(yq -r ".sets.\"$set\".source // \"\"" "$cfg")"

  # Validate every set, listed or not, so a broken entry cannot hide.
  case "$src" in
    templates/?*) ;;
    *) die "set '$set': source must be a directory under templates/: '$src'" ;;
  esac
  case "/$src/" in
    */../*|*/./*|*//*) die "set '$set': source must not contain '.', '..' or empty segments: '$src'" ;;
    *) ;;
  esac

  walk="$root"
  IFS=/ read -ra parts <<< "$src"
  for part in "${parts[@]}"; do
    walk="$walk/$part"
    [[ ! -L "$walk" ]] || die "set '$set': symlink in source path: $walk"
  done
  [[ -d "$root/$src" ]] || die "set '$set': source directory not found: $src"

  REPO="$repo" yq -e '.sets."'"$set"'".repositories[] | select(. == strenv(REPO))' "$cfg" >/dev/null 2>&1 || continue

  if [[ -n "$(find "$root/$src" -type l -print -quit)" ]]; then
    die "set '$set': symlinks are not allowed in $src"
  fi
  if ! listing="$(cd "$root/$src" && find . -type f)"; then
    echo "resolve-template-set: set '$set': cannot list $src" >&2
    exit 4
  fi
  while IFS= read -r file; do
    [[ -n "$file" ]] || continue
    target="${file#./}"
    for owned in "${reserved[@]}"; do
      [[ "$target" != "$owned" ]] || die "set '$set': $target is written by another sync task"
    done
    lines+=("$src/$target"$'\t'"$target")
  done < <(LC_ALL=C sort <<< "$listing")
done < <(yq -r '.sets | keys | .[]' "$cfg")

[[ "${#lines[@]}" -gt 0 ]] || exit 3

dups="$(printf '%s\n' "${lines[@]}" | cut -f2 | LC_ALL=C sort | uniq -d)"
[[ -z "$dups" ]] || die "target path provided more than once: $(echo "$dups" | tr '\n' ' ')"

printf '%s\n' "${lines[@]}"
