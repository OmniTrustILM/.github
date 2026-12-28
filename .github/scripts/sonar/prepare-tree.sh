#!/usr/bin/env bash
# Makes the checked-out commit (the tree) and the downloaded artifacts of its CI run (the inputs) safe to analyse, and
# copies the files of the artifacts into the tree. Both are data: nothing in them is run, and their names reach the log
# only in an escaped form.
#
# The tree loses every symbolic link. For a fork, the tree and the inputs also lose their node_modules folders and their
# JSP and tag files. The inputs are refused as a whole when an artifact has no marker, when they are over a limit, and
# when they hold an unusual name, a .git or anything but files and folders. So the tree gets only regular files from
# them, and none of these replaces anything. A fork's tree and inputs are both searched as well, and refused when an XML
# file in them declares entities or could hide that it does.
#
# Reads: SONAR_TREE (the folder of the checkout), SONAR_INPUTS (the folder of the artifacts),
#        SONAR_TRUSTED (true for the repository's own code; any other value, also an empty one, means a fork),
#        SONAR_MAX_INPUT_FILES (default 200000), SONAR_MAX_INPUT_BYTES (default 2147483648)
# Writes: SONAR_TREE; removes from SONAR_INPUTS the marker of each artifact and, for a fork, what is named above
set -euo pipefail

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# The file that each artifact has at its top.
marker=sonar-input.txt

# enter <dir> changes into the folder. An empty name must never reach cd, which would succeed and stay where it is. The
# functions that call it are subshells, with a body in ( ), so the script itself stays where it was started.
enter() { cd "${1:?}" 2> /dev/null || fail "cannot enter the folder $(shown "$1")"; }

# find_in <dir> <expression…> runs find inside the folder, so that the folder's own name is never read as a pattern.
# It takes names as bytes, because not every name is valid text. Its messages are dropped: they repeat names unescaped.
find_in() (
  local dir="${1:?}"
  shift
  enter "$dir"
  LC_ALL=C find . "$@" 2> /dev/null || fail "cannot read or clean the whole folder $(shown "$dir")"
)

# count_names prints how many names it reads, each of which ends with a NUL character.
count_names() { tr -dc '\0' | wc -c; }

# count_bytes <dir> prints the size of all files in the folder. wc prints a total now and then, a line without a path.
count_bytes() {
  find_in "$1" -type f -exec wc -c {} + | awk '$2 ~ /^\.\// { sum += $1 } END { printf "%.0f\n", sum }'
}

remove_links() {
  local dir="${1:?}" links
  links="$(find_in "$dir" -type l -print0 -delete | count_names)" || exit 1
  echo "Links removed from $(shown "$dir"): $((links))"
}

# remove_fork_content <dir> leaves Git's own folder at the top as it is: a branch or a tag may have such a name there.
# -delete would go into that folder, too, because it switches -prune off.
remove_fork_content() {
  local dir="${1:?}" folders files
  folders="$(find_in "$dir" -path ./.git -prune -o -type d -name node_modules -prune -print0 -exec rm -rf {} + |
    count_names)" || exit 1
  files="$(find_in "$dir" -path ./.git -prune -o -type f \( -iname '*.jsp' -o -iname '*.jspf' -o -iname '*.jspx' \
    -o -iname '*.tag' -o -iname '*.tagx' \) -print0 -exec rm -f {} + | count_names)" || exit 1
  echo "Removed from $(shown "$dir"), node_modules folders: $((folders)), JSP and tag files: $((files))"
}

# list_artifacts <dir> prints the folder of each artifact in it. The download action gives each of several artifacts a
# folder with its name, but unpacks a single one straight into the folder, which then has the marker at its top.
list_artifacts() (
  local LC_ALL=C name
  enter "$1"
  if [[ -f "$marker" ]]; then
    echo .
    exit
  fi
  shopt -s dotglob nullglob
  set -- *
  [[ "$#" -gt 0 ]] || fail "the inputs hold no artifact"
  for name in "$@"; do
    [[ -d "$name" && "$name" =~ ^sonar-input[A-Za-z0-9._-]*$ ]] || fail "the inputs must be one artifact with a file" \
      "$marker, or only folders named sonar-input[A-Za-z0-9._-]*, got $(shown "$name")"
    echo "$name"
  done
)

# refuse <reason> <dir> <expression…> ends the script when the expression finds something: with the reason and one path.
refuse() {
  local reason="$1" found
  shift
  mapfile -d '' -t found < <(find_in "$@" -print0 -quit)
  wait "$!" || exit 1
  [[ "${#found[@]}" -eq 0 ]] || fail "$reason: $(shown "${found[0]}")"
}

# An entity in an XML file stands for a text or for a whole file, and no report needs one. This program gets a name for
# the place and then its files. It looks for the first file that declares an entity or could hide that it does: by a
# DOCTYPE with declarations of its own, or by an encoding that has other bytes for the words searched here. A file that
# it cannot read to its end counts, too. It prints the reason and the path, each ended by a NUL character. It is Perl,
# because Bash cannot hold the NUL characters of a binary file and grep differs between systems.
#
# An MP4 or HEIF file whose first part has 60 bytes starts with \0\0\0< like a text in UTF-32, but then has ftyp, and
# only that is let through. It is not enough to look for another NUL character behind the <, because some XML parsers
# ignore the upper two of the four bytes of a character.
#
# \x27 is a single quote. Before the declarations, a DOCTYPE has only names, white space and quoted texts, in at most
# five parts: names, text, space, text, space. The quantifiers ++, *+ and {0,5}+ keep the time in proportion to the size
# of a file.
entity_search='
  my $place = shift;
  my $mark = qr/\A(?:\xFE\xFF|\xFF\xFE|\0\0\xFE\xFF|\0\0\xFF\xFE|<\0|\0<|\0\0<\0|\0\0\0<(?!ftyp)|\x4C\x6F\xA7\x94)/;
  my $start = qr/\A(?:\xEF\xBB\xBF)?[ \t\r\n]*/;
  my $allowed = qr/[ \t\r\n]*=[ \t\r\n]*(["\x27])(?i:UTF-8|US-ASCII|ISO-8859-15?|windows-1252)\1/;
  for my $path (@ARGV) {
    my ($file, $text, $reason);
    if (!open($file, "<:raw", $path) || read($file, $text, -s $file) != -s $file) {
      $reason = "cannot read a file in $place to its end";
    } elsif ($text =~ $mark) {
      $reason = "a file in $place must not start like text in UTF-16, UTF-32 or EBCDIC";
    } elsif ($text !~ /$start</) {
      next;
    } elsif ($text =~ /$start<\?xml[ \t\r\n][^>]*?encoding(?!$allowed)/) {
      $reason = "a file in $place must not name an XML encoding other than UTF-8, US-ASCII, ISO-8859-1, "
        . "ISO-8859-15 and windows-1252";
    } elsif ($text =~ /<!ENTITY/) {
      $reason = "a file in $place must not declare XML entities";
    } elsif ($text =~ /<!DOCTYPE(?:[ \t\r\n\w:.\x80-\xFF-]++|"[^"]*+"|\x27[^\x27]*+\x27){0,5}+\[/) {
      $reason = "a file in $place must not have a DOCTYPE with declarations of its own";
    } else {
      next;
    }
    print "$reason\0$path\0";
    exit;
  }'

# refuse_entities <dir> <place> ends the script when the search finds something: with its reason and the path. It leaves
# out a .git at the top: in the tree that is Git's own folder, and the inputs have none when this is called.
refuse_entities() {
  local found
  mapfile -d '' -t found < <(find_in "$1" -path ./.git -prune -o -type f -exec perl -e "$entity_search" "$2" {} +)
  wait "$!" || exit 1
  [[ "${#found[@]}" -eq 0 ]] || fail "${found[0]}: $(shown "${found[1]}")"
}

# verify_inputs <dir> looks at the names first, then at the kind of each entry: what follows relies on both.
verify_inputs() {
  local dir="${1:?}" artifacts artifact files bytes
  local max_files="${SONAR_MAX_INPUT_FILES:-200000}" max_bytes="${SONAR_MAX_INPUT_BYTES:-2147483648}"
  mapfile -t artifacts < <(list_artifacts "$dir")
  wait "$!" || exit 1
  refuse "a name in the inputs must not hold a control character or a backslash" "$dir" -name '*[[:cntrl:]\\]*'
  refuse "the inputs must hold only files and folders" "$dir" ! -type f ! -type d
  refuse "a path in the inputs must not have a part .git" "$dir" -iname .git
  for artifact in "${artifacts[@]}"; do
    cmp -s - "$dir/$artifact/$marker" <<< 1 2> /dev/null ||
      fail "each artifact must have this file with the content 1 and a line break: $artifact/$marker"
  done

  # The limits are decimal numbers (10#), also with a leading zero.
  files="$(find_in "$dir" -type f -print0 | count_names)" || exit 1
  ((files <= 10#$max_files)) || fail "the inputs hold $((files)) files, the limit is $max_files"
  bytes="$(count_bytes "$dir")" || exit 1
  ((bytes <= 10#$max_bytes)) || fail "the inputs hold $bytes bytes, the limit is $max_bytes"
  # The search reads each file whole, so it waits until the size is known to be within the limit.
  [[ "${SONAR_TRUSTED:-}" == true ]] || refuse_entities "$dir" "the fork's inputs"
  echo "Inputs checked, artifacts: ${#artifacts[@]}, files: $((files)), bytes: $bytes"
}

# copy_inputs <inputs> <tree> copies the artifacts one by one, without their markers. A path that the tree has already
# is refused, unless it is a folder on both sides. Each artifact is compared when the ones before it have been copied,
# so two of them cannot have a file in common either. The comparison runs inside the tree, because behind the name of
# the tree a path can be too long for the system, and would pass as one that is free.
copy_inputs() (
  local inputs tree="${2:?}" artifacts artifact from paths path errors files=0
  inputs="$(enter "${1:?}" && pwd)" || exit 1
  mapfile -t artifacts < <(list_artifacts "$inputs")
  wait "$!" || exit 1
  enter "$tree"
  for artifact in "${artifacts[@]}"; do
    from="$inputs/$artifact"
    rm -f "$from/$marker" || fail "cannot remove $artifact/$marker from the inputs"
    mapfile -d '' -t paths < <(find_in "$from" -mindepth 1 -print0)
    wait "$!" || exit 1
    for path in "${paths[@]}"; do
      [[ -d "$from/$path" ]] || files=$((files + 1))
      [[ -e "$path" || -L "$path" ]] || continue
      [[ -d "$from/$path" && -d "$path" && ! -L "$path" ]] ||
        fail "an artifact must not replace anything in the tree or in another artifact: $(shown "$path")"
    done
    errors="$(cp -R "$from/." . 2>&1)" || fail "cannot copy the files into the tree: $(shown "${errors:0:300}")"
  done
  echo "Copied into $(shown "$tree"), artifacts: ${#artifacts[@]}, files: $files"
)

main() {
  local name
  require_env SONAR_TREE SONAR_INPUTS
  [[ -v SONAR_TRUSTED ]] || fail "SONAR_TRUSTED must be set, even when it is empty"
  for name in SONAR_MAX_INPUT_FILES SONAR_MAX_INPUT_BYTES; do
    [[ "${!name:-0}" =~ ^[0-9]+$ ]] || fail "$name must be a number, got $(shown "${!name}")"
  done

  remove_links "$SONAR_TREE"
  if [[ "$SONAR_TRUSTED" == true ]]; then
    echo "The code is the repository's own: node_modules folders, JSP and tag files stay"
  else
    echo "The code counts as a fork's: node_modules folders, JSP and tag files are removed"
    remove_fork_content "$SONAR_TREE"
    remove_fork_content "$SONAR_INPUTS"
    # A report can be a file of the tree, too. The tree has no limits, but each of its files can be read whole: GitHub
    # takes no file of more than 100 MB into a repository.
    refuse_entities "$SONAR_TREE" "the fork's tree"
  fi
  verify_inputs "$SONAR_INPUTS"
  copy_inputs "$SONAR_INPUTS" "$SONAR_TREE"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
