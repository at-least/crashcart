#!/bin/sh
# Records what R8's retrace (the Android SDK's cmdline-tools) answers for each
# case of cases/: its stack.txt, an obfuscated stack trace, retraced with its
# mapping.txt into retraced.txt. stacksRetraceAsR8RetraceDoes compares
# Retrace with them. Run it again when a case is added or changed.
set -eu
cd "$(dirname "$0")"
retrace=${ANDROID_HOME:?the Android SDK}/cmdline-tools/latest/bin/retrace
"$retrace" --version | sed 's/ (.*//' >retrace-version.txt
given=$(mktemp)
trap 'rm -f "$given"' EXIT
for dir in cases/*/; do
  # retrace reads what R8 says of outlines, synthesized methods and frames to
  # rewrite only from a mapping that declares its version, as every mapping R8
  # writes does; a case's mapping that declares none is given one
  if grep -q '"com.android.tools.r8.mapping"' "$dir/mapping.txt"; then
    cp "$dir/mapping.txt" "$given"
  else
    { printf '# {"id":"com.android.tools.r8.mapping","version":"2.2"}\n'; cat "$dir/mapping.txt"; } >"$given"
  fi
  # retrace refuses a mapping file its parser does not take: no answer then
  "$retrace" --quiet "$given" "$dir/stack.txt" >"$dir/retraced.txt" 2>/dev/null || rm "$dir/retraced.txt"
done
