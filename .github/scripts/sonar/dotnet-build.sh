#!/usr/bin/env bash
# Builds the C# code between the two steps of the SonarScanner for .NET, because C# is analysed by the compiler. A build
# runs what the project files say, so this step gets no token.
#
# On Linux the code is built in a container that has no secret, no rights and no way to the runner's programs, and works
# on copies: the tree and the scanner's folder stay as they were. Of what it leaves, only the results of the analysis
# are taken over. The files that tell the scanner what to read are written anew here, from checked values, and they name
# nothing outside the tree and the results. On Windows, which has no such container, only the repository's own code is
# built, on the runner itself.
#
# Reads: SONAR_TREE, SONAR_CWD (the folder in which dotnet-begin.sh started the scanner), RUNNER_OS,
#        SONAR_TRUSTED (true for the repository's own code; every other value means a fork)
#        Only on Linux: SONAR_DOTNET_BIN (the scanner), SONAR_SETTINGS_FILE (which dotnet-begin.sh has written),
#        SONAR_BUILD_DIR (a folder for the copies, missing or empty), SONAR_BUILD_IMAGE (the image of the container,
#        which gets the runner's .NET SDK), DOTNET_ROOT, HOME, SONAR_ANALYSERS (where the scanner keeps the analysers,
#        default /tmp/.sonarqube), SONAR_MAX_INPUT_BYTES (default 2147483648)
# Writes: the results into SONAR_CWD; on Windows the build's files into the tree
set -euo pipefail

folder="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=/dev/null
source "$folder/lib.sh"
# shellcheck source=/dev/null
source "$folder/prepare-tree.sh"
# shellcheck source=/dev/null
source "$folder/run-scanner.sh"

# copy_sdk_choice <tree> <folder>: dotnet looks for a global.json, which can choose the SDK, only where it is started.
copy_sdk_choice() { [[ ! -f "$1/global.json" ]] || cp "$1/global.json" "$2/global.json"; }

# build_apart <tree> <folder of the scanner> builds copies of the two in the container, where they have the paths of the
# originals. The user of the container is not one of the runner.
build_apart() {
  local tree="$1" cwd="$2" analysers="${SONAR_ANALYSERS:-/tmp/.sonarqube}" targets="$HOME/.local/share/Microsoft/MSBuild"
  local tool path
  tool="$(dirname "$SONAR_DOTNET_BIN")"
  for path in "$analysers" "$targets" "$tool" "$DOTNET_ROOT"; do
    [[ -d "$path" ]] || fail "the build needs the folder $(shown "$path")"
  done
  # docker would create a missing folder on the way to a volume as root's, and the build writes beside the targets.
  mkdir -p "$SONAR_BUILD_DIR/home/${targets#"$HOME"/}" &&
    cp -R "$tree" "$SONAR_BUILD_DIR/tree" && cp -R "$cwd" "$SONAR_BUILD_DIR/cwd" &&
    copy_sdk_choice "$tree" "$SONAR_BUILD_DIR/cwd" && chmod -R a+rwX "$SONAR_BUILD_DIR" ||
    fail "cannot copy the tree for the build"
  run_as_text docker run --rm --user 10001:10001 --cap-drop ALL --security-opt no-new-privileges --pids-limit 4096 \
    --volume "$SONAR_BUILD_DIR/home:$HOME" --volume "$SONAR_BUILD_DIR/tree:$tree" --volume "$SONAR_BUILD_DIR/cwd:$cwd" \
    --volume "$targets:$targets:ro" --volume "$analysers:$analysers:ro" --volume "$tool:$tool:ro" \
    --volume "$SONAR_SETTINGS_FILE:$SONAR_SETTINGS_FILE:ro" --volume "$DOTNET_ROOT:$DOTNET_ROOT:ro" --workdir "$cwd" \
    --env "HOME=$HOME" --env "DOTNET_ROOT=$DOTNET_ROOT" --env "PATH=$DOTNET_ROOT:/usr/bin:/bin" \
    --env DOTNET_NOLOGO=true --env DOTNET_CLI_TELEMETRY_OPTOUT=true \
    "$SONAR_BUILD_IMAGE" "$DOTNET_ROOT/dotnet" build "$tree"
}

# value_of <file> <element> <pattern> prints the text of an XML element that has a line of its own, as the scanner
# writes it. It fails when there is not exactly one such line or the text does not match the pattern as a whole.
value_of() {
  local LC_ALL=C text
  # The = keeps the line of an empty element, which the shell would drop from the end.
  text="$(sed -n "s:^ *<$2>\([^<]*\)</$2>\$:=\1:p" "$1")"
  text="${text#=}"
  [[ "$text" =~ ^($3)$ ]] || return 1
  printf '%s\n' "$text"
}

# A text on one line that needs no escape in XML.
plain='[^[:cntrl:]<>&"]+'

# in_tree <tree> <path>: the path names a file of the tree, which has no links.
in_tree() { [[ "$2" == "$1"/* && "$2/" != */../* && -f "$2" ]]; }

# take_project <number> <tree> <folder of the scanner> takes over one built project. It runs in the build's folder
# .sonarqube. A project or a source that is not in the tree is left out: the build or a package made it.
take_project() {
  local number="$1" tree="$2" to="$3/.sonarqube" info="out/$1/ProjectInfo.xml" name type guid path excluded source
  local element text variant=""
  [[ "$(value_of "$info" ProjectLanguage '.*')" == "C#" ]] || { echo "Project $number is not C#, left out"; return 0; }
  name="$(value_of "$info" ProjectName "$plain")" && type="$(value_of "$info" ProjectType 'Product|Test')" &&
    guid="$(value_of "$info" ProjectGuid '[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}')" &&
    excluded="$(value_of "$info" IsExcluded 'true|false')" &&
    path="$(value_of "$info" FullPath "$plain")" ||
    fail "the build describes project $number in an unusual way"
  in_tree "$tree" "$path" || { echo "Project $number is not in the tree, left out"; return 0; }
  mkdir -p "$to/out/$number/output-cs" "$to/conf/$number" || fail "cannot create the folders of project $number"

  if [[ -f "conf/$number/FilesToAnalyze.txt" ]]; then
    while IFS= read -r source; do
      source="${source#$'\xef\xbb\xbf'}"
      if in_tree "$tree" "$source"; then printf '%s\n' "$source"; fi
    done < "conf/$number/FilesToAnalyze.txt"
  fi > "$to/conf/$number/FilesToAnalyze.txt"
  take_files "out/$number" "$to" '^Issues[.]json$'
  take_files "out/$number/output-cs" "$to" '^[a-z-]+[.]pb$'

  # They tell the builds of one project for several frameworks apart.
  for element in Configuration Platform TargetFramework; do
    if text="$(value_of "$info" "$element" "$plain")"; then variant+="  <$element>$text</$element>"$'\n'; fi
  done
  cat > "$to/$info" << XML
<?xml version="1.0" encoding="utf-8"?>
<ProjectInfo xmlns="http://www.sonarsource.com/msbuild/integration/2015/1">
  <ProjectName>$name</ProjectName>
  <ProjectLanguage>C#</ProjectLanguage>
  <ProjectType>$type</ProjectType>
  <ProjectGuid>$guid</ProjectGuid>
  <FullPath>$path</FullPath>
  <IsExcluded>$excluded</IsExcluded>
  <AnalysisResultFiles>
    <AnalysisResultFile Id="FilesToAnalyze" Location="$to/conf/$number/FilesToAnalyze.txt" />
  </AnalysisResultFiles>
  <AnalysisSettings>
    <Property Name="sonar.cs.roslyn.reportFilePaths">$to/out/$number/Issues.json</Property>
    <Property Name="sonar.cs.analyzer.projectOutPaths">$to/out/$number</Property>
  </AnalysisSettings>
$variant</ProjectInfo>
XML
  taken=$((taken + 1))
}

# take_files <folder> <where to> <pattern> copies the files of the folder whose names match.
take_files() {
  local LC_ALL=C file
  for file in "$1"/*; do
    [[ -f "$file" && "${file##*/}" =~ $3 ]] || continue
    mkdir -p "$2/$1" && cp "$file" "$2/$file" 2> /dev/null || fail "cannot take over $(shown "$file")"
  done
}

# take_results <folder of the scanner after the build> <tree> <folder of the scanner>
take_results() (
  local results="$1/.sonarqube" project bytes taken=0 max_bytes="${SONAR_MAX_INPUT_BYTES:-2147483648}"
  [[ -d "$results" && ! -L "$results" ]] || fail "the build must leave the folder .sonarqube"
  refuse "the build must leave only files and folders" "$results" ! -type f ! -type d
  bytes="$(count_bytes "$results")" || exit 1
  ((bytes <= 10#$max_bytes)) || fail "the build left $bytes bytes, the limit is $max_bytes"
  enter "$results"
  shopt -s nullglob
  for project in out/*/ProjectInfo.xml; do
    project="${project#out/}" project="${project%/*}"
    if [[ ! "$project" =~ ^[0-9]{1,6}$ ]]; then
      echo "Results left out: $(shown "$project")"
      continue
    fi
    take_project "$project" "$2" "$3"
  done
  ((taken > 0)) || fail "the build left no C# project"
  take_files out/ucfg2/cs "$3/.sonarqube" '^[A-Za-z0-9._+-]+[.](ucfgs|typedefs)$'
  take_files out/architecture/cs "$3/.sonarqube" '^[0-9]{1,6}[.][0-9]{1,6}[.]udg$'
  echo "Results of the build taken over, projects: $taken"
)

main() {
  local tree cwd path
  require_env SONAR_TREE SONAR_CWD
  tree="$(cd "$SONAR_TREE" && pwd -P)" || fail "SONAR_TREE must name an existing folder"
  cwd="$(cd "$SONAR_CWD" && pwd -P)" || fail "SONAR_CWD must name an existing folder"
  if [[ "${RUNNER_OS:-}" != Linux ]]; then
    [[ "${SONAR_TRUSTED:-}" == true ]] || fail "code from a fork is built on Linux only"
    echo "Building the repository's own code on the runner"
    copy_sdk_choice "$tree" "$cwd"
    cd "$cwd" || fail "cannot enter the folder of SONAR_CWD"
    run_as_text dotnet build "$SONAR_TREE"
    return
  fi

  require_env SONAR_DOTNET_BIN SONAR_SETTINGS_FILE SONAR_BUILD_DIR SONAR_BUILD_IMAGE DOTNET_ROOT HOME
  # The container has each folder at its path on the runner, and docker splits a volume at the colon.
  for path in "$tree" "$cwd" "$HOME" "$DOTNET_ROOT" "$SONAR_DOTNET_BIN" "$SONAR_SETTINGS_FILE" "$SONAR_BUILD_DIR"; do
    is_safe_name "$path" && [[ "$path" == /* ]] || fail "the build needs plain absolute paths, got $(shown "$path")"
  done
  [[ -f "$SONAR_SETTINGS_FILE" ]] || fail "SONAR_SETTINGS_FILE must name an existing file"
  empty_folder SONAR_BUILD_DIR "$tree"
  echo "Building the code in a container"
  build_apart "$tree" "$cwd" || fail "the build failed"
  take_results "$SONAR_BUILD_DIR/cwd" "$tree" "$cwd"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main; fi
