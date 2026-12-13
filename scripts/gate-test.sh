#!/usr/bin/env bash
# gate.sh and test-steps.sh held to what they are for, with planted gate scripts: every failing test step of every
# script is named in the last line of one run, and a failing check ends the run where it is.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
# plant <name> <line...>: a gate script of these lines
plant() {
  local file=$dir/$1.sh
  shift
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "source '$PWD/scripts/test-steps.sh'" "$@" >"$file"
  chmod +x "$file"
}
# expect <exit code> <last line> <what else the output holds, or nothing> <script...>
expect() {
  local code=$1 last=$2 holds=$3 got=0 out
  shift 3
  out=$(scripts/gate.sh "${@/#/$dir/}" 2>&1) || got=$?
  if [ "$got" != "$code" ] || [ "$(tail -n 1 <<<"$out")" != "$last" ] || ! grep -qF -- "$holds" <<<"$out"; then
    printf '%s\n' "$out" "gate-test: want exit $code, \"$holds\" and the last line: $last" >&2
    exit 1
  fi
}
plant two 'test_step unit sh -c "echo unit broke; exit 1"' 'test_step slow true' \
  'test_step fuzz sh -c "echo fuzz broke; exit 1"' 'test_steps_end clean'
plant one 'test_step unit false' 'test_steps_end clean'
plant check 'sh -c "exit 3"' 'test_step unit true' 'test_steps_end clean'
plant clean 'test_step unit true' 'test_steps_end clean'
expect 1 "gate: failed at two/unit two/fuzz one/unit" "fuzz broke" two.sh one.sh clean.sh
expect 1 "gate: failed at two/unit two/fuzz one/unit" "clean: clean" two.sh one.sh clean.sh
expect 1 "gate: stopped at a check of $dir/check.sh" "" check.sh one.sh
expect 1 "gate: stopped at a check of $dir/check.sh; failed at one/unit" "" one.sh check.sh two.sh
expect 0 "gate: every script passed: $dir/clean.sh" "clean: clean" clean.sh
echo "gate-test: gate.sh names every failed step and stops at a failing check"
