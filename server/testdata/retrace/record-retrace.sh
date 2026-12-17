#!/usr/bin/env bash
# Records what R8's retrace (the Android SDK's cmdline-tools) answers for each
# case of cases/: its stack.txt, an obfuscated stack trace, retraced with its
# mapping.txt into retraced.txt. stacksRetraceAsR8RetraceDoes compares
# Retrace with them. Run it again when a case is added or changed.
set -euo pipefail
cd "$(dirname "$0")"
retrace=${ANDROID_HOME:?the Android SDK}/cmdline-tools/latest/bin/retrace
version=$("$retrace" --version | sed 's/ (.*//')
echo "$version" >retrace-version.txt
given=$(mktemp)
errors=$(mktemp)
trap 'rm -f "$given" "$errors"' EXIT
recorded=0 refused=0
for dir in cases/*/; do
  # retrace reads what R8 says of outlines, synthesized methods and frames to
  # rewrite only from a mapping that declares its version, as every mapping R8
  # writes does; a case's mapping that declares none is given one
  if grep -q '"com.android.tools.r8.mapping"' "$dir/mapping.txt"; then
    cp "$dir/mapping.txt" "$given"
  else
    { printf '# {"id":"com.android.tools.r8.mapping","version":"2.2"}\n'; cat "$dir/mapping.txt"; } >"$given"
  fi
  # retrace refuses a mapping file its parser does not take: no answer then, and the test leaves the case out
  if "$retrace" --quiet "$given" "$dir/stack.txt" >"$dir/retraced.txt" 2>"$errors"; then
    recorded=$((recorded + 1))
  else
    rm "$dir/retraced.txt"
    refused=$((refused + 1))
    echo "retrace refused ${dir%/}, which keeps no retraced.txt:" >&2
    cat "$errors" >&2
  fi
done
echo "$(cat retrace-version.txt): $recorded cases recorded, $refused refused"
