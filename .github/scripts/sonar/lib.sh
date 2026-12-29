# shellcheck shell=bash
# Helpers shared by the scripts in this folder, which source this file. It sets no shell option and no variable.

# With them, a program could ask GitHub for an identity token of the default branch. Nothing the scripts start needs one.
# This keeps them out of the environment of programs; it does not stop code that runs on the runner and looks for them.
unset ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN

# fail writes to stderr, because it is also called where stdout is captured. There it ends only the subshell, so the
# caller has to end itself.
fail() { echo "::error::$*" >&2; exit 1; }

notice() { echo "::notice::$*"; }

require_env() {
  local name
  for name in "$@"; do
    [[ -n "${!name:-}" ]] || fail "$name must be set and not empty"
  done
}

# shown prints a value from outside so that the runner's log cannot take it for a command: on one line, and with every
# "##[" broken up, which the runner reads anywhere in a line and %q leaves as it is in the form $'…'. The caller puts
# text of its own in front, because a line that starts with "::" is a command, too.
shown() {
  local LC_ALL=C text
  printf -v text '%q' "$1"
  printf '%s\n' "${text//'##['/'#\043['}"
}

is_safe_name() { local LC_ALL=C; [[ "$1" =~ ^[A-Za-z0-9._/+=@-]+$ ]]; }

is_commit() { local LC_ALL=C; [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }

# set_output appends one step output. A value with any other character is refused: a line break would add an output.
set_output() {
  local LC_ALL=C
  [[ "$2" =~ ^[A-Za-z0-9._/+=@:-]*$ ]] ||
    fail "output $1 must hold only letters, digits and . _ / + = @ : -, got $(shown "$2")"
  echo "$1=$2" >> "$GITHUB_OUTPUT" || fail "cannot write output $1"
}

# run_as_text <command…> runs the command so that the runner takes nothing it prints for a command of its own, and returns
# its exit code.
run_as_text() {
  local word code=0
  printf -v word '%08x%08x%08x%08x' "$SRANDOM" "$SRANDOM" "$SRANDOM" "$SRANDOM"
  echo "::stop-commands::$word"
  "$@" 2>&1 || code=$?
  # The line break in front ends a last line that the command left open.
  printf '\n::%s::\n' "$word"
  return "$code"
}

# The scripts reach GitHub's API only through this function, so a test can replace it.
api() { gh api "$@"; }
