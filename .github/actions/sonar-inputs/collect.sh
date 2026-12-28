#!/usr/bin/env bash
# Prepares the report files of a CI job for the upload as an artifact: checks the listed file patterns, writes a marker
# file into the repository root and passes the list on to actions/upload-artifact, the next step. An artifact starts at
# the folder its files have in common; the marker makes that the repository root, so every file keeps its path.
#
# Reads: INPUT_NAME (the artifact name), INPUT_PATHS (one pattern per line), GITHUB_WORKSPACE, GITHUB_OUTPUT
# Writes: sonar-input.txt in the workspace root; paths=<the patterns and the marker, one per line> to $GITHUB_OUTPUT
set -euo pipefail

marker="sonar-input.txt"

fail() { echo "::error::$*" >&2; exit 1; }

# check_name compares with LC_ALL=C, so that the ranges hold ASCII characters alone. It sets that in a subshell and not
# with local, because Bash on macOS can crash when it restores the locale in a forked shell.
check_name() {
  local allowed='^sonar-input[A-Za-z0-9._-]*$'
  (LC_ALL=C; [[ "$1" =~ $allowed ]]) || fail "the artifact name must match $allowed, got $(printf '%q' "$1")"
}

# check_pattern refuses a pattern that is absolute or has a .. or .git component, and one that starts with a character
# that the upload reads in its own way: ! excludes files, # starts a comment, ~ is the home folder. On Windows a
# backslash separates folders too, so it is read as a slash here.
check_pattern() {
  local path shown
  path="${1//\\//}"
  shown="$(printf '%q' "$1")"
  [[ "$path" != [#!~]* ]] || fail "pattern $shown starts with !, # or ~; list only files to add"
  [[ "$path" != /* && "$path" != [A-Za-z]:* ]] ||
    fail "pattern $shown is absolute; patterns start at the repository root"
  [[ "/$path/" != */../* && "/$path/" != */.[Gg][Ii][Tt]/* ]] || fail "pattern $shown has a .. or .git component"
}

# finds_file is true when the pattern finds a regular file, or a folder with one in it. Hidden files and folders do not
# count, because the upload leaves them out: wildcards pass them over, and so does the loop when the pattern names one.
# The body is a subshell, so the caller keeps its shell options.
finds_file() (
  shopt -s globstar nullglob
  IFS=
  # shellcheck disable=SC2206 # unquoted, so that the pattern expands; the empty IFS keeps its blanks
  matches=($1)
  for match in "${matches[@]}"; do
    path="${match//\\//}"
    [[ "/${path#./}" != */.* ]] || continue
    for file in "$match" "$match"/**; do
      [[ ! -f "$file" ]] || exit 0
    done
  done
  exit 1
)

main() {
  local line pattern delimiter
  local -a patterns=()

  check_name "${INPUT_NAME:-}"
  [[ -n "${GITHUB_WORKSPACE:-}" && -n "${GITHUB_OUTPUT:-}" ]] || fail "GITHUB_WORKSPACE and GITHUB_OUTPUT must be set"
  cd "$GITHUB_WORKSPACE" 2> /dev/null || fail "cannot enter the workspace $(printf '%q' "$GITHUB_WORKSPACE")"

  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] || patterns+=("$line")
  done <<< "${INPUT_PATHS:-}"
  [[ "${#patterns[@]}" -gt 0 ]] || fail "no file pattern given; list one per line"

  for pattern in "${patterns[@]}"; do
    check_pattern "$pattern"
    finds_file "$pattern" ||
      fail "pattern $(printf '%q' "$pattern") matches no file; hidden files and folders are not handed over"
  done
  [[ ! -L "$marker" ]] || fail "$marker is a link; the name is reserved for the marker of the upload"
  [[ ! -e "$marker" ]] || echo 1 | cmp -s - "$marker" ||
    fail "$marker is there already with other content; the name is reserved for the marker of the upload"

  # Random, so that no pattern can end the value early.
  printf -v delimiter '%08x%08x%08x%08x' "$SRANDOM" "$SRANDOM" "$SRANDOM" "$SRANDOM"
  echo 1 > "$marker" || fail "cannot write $marker"
  printf '%s\n' "paths<<$delimiter" "${patterns[@]}" "$marker" "$delimiter" >> "$GITHUB_OUTPUT" ||
    fail "cannot write the output paths"
  echo "Patterns handed over as the artifact $INPUT_NAME: ${#patterns[@]}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
