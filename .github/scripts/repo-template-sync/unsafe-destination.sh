#!/usr/bin/env bash
# Sourced by sync-all.sh and diff-all.sh. unsafe_destination <checkout> <relative path>
# succeeds when the path must not be written: it is a directory, it or any
# parent below the checkout is a symlink, or a parent is an existing
# non-directory, so a copy would leave the checkout, replace something other
# than a file or fail.
unsafe_destination() {
  local root="$1" rel="$2"
  local current="$root"
  local -a parts
  IFS=/ read -r -a parts <<< "$rel"
  local last=$((${#parts[@]} - 1)) i
  for i in "${!parts[@]}"; do
    current="$current/${parts[i]}"
    [[ -L "$current" ]] && return 0
    if [[ "$i" -lt "$last" && -e "$current" && ! -d "$current" ]]; then
      return 0
    fi
  done
  [[ -d "$root/$rel" ]]
}
