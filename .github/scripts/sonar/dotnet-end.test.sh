#!/usr/bin/env bash
# Tests dotnet-end.sh with a fake scanner: where it starts, with which arguments and in which environment, and that a
# refusal starts nothing.
#
# Run locally: bash .github/scripts/sonar/dotnet-end.test.sh
set -euo pipefail

export SONAR_TOKEN=fake-token LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/dotnet-end.sh"

tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
failed=0
runs=0
mkdir "$tmp/tree" "$tmp/cwd"

eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
refused() { eq "$1" "1 ::error::$2" "$rc $(cat "$tmp/started" "$tmp/errors" 2> /dev/null)"; }

# It is no shell, because a shell adds variables of its own.
cat > "$tmp/scanner" <<FAKE
#!$(type -P perl)
use Cwd;
open(my \$file, '>', '$tmp/started') or die;
print \$file join("\n", getcwd(), @ARGV), "\n";
print \$file map { "\$_=\$ENV{\$_}\n" } grep { !/^(_|SHLVL|PWD|OLDPWD)\$/ } sort keys %ENV;
print "::error::from the scanner\n";
exit(\$ENV{FAKE_EXIT} // 0);
FAKE
chmod +x "$tmp/scanner"

run() {
  local setting
  work="$tmp/run-$((++runs))"
  rm -f "$tmp/started"
  set +e
  (
    set -e
    export SONAR_DOTNET_BIN="$tmp/scanner" SONAR_TREE="$tmp/tree" SONAR_CWD="$tmp/cwd" SONAR_TRUSTED=false \
      SONAR_FORK_PATH="$work/tools" DOTNET_ROOT=/opt/dotnet HOME=/home/test GITHUB_TOKEN=runner
    for setting in "$@"; do export "${setting?}"; done
    main
  ) > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
}

run
eq "fork: folder, arguments and the whole environment" "0 $tmp/cwd
end
/d:sonar.token=fake-token
DOTNET_ROOT=/opt/dotnet
HOME=/home/test
LANG=C.UTF-8
PATH=$work/tools" "$rc $(grep -v '^MSYS2\|^__CF' "$tmp/started")"
eq "fork: its PATH holds five tools" $'basename\ndirname\nreadlink\nsh\nuname' "$(ls -A "$work/tools")"
eq "the token is not in the log" "" "$(cat "$tmp/log" "$tmp/errors" | grep -F fake-token)"
word="$(sed -n 's/^::stop-commands:://p' "$tmp/log")"
eq "what the scanner prints is no command" "::stop-commands::$word
::error::from the scanner

::$word::
The scanner ended with exit code 0" "$(< "$tmp/log")"
run SONAR_TRUSTED=
eq "an empty SONAR_TRUSTED means a fork" "" "$(grep GITHUB_TOKEN "$tmp/started")"

run SONAR_TRUSTED=true SONAR_FORK_PATH= FAKE_EXIT=3
eq "own code: folder and arguments, and the exit code comes back" "3 $tmp/cwd
end
/d:sonar.token=fake-token" "$rc $(head -n 3 "$tmp/started")"
eq "own code: keeps the runner's environment" "GITHUB_TOKEN=runner" "$(grep '^GITHUB_TOKEN' "$tmp/started")"

for name in SONAR_DOTNET_BIN SONAR_TREE SONAR_CWD SONAR_TOKEN SONAR_FORK_PATH DOTNET_ROOT; do
  run "$name="
  refused "$name is empty" "$name must be set and not empty"
done
run SONAR_TREE="$tmp/missing"
eq "no tree" "1" "$rc"
run SONAR_CWD="$tmp/missing"
eq "no folder of the scanner" "1" "$rc"
run SONAR_DOTNET_BIN="$tmp/a=b"
refused "a path that env would take for a variable" "SONAR_DOTNET_BIN must not contain ="
run SONAR_FORK_PATH="$tmp/tree/tools"
refused "the tools lie inside the tree" "SONAR_FORK_PATH must lie outside the tree"

if [[ "$failed" -ne 0 ]]; then echo "dotnet-end tests FAILED"; exit 1; fi
echo "All dotnet-end tests passed."
