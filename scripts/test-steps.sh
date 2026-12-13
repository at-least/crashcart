# shellcheck shell=bash
# Sourced by each gate script. Its format, build and rule checks come first and end it where one fails (set -e); its
# test steps come after them and all run, so one run shows every failure.
# bash 3.2, the mini's, takes an empty array for an unset one, so the failed steps are a string
gate=$(basename "$0" .sh)
failed=

# test_step <name> <command...>: a failing step is noted, and the next ones run. The command is no function that counts
# on set -e, which bash turns off inside an `if`.
test_step() {
  local name=$1
  shift
  if "$@"; then return 0; fi
  echo "$gate: $name failed; the other test steps run" >&2
  failed="$failed $name"
  # scripts/gate.sh's list of every script's
  if [ -n "${GATE_FAILED:-}" ]; then echo "$gate/$name" >>"$GATE_FAILED"; fi
}

# test_steps_end <what passed>: the gate script's last line
test_steps_end() {
  if [ -n "$failed" ]; then
    echo "$gate: failed at$failed" >&2
    exit 1
  fi
  echo "$gate: $1"
}
