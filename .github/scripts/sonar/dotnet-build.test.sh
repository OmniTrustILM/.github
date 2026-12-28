#!/usr/bin/env bash
# Tests dotnet-build.sh with a fake dotnet and a fake docker: how each is called, that the build of a fork changes
# neither the tree nor the folder of the scanner, and which of its results are taken over.
#
# Run locally: bash .github/scripts/sonar/dotnet-build.test.sh
set -euo pipefail

export LANG=C.UTF-8

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/dotnet-build.sh"

tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
failed=0
runs=0

eq() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else printf 'FAIL %s: expected %q, got %q\n' "$@"; failed=1; fi; }
refused() {
  eq "$1" "1" "$rc"
  if grep -qF -- "::error::$2" "$tmp/errors"; then echo "ok   $1: why"; else echo "FAIL $1: why"; cat "$tmp/errors"; failed=1; fi
}

mkdir -p "$tmp/bin" "$tmp/home/.local/share/Microsoft/MSBuild" "$tmp/analysers" "$tmp/tool" "$tmp/sdk"
cat > "$tmp/bin/dotnet" <<FAKE
#!/bin/sh
{ pwd -P; printf '%s\n' "\$@"; ls global.json; } > "$tmp/started" 2> /dev/null
echo "::error::from the build"
exit \${FAKE_EXIT:-0}
FAKE
# The fake docker notes its arguments and runs \$tmp/build, a test's own commands, in the copy of the scanner's folder.
cat > "$tmp/bin/docker" <<FAKE
#!/bin/sh
printf '%s\n' "\$@" > "$tmp/started"
echo "::error::from the build"
cd "\$SONAR_BUILD_DIR/cwd/.sonarqube" && . "$tmp/build"
FAKE
chmod +x "$tmp/bin/"*

# info <number> prints what a build writes about its project.
info() {
  cat << XML
<?xml version="1.0" encoding="utf-8"?>
<ProjectInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns="http://www.sonarsource.com/msbuild/integration/2015/1">
  <ProjectName>Calc</ProjectName>
  <ProjectLanguage>C#</ProjectLanguage>
  <ProjectType>Product</ProjectType>
  <ProjectGuid>25992608-e89f-4718-bcf7-7c6f4997bf40</ProjectGuid>
  <FullPath>TREE/src/Calc.csproj</FullPath>
  <IsExcluded>false</IsExcluded>
  <AnalysisSettings>
    <Property Name="sonar.other">value</Property>
  </AnalysisSettings>
  <Configuration>Debug</Configuration>
  <Platform>&amp;</Platform>
  <TargetFramework>net10.0</TargetFramework>
</ProjectInfo>
XML
}
info > "$tmp/info"
touch "$tmp/settings.xml"

# run <commands of the build> <name=value…> starts the script for a build that writes one project and then runs
# the commands. Exit code in $rc; the folder of the run is $work.
run() {
  local setting
  work="$tmp/run-$((++runs))"
  tree="$work/tree" cwd="$work/cwd" results="$work/cwd/.sonarqube"
  mkdir -p "$tree/src" "$results/conf" "$results/out"
  touch "$tree/src/Calc.csproj" "$tree/src/A.cs" "$tree/src/B c.cs" "$tree/global.json" "$results/conf/config.xml" "$cwd/x" "$work/x.csproj"
  rm -f "$tmp/started"
  cat > "$tmp/build" << COMMANDS
mkdir -p out/0/output-cs/Context out/ucfg2/cs out/architecture/cs conf/0
sed "s:TREE:$tree:" "$tmp/info" > out/0/ProjectInfo.xml
echo issues > out/0/Issues.json
echo metrics > out/0/output-cs/metrics.pb
echo taint > out/ucfg2/cs/0_1.ucfgs
echo graph > out/architecture/cs/0.1.udg
printf '\357\273\277%s\n' "$tree/src/A.cs" "$tree/src/B c.cs" "$tree/obj/made.cs" /etc/passwd "$tree/../cwd/x" > conf/0/FilesToAnalyze.txt
$1
COMMANDS
  set +e
  (
    set -e
    export PATH="$tmp/bin:$PATH" SONAR_TREE="$tree" SONAR_CWD="$cwd" SONAR_TRUSTED=false RUNNER_OS=Linux HOME="$tmp/home" \
      SONAR_DOTNET_BIN="$tmp/tool/dotnet-sonarscanner" SONAR_BUILD_DIR="$work/build" SONAR_ANALYSERS="$tmp/analysers" \
      SONAR_SETTINGS_FILE="$tmp/settings.xml" \
      SONAR_BUILD_IMAGE=example/image:1 DOTNET_ROOT="$tmp/sdk"
    for setting in "${@:2}"; do export "${setting?}"; done
    main
  ) > "$tmp/log" 2> "$tmp/errors"
  rc=$?
  set -e
}

# -- Windows -----------------------------------------------------------------
run "" RUNNER_OS=Windows SONAR_TRUSTED=true SONAR_BUILD_DIR= DOTNET_ROOT=
eq "Windows: built on the runner, outside the tree, with its global.json" "0 $cwd
build
$tree
global.json" "$rc $(< "$tmp/started")"
word="$(sed -n 's/^::stop-commands:://p' "$tmp/log")"
eq "Windows: what the build prints is no command" "Building the repository's own code on the runner
::stop-commands::$word
::error::from the build

::$word::" "$(< "$tmp/log")"
run "" RUNNER_OS=Windows SONAR_TRUSTED=true FAKE_EXIT=3
eq "Windows: a failed build fails the step" "3" "$rc"
for trusted in false TRUE ""; do
  run "" RUNNER_OS=Windows SONAR_TRUSTED="$trusted"
  refused "Windows, SONAR_TRUSTED is '$trusted'" "code from a fork is built on Linux only"
  eq "Windows, SONAR_TRUSTED is '$trusted': nothing is built" "no" "$([[ -e "$tmp/started" ]] || echo no)"
done

# -- Linux -------------------------------------------------------------------
run "echo changed > '../../tree/src/A.cs'; echo changed > conf/config.xml; touch conf/new.xml
  touch out/0/output-cs/other.txt out/0/output-cs/Context/Source.pb out/0/Telemetry.json out/new.json out/ucfg2/cs/x.lock
  cd out/architecture; touch 0.1.udg; cd cs; touch AnalysisLogger-1.log x.1.udg 0.udg 0.1.udg.txt 0.1234567.udg '0.1 .udg'"
eq "the call of docker" "0 run
--rm
--user
10001:10001
--cap-drop
ALL
--security-opt
no-new-privileges
--pids-limit
4096
--volume
$work/build/home:$tmp/home
--volume
$work/build/tree:$tree
--volume
$work/build/cwd:$cwd
--volume
$tmp/home/.local/share/Microsoft/MSBuild:$tmp/home/.local/share/Microsoft/MSBuild:ro
--volume
$tmp/analysers:$tmp/analysers:ro
--volume
$tmp/tool:$tmp/tool:ro
--volume
$tmp/settings.xml:$tmp/settings.xml:ro
--volume
$tmp/sdk:$tmp/sdk:ro
--workdir
$cwd
--env
HOME=$tmp/home
--env
DOTNET_ROOT=$tmp/sdk
--env
PATH=$tmp/sdk:/usr/bin:/bin
--env
DOTNET_NOLOGO=true
--env
DOTNET_CLI_TELEMETRY_OPTOUT=true
example/image:1
$tmp/sdk/dotnet
build
$tree" "$rc $(< "$tmp/started")"
eq "only the results are taken over" "./conf/0/FilesToAnalyze.txt
./conf/config.xml
./out/0/Issues.json
./out/0/ProjectInfo.xml
./out/0/output-cs/metrics.pb
./out/architecture/cs/0.1.udg
./out/ucfg2/cs/0_1.ucfgs" "$(cd "$results" && find . -type f | LC_ALL=C sort)"
eq "the tree and the scanner's settings are as before" "" "$(cat "$tree/src/A.cs" "$results/conf/config.xml")"
eq "the build can write beside the targets in its home" "drwxrwxrwx" \
  "$(ls -ld "$work/build/home/.local/share" | cut -c1-10)"
eq "global.json is not copied beside the scanner's files" "no" "$([[ -e "$cwd/global.json" ]] || echo no)"
eq "only sources in the tree are analysed" "$tree/src/A.cs
$tree/src/B c.cs" "$(< "$results/conf/0/FilesToAnalyze.txt")"
eq "the description of the project is written anew" "    <AnalysisResultFile Id=\"FilesToAnalyze\" Location=\"$results/conf/0/FilesToAnalyze.txt\" />
    <Property Name=\"sonar.cs.roslyn.reportFilePaths\">$results/out/0/Issues.json</Property>
    <Property Name=\"sonar.cs.analyzer.projectOutPaths\">$results/out/0</Property>" \
  "$(grep -E '<(Property|AnalysisResultFile) ' "$results/out/0/ProjectInfo.xml")"
eq "with the framework, without a value that is not plain" "  <Configuration>Debug</Configuration>
  <TargetFramework>net10.0</TargetFramework>
</ProjectInfo>" "$(tail -n 3 "$results/out/0/ProjectInfo.xml")"
eq "with the project's own values" "  <FullPath>$tree/src/Calc.csproj</FullPath>
  <ProjectGuid>25992608-e89f-4718-bcf7-7c6f4997bf40</ProjectGuid>
  <ProjectName>Calc</ProjectName>
  <ProjectType>Product</ProjectType>" "$(grep -E '<(FullPath|Project(Name|Guid|Type))>' "$results/out/0/ProjectInfo.xml" | LC_ALL=C sort)"
word="$(sed -n 's/^::stop-commands:://p' "$tmp/log")"
eq "what the build prints is no command" "::error::from the build

::$word::
Results of the build taken over, projects: 1" "$(sed '1,/^::stop/d' "$tmp/log")"

run "" SONAR_TRUSTED=true
eq "the repository's own code is built in the container, too" "0 run $results/out/0/ProjectInfo.xml" \
  "$rc $(head -n 1 "$tmp/started") $(ls "$results"/out/*/ProjectInfo.xml)"

run "mkdir out/1; sed '/ProjectLanguage/d' out/0/ProjectInfo.xml > out/1/ProjectInfo.xml; rm -r conf/0"
eq "a project that is not C# is left out, one without sources has an empty list" "0 0 yes" \
  "$rc $(cd "$results/out" && echo [0-9]*) $([[ -f "$results/conf/0/FilesToAnalyze.txt" && ! -s "$results/conf/0/FilesToAnalyze.txt" ]] && echo yes)"

run "sed 's/>Calc</>Žluť (old)</; s/net10.0/net8.0/; s:src/Calc:src/Ž (old):' out/0/ProjectInfo.xml > x
  mkdir -p out/1 out/2 out/0.Razor; mv x out/1/ProjectInfo.xml; cp out/0/*.xml out/0.Razor
  sed 's/C#/VB/' out/0/ProjectInfo.xml > out/2/ProjectInfo.xml; touch '$tmp/run-$((runs + 1))/tree/src/Ž (old).csproj'"
eq "several projects: each C# one is taken over, with its framework" "0 0 1 net10.0 net8.0" \
  "$rc $(cd "$results/out" && echo [0-9]*) $(sed -n 's:.*<TargetFramework>\(.*\)<.*:\1:p' "$results"/out/*/ProjectInfo.xml | xargs)"
eq "a name may have other letters and brackets" "  <ProjectName>Žluť (old)</ProjectName>" \
  "$(grep '<ProjectName>' "$results/out/1/ProjectInfo.xml")"
eq "results of another kind are named in the log" "Results left out: 0.Razor
Project 2 is not C#, left out" "$(grep 'left out' "$tmp/log")"

# -- Refusals ----------------------------------------------------------------
run "exit 1"
refused "a failed build" "the build failed"
eq "a failed build: nothing is taken over" "" "$(ls "$results/out")"
run "rm -r out/0"
refused "a build without a project" "the build left no C# project"
run "ln -s /etc/passwd out/0/output-cs/link.pb"
refused "a link among the results" "the build must leave only files and folders"
run "rm -r out/ucfg2; ln -s /etc out/ucfg2"
refused "a link in place of a folder" "the build must leave only files and folders"
run "mkfifo out/0/pipe"
refused "a pipe among the results" "the build must leave only files and folders"
run "" SONAR_MAX_INPUT_BYTES=10
refused "too many bytes" "the build left "
run "mv out/0 out/00000000"
refused "only a project with an unusual number" "the build left no C# project"
run "cd ..; mv .sonarqube moved; ln -s moved .sonarqube"
refused "a link in place of the results" "the build must leave the folder .sonarqube"
for change in 's/Calc</Ca\&amp;lc</' 's/>Product</>Other</' 's/-7c6f4997bf40//' 's/>false</>maybe</' \
  's/25992608-e89f/25992608e89f-/' 's:.*ProjectName.*:&@  <ProjectName></ProjectName>:' '/ProjectName/p' '/FullPath/d'; do
  run "sed '$change' out/0/ProjectInfo.xml | tr @ '\n' > x; mv x out/0/ProjectInfo.xml"
  refused "a project description changed by $change" "the build describes project 0 in an unusual way"
done

for path in "$tmp/info" 'TREE/../x.csproj' 'TREE/obj/made.csproj'; do
  run "sed 's:<FullPath>.*<:<FullPath>${path/TREE/$tmp/run-$((runs + 1))/tree}<:' out/0/ProjectInfo.xml > x; mv x out/0/ProjectInfo.xml"
  refused "only the project ${path#"$tmp/"}, which is not in the tree" "the build left no C# project"
done

for name in SONAR_TREE SONAR_CWD SONAR_DOTNET_BIN SONAR_SETTINGS_FILE SONAR_BUILD_DIR SONAR_BUILD_IMAGE DOTNET_ROOT; do
  run "" "$name="
  refused "$name is empty" "$name must be set"
done
for name in SONAR_TREE SONAR_CWD SONAR_SETTINGS_FILE; do
  run "" "$name=$tmp/missing"
  refused "$name does not exist" "$name must name an existing f"
done
run "" DOTNET_ROOT="$tmp/a:b"
refused "a path that docker would split" "the build needs plain absolute paths"
run "" SONAR_ANALYSERS="$tmp/missing"
refused "no analysers" "the build needs the folder"
run "" SONAR_BUILD_DIR="$tmp"
refused "the folder for the copies is not empty" "SONAR_BUILD_DIR must be an empty folder"

if [[ "$failed" -ne 0 ]]; then echo "dotnet-build tests FAILED"; exit 1; fi
echo "All dotnet-build tests passed."
