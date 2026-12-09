#!/usr/bin/env bash
# Sourced by sync-all.sh and diff-all.sh. unsafe_destination <checkout> <relative path>
# succeeds when the path must not be written: it is a directory, or it or any
# parent below the checkout is a symlink, so a copy would leave the checkout
# or replace something other than a file.
unsafe_destination() {
  local root="$1" rel="$2"
  local current="$root" component
  local -a parts
  IFS=/ read -r -a parts <<< "$rel"
  for component in "${parts[@]}"; do
    current="$current/$component"
    [[ -L "$current" ]] && return 0
  done
  [[ -d "$root/$rel" ]]
}
