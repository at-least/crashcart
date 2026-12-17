#!/usr/bin/env bash
# An Android app's release step with bash and curl (7.87 or newer, for --url-query) alone: the build's R8 mapping and each native library, then the
# release with the commits, its version and build read from the built APK (versionName and versionCode), as the SDK
# reads them, under the service every Android app's SDK sends as, android. aapt2 is the Android SDK's newest build-tools'.
#   VIGIL_URL=… VIGIL_TOKEN=<ci token> release.sh <app.apk> <mapping.txt> <native libs dir> <project>
set -euo pipefail
usage="usage: release.sh <app.apk> <mapping.txt> <native libs dir> <project>"
apk=${1:?$usage}
mapping=${2:?$usage}
libs=${3:?$usage}
project=${4:?$usage}
url=${VIGIL_URL:?release.sh: VIGIL_URL is the vigil server}
auth="Authorization: Bearer ${VIGIL_TOKEN:?release.sh: VIGIL_TOKEN is a ci token}"
tools="${ANDROID_HOME:?release.sh: ANDROID_HOME is the Android SDK}/build-tools"
aapt2="$(find "$tools" -mindepth 2 -maxdepth 2 -name aapt2 | sort -V | tail -n 1)"
# read whole, then its first line: head ending early would end aapt2 with SIGPIPE, which pipefail fails on
badging=$("$aapt2" dump badging "$apk")
package=${badging%%$'\n'*}
version=$(sed -n "s/.* versionName='\([^']*\)'.*/\1/p" <<<"$package")
build=$(sed -n "s/.* versionCode='\([^']*\)'.*/\1/p" <<<"$package")
curl --fail-with-body -sS -H "$auth" --data-binary "@$mapping" "$url/api/v1/symbols?project=$project"
find "$libs" -name '*.so' -print0 | while IFS= read -r -d '' lib; do
  curl --fail-with-body -sS -H "$auth" --data-binary "@$lib" "$url/api/v1/symbols?project=$project"
done
git rev-list --max-count=1000 HEAD |
  curl --fail-with-body -sS -H "$auth" --data-binary @- \
    --url-query "version=$version" --url-query "build=$build" \
    "$url/api/v1/releases?project=$project&service=android"
