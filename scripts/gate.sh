#!/usr/bin/env bash
# gate.sh <gate script>...: runs each, `make test`'s whole gate. A script whose test steps failed (scripts/test-steps.sh
# lists them) lets the next ones run; one that stopped at a check, a build or a formatter ends the gate. The last line
# names every step that failed.
set -euo pipefail
GATE_FAILED=$(mktemp)
export GATE_FAILED
trap 'rm -f "$GATE_FAILED"' EXIT
stopped=
for script; do
  before=$(wc -l <"$GATE_FAILED")
  if "$script"; then continue; fi
  if [ "$(wc -l <"$GATE_FAILED")" -eq "$before" ]; then
    stopped="stopped at a check of $script"
    break
  fi
done
failed=$(tr '\n' ' ' <"$GATE_FAILED")
if [ -n "$stopped$failed" ]; then
  echo "gate: ${stopped}${stopped:+${failed:+; }}${failed:+failed at ${failed% }}" >&2
  exit 1
fi
echo "gate: every script passed: $*"
