#!/usr/bin/env bash
# Tests prepare-tree.sh on small folders made for each case: what is removed from the tree and from the inputs, what is
# refused, what arrives in the tree, and that a refusal leaves the tree as it was.
#
# Run locally: bash .github/scripts/sonar/prepare-tree.test.sh
set -euo pipefail

# The locale of the runners, the usual permissions of new files, and no limits from outside.
export LANG=C.UTF-8
umask 022
unset LC_ALL SONAR_MAX_INPUT_FILES SONAR_MAX_INPUT_BYTES

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/prepare-tree.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0

# eq <case> <expected> <got>; arrived <case> <state>: exit 0, and this is in the tree now; refused <case> <error>:
# exit 1, the tree is as it was, and the log has one line that the runner takes for a command, this error at its end
eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
arrived() { eq "$1" "0 $2" "$rc $(state "$tree")"; }
refused() { eq "$1" "1 $before 1 ::error::$2" "$rc $(state "$tree") $(commands) $(tail -n 1 "$tmp/log")"; }
commands() { grep -cE '^::|##\[' "$tmp/log"; }

# state <folder> prints each file in it with its content, and by its path an empty folder and everything else
state() {
  (cd "${1:?}" && { command find . -mindepth 1 \( -type d -empty -o ! -type f ! -type d \); grep -r '' .; } |
    LC_ALL=C sort | paste -sd ' ' -)
}

# put <folder> <path…> makes these files. The content of each is the name of the folder: it tells where a file is from.
put() {
  local folder="${1:?}" path
  for path in "${@:2}"; do
    path="$folder/$path"
    mkdir -p "${path%/*}"
    echo "${folder##*/}" > "$path"
  done
}

# artifact <folder> <path…> makes an artifact of these files, with its marker
artifact() { put "$@" sonar-input.txt; echo 1 > "$1/sonar-input.txt"; }

# fresh makes the folders of the next case: a tree with one file, and inputs without an artifact. Their path has
# characters that a shell or a pattern would read.
fresh() {
  work="$(mktemp -d "$tmp/a [case]*.XXXXXX")"
  tree="$work/tree" inputs="$work/inputs"
  mkdir "$inputs"
  put "$tree" a.txt
}

# run [<name=value|name…>] starts the script for a fork. An argument changes a variable, or removes it when it has no
# value. Exit code in $rc, all output in log. It starts in the folder of the case: a script that misses the folders it
# is given finds only what the case has put there.
start=(main)
run() {
  local setting
  before="$(state "$tree")"
  set +e
  (
    set -e
    cd "$work"
    export SONAR_TREE="$tree" SONAR_INPUTS="$inputs" SONAR_TRUSTED=false
    for setting in "$@"; do
      if [[ "$setting" == *=* ]]; then export "${setting?}"; else unset "$setting"; fi
    done
    "${start[@]}"
  ) > "$tmp/log" 2>&1
  rc=$?
  set -e
}

# wrong <case> <error> <path…> runs with one artifact of these files, which is refused
wrong() { fresh; artifact "$inputs/sonar-input" "${@:3}"; run; refused "$1" "$2"; }

# -- Links in the tree -------------------------------------------------------
fresh
artifact "$inputs"
put "$work/outside" b.txt sub/c.txt
mkdir "$tree/sub"
ln -s "$work/outside/b.txt" "$tree/to-a-file"
ln -s "$work/outside" "$tree/sub/to-a-folder"
ln -s missing "$tree/dangling"
ln -s /proc/self/environ "$tree/sub/environ"
ln -s a.txt "$tree/"$'-x y\nz'
run SONAR_TRUSTED=true
arrived "links are removed, wherever they are and point to" "./a.txt:tree ./sub"
eq "what the links pointed to is as it was" "./b.txt:outside ./sub/c.txt:outside" "$(state "$work/outside")"

# -- What is removed for a fork ----------------------------------------------
fresh
artifact "$inputs"
put "$tree" node_modules/a.js "sub/-x y/node_modules/node_modules/a.js" sub/.git/node_modules/a.js \
  A.JSP sub/b.jSpF "c d.JspX" $'sub/-e\nf.tAg' sub/.git/g.TAGX
put "$tree" a.jsp.txt jsp sub/xtag sub/node_modules kept/Node_Modules/a.js kept/node_modules2/a.js \
  .git/refs/tags/v1.tag .git/refs/heads/node_modules/topic
run
arrived "a fork's tree: these folders and files are removed, similar ones and Git's own stay" \
  "./.git/refs/heads/node_modules/topic:tree ./.git/refs/tags/v1.tag:tree ./a.jsp.txt:tree ./a.txt:tree ./jsp:tree \
./kept/Node_Modules/a.js:tree ./kept/node_modules2/a.js:tree ./sub/-x y ./sub/.git ./sub/node_modules:tree \
./sub/xtag:tree"

for value in false TRUE ""; do
  fresh
  put "$tree" node_modules/a.js A.JSP b.tagx
  artifact "$inputs/sonar-input" node_modules/a.js sub/node_modules/a.js A.JSP sub/b.tagx sub/c.xml
  ln -s a.js "$inputs/sonar-input/node_modules/link"
  run SONAR_TRUSTED="$value"
  arrived "SONAR_TRUSTED '$value' is a fork: tree and inputs are cleaned, the rest arrives" \
    "./a.txt:tree ./sub/c.xml:sonar-input"
done

fresh
put "$tree" node_modules/a.js A.JSP b.tagx
artifact "$inputs/sonar-input" sub/node_modules/a.js sub/A.JSP sub/b.tagx
run SONAR_TRUSTED=true
arrived "own code: nothing of this is removed" \
  "./A.JSP:tree ./a.txt:tree ./b.tagx:tree ./node_modules/a.js:tree ./sub/A.JSP:sonar-input ./sub/b.tagx:sonar-input \
./sub/node_modules/a.js:sonar-input"

# -- Where the artifacts are -------------------------------------------------
fresh
artifact "$inputs" sub/b.xml .hidden "Prüfung 1.xml" sonar-input-x/c.txt sonar-input-x/sonar-input.txt
run
arrived "one artifact straight in the folder" \
  "./.hidden:inputs ./Prüfung 1.xml:inputs ./a.txt:tree ./sonar-input-x/c.txt:inputs \
./sonar-input-x/sonar-input.txt:inputs ./sub/b.xml:inputs"

fresh
put "$tree" sub/b.txt
artifact "$inputs/sonar-input" sub/deep/b.xml
artifact "$inputs/sonar-input-lint" sub/deep/c.json sub/sonar-input.txt
run
arrived "two artifacts that share folders with the tree and with each other" \
  "./a.txt:tree ./sub/b.txt:tree ./sub/deep/b.xml:sonar-input ./sub/deep/c.json:sonar-input-lint \
./sub/sonar-input.txt:sonar-input-lint"

fresh
artifact "$inputs/sonar-input" b.xml
run
arrived "one artifact in a folder of its own" "./a.txt:tree ./b.xml:sonar-input"

fresh
artifact "$inputs/sonar-input.txt" b.xml
artifact "$inputs/sonar-input_2.0" c.xml
run
arrived "an artifact with the name of the marker" "./a.txt:tree ./b.xml:sonar-input.txt ./c.xml:sonar-input_2.0"

fresh
artifact "$inputs/sonar-input" b.xml
run SONAR_TREE=tree SONAR_INPUTS=./inputs
arrived "relative names of the folders" "./a.txt:tree ./b.xml:sonar-input"

fresh
run
refused "no artifact" "the inputs hold no artifact"

fresh
run SONAR_TRUSTED=true SONAR_INPUTS="$tmp/unknown"
refused "the folder of the inputs does not exist" "cannot enter the folder $(printf '%q' "$tmp/unknown")"

layout="the inputs must be one artifact with a file sonar-input.txt, or only folders named \
sonar-input[A-Za-z0-9._-]*, got"

# stray <name> <the name as it is shown> puts a folder with this name next to an artifact
stray() {
  fresh
  artifact "$inputs/sonar-input" b.txt
  artifact "$inputs/$1" c.txt
  run
  refused "an artifact folder named $2" "$layout $2"
}
stray target target
stray my-sonar-input my-sonar-input
stray Sonar-input-2 Sonar-input-2
stray .sonar-input .sonar-input
stray "sonar-input x" 'sonar-input\ x'
stray $'sonar-input\nx' "\$'sonar-input\\nx'"
stray sonar-input-é "\$'sonar-input-\\303\\251'"

fresh
artifact "$inputs/sonar-input" b.txt
put "$inputs" sonar-input-b
run
refused "a file next to an artifact folder" "$layout sonar-input-b"

fresh
put "$inputs" b.txt
run
refused "one artifact without its marker" "$layout b.txt"

# -- What the inputs may hold ------------------------------------------------
names="a name in the inputs must not hold a control character or a backslash"
wrong "a line break in a name, shown on one line" \
  "$names: \$'./sonar-input/b\\n::error::c\\n#\\043[error]d'" $'b\n::error::c\n##[error]d'
wrong "a tab in a name" "$names: \$'./sonar-input/sub/b\\tc'" $'sub/b\tc'
wrong "the last control character in a name" "$names: \$'./sonar-input/b\\177'" $'b\177'
wrong "a backslash in the name of a folder" "$names: ./sonar-input/b\\\\c" 'b\c/d.txt'
if touch "$tmp/"$'\xff' 2> /dev/null; then
  wrong "a line break behind a byte that is not valid UTF-8" "$names: \$'./sonar-input/\\377\\nb'" $'\xff\nb'
else
  echo "ok   a byte that is not valid UTF-8: skipped, this file system refuses such a name"
fi

entries="the inputs must hold only files and folders"
for tool in "ln -s a.txt" "ln -s ." "ln -s missing" mkfifo; do
  fresh
  artifact "$inputs/sonar-input" sub/a.txt
  $tool "$inputs/sonar-input/sub/entry"
  run
  refused "an entry made with $tool" "$entries: ./sonar-input/sub/entry"
done

fresh
put "$inputs" b.txt
echo 1 > "$work/marker"
ln -s ../marker "$inputs/sonar-input.txt"
run
refused "a link as the marker" "$entries: ./sonar-input.txt"

fresh
artifact "$inputs/sonar-input"
ln -s missing "$inputs/sonar-input/"$'b\nc'
run
refused "names are checked before anything else" "$names: \$'./sonar-input/b\\nc'"

git="a path in the inputs must not have a part .git"
wrong "a folder .git" "$git: ./sonar-input/.git" .git/config
wrong "a folder .GIT further down" "$git: ./sonar-input/sub/.GIT" sub/.GIT/config
wrong "a file .Git" "$git: ./sonar-input/sub/.Git" sub/.Git
fresh
artifact "$inputs" .git/node_modules/a.js
run
refused "a folder .git at the top, which is not cleaned for a fork" "$git: ./.git"

content="each artifact must have this file with the content 1 and a line break"
for text in "" 1 $'2\n' $'1\n1\n' $'1\r\n'; do
  fresh
  artifact "$inputs/sonar-input-a" b.txt
  artifact "$inputs/sonar-input-b" c.txt
  printf '%s' "$text" > "$inputs/sonar-input-b/sonar-input.txt"
  run
  refused "a marker with the content $(printf '%q' "$text")" "$content: sonar-input-b/sonar-input.txt"
done

fresh
artifact "$inputs/sonar-input-a" b.txt
put "$inputs/sonar-input-b" c.txt
run
refused "one of two artifacts without its marker" "$content: sonar-input-b/sonar-input.txt"

fresh
put "$inputs/sonar-input" sonar-input.txt/b.txt
run
refused "a folder as the marker" "$content: sonar-input/sonar-input.txt"

fresh
put "$inputs" sonar-input.txt b.txt
run
refused "one artifact straight in the folder, its marker with other content" "$content: ./sonar-input.txt"

# -- Limits ------------------------------------------------------------------
# limits <files> <bytes> sets these limits for two artifacts, which have 3 files and 18 bytes in all
limits() {
  fresh
  artifact "$inputs/sonar-input-a" b.txt
  artifact "$inputs/sonar-input-b"
  run SONAR_MAX_INPUT_FILES="$1" SONAR_MAX_INPUT_BYTES="$2"
}
limits 3 18
arrived "exactly the limits" "./a.txt:tree ./b.txt:sonar-input-a"
limits 08 018
arrived "limits with a leading zero are decimal numbers" "./a.txt:tree ./b.txt:sonar-input-a"
limits 2 18
refused "one file more than the limit" "the inputs hold 3 files, the limit is 2"
limits 3 17
refused "one byte more than the limit" "the inputs hold 18 bytes, the limit is 17"

# The default limits, without that much on the disk: find tells of $many files, and a hole makes one file big. That file
# counts as own code, because a fork's is read whole.
fresh
artifact "$inputs"
start=(verify_inputs "$inputs")
find() { if [[ "$*" == ". -type f -print0" ]]; then head -c "${many:?}" /dev/zero; else command find "$@"; fi; }
many=200000 run
arrived "exactly the default limit of files" "./a.txt:tree"
many=200001 run
refused "one file more than the default limit" "the inputs hold 200001 files, the limit is 200000"
unset -f find
dd if=/dev/zero of="$inputs/big" bs=1 count=1 seek=2147483645 2> /dev/null
run SONAR_TRUSTED=true
arrived "exactly the default limit of bytes" "./a.txt:tree"
echo >> "$inputs/big"
run
refused "one byte more than the default limit" "the inputs hold 2147483649 bytes, the limit is 2147483648"
start=(main)

# -- What the XML files of a fork may declare --------------------------------
# write_file <file> <content> makes this file. printf reads the escapes in the content.
write_file() { mkdir -p "${1%/*}"; printf '%b' "$2" > "$1"; }

# add <path> <content> adds a file to the artifact in the inputs
add() { write_file "$inputs/$1" "$2"; }

# xml <case> <reason> <content> [<path>] runs with one artifact that has this file, which is refused
xml() {
  local path="${4:-report.xml}"
  fresh
  artifact "$inputs"
  add "$path" "$3"
  run
  refused "$1" "a file in the fork's inputs $2: ./$path"
}

# all_fine <case> <files> [<name=value>] runs with the one artifact: all its files are in the tree now, with their
# content. Then it runs once more, with an artifact that has no files: what has arrived is fine in the tree, too.
all_fine() {
  run "${@:3}"
  eq "$1" "0 Copied into $(printf '%q' "$tree"), artifacts: 1, files: $2 Only in tree: a.txt" \
    "$rc $(tail -n 1 "$tmp/log") $(cd "$work" && diff -r inputs tree)"
  inputs="$work/empty"
  artifact "$inputs"
  run "${@:3}"
  eq "the tree: $1" "0 Only in tree: a.txt" "$rc $(cd "$work" && diff -r inputs tree)"
}

printf -v blanks '%1100000s' ""
entity="must not declare XML entities"
document='<!DOCTYPE a [<!ENTITY b "c">]><a>&b;</a>'
xml "an entity in a DOCTYPE" "$entity" "<?xml version=\"1.0\" encoding=\"UTF-8\"?>$document"
xml "an entity after a byte order mark and white space" "$entity" "\xEF\xBB\xBF \t\r\n$document"
xml "an entity more than 1 MB behind the start" "$entity" "<!--$blanks-->$document"
xml "an entity in a file without .xml" "$entity" "$document" report
xml "an entity in a folder further down" "$entity" "$document" sub/deep/report.xml
fresh
artifact "$inputs"
add "it's one.xml" "$document"
run
refused "an entity in a file whose name is shown escaped" "a file in the fork's inputs $entity: ./it\\'s\\ one.xml"

subset="must not have a DOCTYPE with declarations of its own"
rest='<!ELEMENT a ANY>]><a/>'
xml "declarations on one line" "$subset" "<!DOCTYPE a [$rest"
xml "declarations on several lines" "$subset" "<!DOCTYPE a\r\n\t[\n$rest"
xml "declarations behind a > in double quotes" "$subset" "<!DOCTYPE a SYSTEM \"b'>c\" [$rest"
xml "declarations behind a > in single quotes" "$subset" "<!DOCTYPE a SYSTEM 'b\">c' [$rest"
xml "declarations behind two texts in double quotes" "$subset" "<!DOCTYPE a PUBLIC \"b\" \"c\" [$rest"
xml "declarations behind two texts in single quotes" "$subset" "<!DOCTYPE a PUBLIC 'b' 'c' [$rest"
xml "declarations behind a name of every kind of character" "$subset" "<!DOCTYPE b_1:c.d-é [$rest"
for text in "" '"' "'"; do
  xml "declarations behind a comment with <!DOCTYPE b $text" "$subset" "<!-- <!DOCTYPE b $text --><!DOCTYPE a [$rest"
done

encoding="must not name an XML encoding other than UTF-8, US-ASCII, ISO-8859-1, ISO-8859-15 and windows-1252"
for name in UTF-7 UTF-16 IBM037 "" ISO-8859-16 x-UTF-8; do
  xml "the encoding '$name'" "$encoding" "<?xml version=\"1.0\" encoding=\"$name\"?>$document"
done
for text in " version='1.0' encoding='UTF-7'" ' version="1.0" encoding \t\r\n= \t\r\n"UTF-7"' \
  ' version="1.0"\nencoding="UTF-7"' '\tversion="1.0" encoding="UTF-7"' '\rversion="1.0" encoding="UTF-7"' \
  '\nversion="1.0" encoding="UTF-7"' " version=\"1.0\" encoding=\"UTF-8'" ' version="1.0" encoding "UTF-8"'; do
  xml "the declaration <?xml$text?>" "$encoding" "<?xml$text?>$document"
done
xml "an encoding after a byte order mark and white space" "$encoding" \
  "\xEF\xBB\xBF \t\r\n<?xml version=\"1.0\" encoding=\"UTF-7\"?>$document"
xml "an encoding behind more than 1 MB of white space" "$encoding" \
  "<?xml version=\"1.0\"${blanks}encoding=\"UTF-7\"?>$document"

mark="must not start like text in UTF-16, UTF-32 or EBCDIC"
for text in '\xFE\xFF' '\xFF\xFE' '\0\0\xFE\xFF' '\0\0\xFF\xFE' '\xFF\xFE\0\0' '<\0' '\0<' '\0\0<\0' '\0\0\0<' \
  '\0\0\0<fty' '\x4C\x6F\xA7\x94'; do
  xml "a file that starts with $text" "$mark" "${text}text" data.bin
done

# The first two are the start of an MP4 and of a HEIF file whose first part has 60 bytes: 60 is the byte of <.
for text in '\0\0\0<ftypisom' '\0\0\0<ftypheic' '\0\0<a'; do
  fresh
  artifact "$inputs"
  add data.bin "$text"
  all_fine "a file that starts with $text is fine" 1
done

fresh
artifact "$inputs"
add icon.ico '\0\0\x01\0'
add keystore.jks '\xFE\xED\xFE\xED'
add photo.jpg '\xFF\xD8\xFF\xE0'
add notes.txt 'Lorem ipsum'
all_fine "files that start with only a part of such a text" 4

fresh
artifact "$inputs"
add jacoco.xml '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><!DOCTYPE report PUBLIC '\
'"-//JACOCO//DTD Report 1.1//EN" "report.dtd"><report name="a"></report>'
add cobertura.xml '<?xml version="1.0"?>\n<!DOCTYPE coverage SYSTEM '\
'"https://cobertura.sourceforge.net/xml/coverage-04.dtd">\n\n<coverage></coverage>\n'
add coverage-py.xml '<?xml version="1.0" ?>\n<coverage version="7.18.0">\n'\
'\t<!-- Based on https://raw.githubusercontent.com/cobertura/web/master/htdocs/xml/coverage-04.dtd -->\n</coverage>\n'
add golangci-lint.xml '<?xml version="1.0" encoding="UTF-8"?>\n\n<checkstyle version="5.0"></checkstyle>\n'
add opencover.xml '<?xml version="1.0" encoding="utf-8"?>\n<CoverageSession></CoverageSession>'
add opencover-mark.xml '\xEF\xBB\xBF<?xml version="1.0" encoding="utf-8"?>\n<CoverageSession></CoverageSession>'
add go.out 'mode: atomic\nexample.com/a/b.go:12.34,14.2 1 3\n'
add lcov.info 'TN:\nSF:src/a.ts\n'
add eslint.json '[{"filePath":"/a/b.js","messages":[{"message":"<!ENTITY"}]}]'
add clippy.json '{"reason":"compiler-message","message":{"message":"<!DOCTYPE a ["}}\n'
add a.class '\xCA\xFE\xBA\xBE\0\0\0<!ENTITY <!DOCTYPE a ['
add a.jar '\x50\x4B\x03\x04<!ENTITY <!DOCTYPE a ['
add empty ""
all_fine "reports as the tools write them, and binary files" 13

fresh
artifact "$inputs"
add behind-the-end.xml '<!DOCTYPE a SYSTEM "b.dtd"><a>[1]</a>'
add behind-the-end-in-a-comment.xml "<!-- <!DOCTYPE a$blanks> [1] --><a/>"
add broken-off.xml '<!-- <!DOCTYPE a < [1] --><a/>'
add in-quotes.xml "<!DOCTYPE a SYSTEM \"b[c\"><!-- <!DOCTYPE a SYSTEM 'b[c'> --><a/>"
add small-letters.xml '<!-- <!entity b> <!doctype a [1] --><a/>'
add capitals.xml '<?xml version="1.0" ENCODING="UTF-7"?><a/>'
add attribute.xml '<?xml version="1.0"?><a encoding="UTF-7"/>'
add comment.xml '<!-- <?xml version="1.0" encoding="UTF-7"?> --><a/>'
add instruction.xml '<?xml-stylesheet encoding="UTF-7"?><a/>'
all_fine "texts that only look like such a declaration" 9

fresh
artifact "$inputs"
files=0
for name in UTF-8 utf-8 US-ASCII us-ascii ISO-8859-1 iso-8859-1 ISO-8859-15 iso-8859-15 WINDOWS-1252 windows-1252; do
  for quote in '"' "'"; do
    for text in "" " standalone=${quote}yes$quote"; do
      add "$((files += 1)).xml" "<?xml version=${quote}1.0$quote encoding=$quote$name$quote$text?><a/>"
    done
  done
done
add white-space.xml '<?xml version="1.0" encoding \t\r\n= \t\r\n"UTF-8"?><a/>'
all_fine "every allowed encoding, in both letter cases and both kinds of quotes" 41

fresh
artifact "$inputs"
add mark '\xFE\xFF'
add encoding.xml '<?xml version="1.0" encoding="UTF-7"?><a/>'
add entity.xml "$document"
add subset.xml "<!DOCTYPE a [$rest"
all_fine "own code: one file of each kind that is refused for a fork" 4 SONAR_TRUSTED=true

# The order of the files is fixed here, because find has an order of its own.
fresh
artifact "$inputs"
add fine.xml '<a/>'
add entity.xml "$document"
add subset.xml "<!DOCTYPE a [$rest"
eq "the search goes on behind files that are fine, and ends at the first one that is refused" \
  "a file in this place $entity entity.xml " "$(cd "$inputs" &&
    perl -e "${entity_search:?}" "this place" sonar-input.txt fine.xml entity.xml subset.xml | tr '\0' ' ')"

fresh
artifact "$inputs"
add report.xml "$document"
run SONAR_MAX_INPUT_BYTES=2
refused "the limits come before the search" "the inputs hold 42 bytes, the limit is 2"
start=(verify_inputs "$inputs")
run SONAR_TRUSTED
refused "verify_inputs by itself: without SONAR_TRUSTED it is a fork" \
  "a file in the fork's inputs $entity: ./report.xml"
start=(main)

# in_tree <case> <reason> <content> [<path>] runs with this file in the tree, which is refused, and with an artifact
# that is fine. The tree and the inputs lose their node_modules folders, and nothing else is changed.
in_tree() {
  local path="${4:-report.xml}" all
  fresh
  artifact "$inputs" b.txt
  write_file "$tree/$path" "$3"
  all="$(state "$work")"
  put "$tree" node_modules/a.js
  put "$inputs" node_modules/a.js
  run
  eq "the tree: $1" "1 $all 1 ::error::a file in the fork's tree $2: ./$path" \
    "$rc $(state "$work") $(commands) $(tail -n 1 "$tmp/log")"
}
in_tree "a file that starts like text in UTF-16" "$mark" '<\0text' data.bin
in_tree "another encoding" "$encoding" '<?xml version="1.0" encoding="UTF-7"?><a/>'
in_tree "an entity" "$entity" "$document"
in_tree "declarations" "$subset" "<!DOCTYPE a [$rest"
in_tree "an entity in a folder .git further down" "$entity" "$document" sub/.git/report.xml

fresh
artifact "$inputs" b.txt
write_file "$tree/"$'b\n::error::c\n##[error]d' "$document"
run
refused "the tree: a line break in a name, shown on one line" \
  "a file in the fork's tree $entity: \$'./b\\n::error::c\\n#\\043[error]d'"

fresh
artifact "$inputs" b.txt
write_file "$tree/.git/entity.xml" "$document"
run
arrived "the tree: Git's own folder is not searched, and stays" \
  "./.git/entity.xml:$document ./a.txt:tree ./b.txt:inputs"

fresh
artifact "$inputs" b.txt
write_file "$tree/node_modules/entity.xml" "$document"
write_file "$tree/entity.jspx" "$document"
run
arrived "the tree: nothing is refused for a file that is removed" "./a.txt:tree ./b.txt:inputs"

IFS= read -r page << 'EOF'
<!DOCTYPE html><script>doctype = /<!DOCTYPE(?:[^>"'[\]]|"[^"]*"|'[^']*')+(?:\[[^\]]*\])?>/i</script>
EOF
fresh
artifact "$inputs" b.txt
echo "$page" > "$tree/page.html"
run
arrived "the tree: a page with a script that holds a pattern for a DOCTYPE" \
  "./a.txt:tree ./b.txt:inputs ./page.html:$page"

# -- What the tree has already -----------------------------------------------
replace="an artifact must not replace anything in the tree or in another artifact"
fresh
artifact "$inputs" a.txt b.txt
run
refused "a file that the tree has, too" "$replace: ./a.txt"

fresh
artifact "$inputs" a.txt/b.txt
run
refused "a folder where the tree has a file" "$replace: ./a.txt"

fresh
mkdir "$tree/b.txt"
artifact "$inputs" b.txt
run
refused "a file where the tree has an empty folder" "$replace: ./b.txt"

fresh
artifact "$inputs/sonar-input-a" sub/b.txt
artifact "$inputs/sonar-input-b" sub/b.txt
run
eq "two artifacts with one path: the first stays" \
  "1 ./a.txt:tree ./sub/b.txt:sonar-input-a ::error::$replace: ./sub/b.txt" \
  "$rc $(state "$tree") $(tail -n 1 "$tmp/log")"

touch "$tmp/folds"
fresh
artifact "$inputs" A.TXT
run
if [[ -e "$tmp/FOLDS" ]]; then
  refused "a path that differs only by case, where the file system folds case" "$replace: ./A.TXT"
else
  arrived "a path that differs only by case, where the file system does not fold case" "./A.TXT:inputs ./a.txt:tree"
fi

# Behind the longer name of the tree the path is too long for one system call, so only from inside the tree it is seen.
fresh
tree="$work/$(printf 'tree%.0s' {1..20})"
artifact "$inputs"
long="$(printf 'folder/%.0s' {1..600})"
long="${long:0:$(getconf PATH_MAX "$work") - ${#inputs} - 20}"
long="${long%/}/b.txt"
for folder in "$inputs" "$tree"; do
  mkdir -p "$folder"
  (cd "$folder" && mkdir -p "${long%/*}" && echo "${folder##*/}" > "$long")
done
run
refused "a file with a very long path that the tree has, too" "$replace: ./$long"

for target in b.txt sub; do
  fresh
  mkdir "$work/sub"
  artifact "$inputs" b.txt sub/c.txt
  ln -s "../$target" "$tree/$target"
  start=(copy_inputs "$inputs" "$tree")
  run
  refused "copy_inputs by itself: a link in the tree to ../$target" "$replace: ./$target"
done
fresh
start=(copy_inputs "$inputs" "$tree")
run
refused "copy_inputs by itself: no artifact" "the inputs hold no artifact"
start=(main)

fresh
artifact "$inputs" run.sh private.txt
chmod 755 "$inputs/run.sh"
chmod 600 "$inputs/private.txt"
run
eq "permissions are copied" "0 ./private.txt ./run.sh" \
  "$rc $(cd "$tree" && find . \( -name run.sh -perm 755 -o -name private.txt -perm 600 \) | sort | paste -sd ' ' -)"

# -- Commands that fail ------------------------------------------------------
# find notes each call with its locale, which has to be C. The one with the number $failing does its work, then prints a
# name and fails.
find() {
  echo "${LC_ALL:-}" >> "$tmp/calls"
  command find "$@" || return
  [[ "$(($(wc -l < "$tmp/calls")))" -ne "$failing" ]] || { echo "find: ##[error]name" >&2; return 1; }
}
for failing in {1..14}; do
  fresh
  artifact "$inputs" b.txt
  : > "$tmp/calls"
  run
  calls="$(grep -c '^C$' "$tmp/calls")" || calls=0
  if [[ "$failing" -le 13 ]]; then
    eq "call $failing of find fails: the script stops there" "1 $failing ./a.txt:tree ::error::cannot read or clean" \
      "$rc $calls $(state "$tree") $(grep -oE '##.*|::error::cannot read or clean' "$tmp/log")"
  else
    eq "find is not called more often" "0 13 ./a.txt:tree ./b.txt:inputs" "$rc $calls $(state "$tree")"
  fi
done
unset -f find

cp() { command cp "$@"; printf 'cp: b\n##[error]c\n' >&2; return 1; }
fresh
artifact "$inputs" b.txt
run
eq "cp fails: its message is shown on one line" \
  "1 1 ::error::cannot copy the files into the tree: \$'cp: b\\n#\\043[error]c'" \
  "$rc $(commands) $(tail -n 1 "$tmp/log")"
unset -f cp

# find starts the first perl on the path. This one fails.
mkdir "$tmp/bin"
printf '#!/bin/sh\necho "##[error]name" >&2\nexit 1\n' > "$tmp/bin/perl"
chmod 755 "$tmp/bin/perl"
fresh
artifact "$inputs" b.txt
run PATH="$tmp/bin:$PATH"
refused "the search for entities fails" "cannot read or clean the whole folder $(printf '%q' "$tree")"

# This one hands over to the real perl, where a read ends after five bytes, without an error. a.txt has no more.
short='BEGIN { *CORE::GLOBAL::read = sub (*\$$;$) { CORE::read($_[0], ${$_[1]}, 5) } }'
cat > "$tmp/bin/perl" << EOF
#!/usr/bin/env bash
exec "$(command -v perl)" -e '$short'"\$2" "\${@:3}"
EOF
for place in tree inputs; do
  fresh
  artifact "$inputs"
  write_file "$work/$place/b.txt" "longer"
  run PATH="$tmp/bin:$PATH"
  refused "a file in the $place that is not read to its end" \
    "cannot read a file in the fork's $place to its end: ./b.txt"
done

# A folder can be opened like a file, but not read.
for path in unknown .; do
  eq "the search by itself: it names a path that it cannot read, and ends without an error: $path" \
    "cannot read a file in this place to its end $tmp/$path 0" \
    "$(perl -e "${entity_search:?}" "this place" "$tmp/$path" | tr '\0' ' '; echo "${PIPESTATUS[0]}")"
done

# -- Settings ----------------------------------------------------------------
# wrong_setting <name=value|name> <error> runs with it: nothing is changed, also not where the script starts
wrong_setting() {
  local all
  fresh
  put "$tree" b.jsp
  put "$work" node_modules/a.js b.jsp
  ln -s a.txt "$tree/link"
  ln -s b.jsp "$work/link"
  artifact "$inputs/sonar-input" node_modules/a.js b.jsp
  all="$(state "$work")"
  run "$1"
  eq "${1/"$tmp"/…}: refused, and nothing is changed anywhere" "1 $all ::error::$2" \
    "$rc $(state "$work") $(tail -n 1 "$tmp/log")"
}
wrong_setting SONAR_TREE="$tmp/unknown" "cannot enter the folder $(printf '%q' "$tmp/unknown")"
wrong_setting SONAR_TREE= "SONAR_TREE must be set and not empty"
wrong_setting SONAR_INPUTS= "SONAR_INPUTS must be set and not empty"
wrong_setting SONAR_TRUSTED "SONAR_TRUSTED must be set, even when it is empty"
wrong_setting SONAR_MAX_INPUT_FILES=1e3 "SONAR_MAX_INPUT_FILES must be a number, got 1e3"
wrong_setting SONAR_MAX_INPUT_BYTES=2GB "SONAR_MAX_INPUT_BYTES must be a number, got 2GB"

# -- The file itself ---------------------------------------------------------
start=(bash "$here/prepare-tree.sh")
fresh
put "$tree" node_modules/a.js sub/node_modules/a.js b.jsp c.tag d.tagx
ln -s a.txt "$tree/link"
artifact "$inputs/sonar-input-a" node_modules/a.js b.jsp c.tag sub/c.xml
artifact "$inputs/sonar-input-b" d.xml e.xml
run
arrived "prepare-tree.sh as a file" \
  "./a.txt:tree ./d.xml:sonar-input-b ./e.xml:sonar-input-b ./sub/c.xml:sonar-input-a"
eq "the log for a fork has the counts" "Links removed from $(printf '%q' "$tree"): 1
The code counts as a fork's: node_modules folders, JSP and tag files are removed
Removed from $(printf '%q' "$tree"), node_modules folders: 2, JSP and tag files: 3
Removed from $(printf '%q' "$inputs"), node_modules folders: 1, JSP and tag files: 2
Inputs checked, artifacts: 2, files: 5, bytes: 46
Copied into $(printf '%q' "$tree"), artifacts: 2, files: 3" "$(< "$tmp/log")"

fresh
artifact "$inputs"
run SONAR_TRUSTED=true
eq "the log for own code says that nothing else is removed" "Links removed from $(printf '%q' "$tree"): 0
The code is the repository's own: node_modules folders, JSP and tag files stay
Inputs checked, artifacts: 1, files: 1, bytes: 2
Copied into $(printf '%q' "$tree"), artifacts: 1, files: 0" "$(< "$tmp/log")"

if [[ "$failed" -ne 0 ]]; then echo "prepare-tree tests FAILED"; exit 1; fi
echo "All prepare-tree tests passed."
