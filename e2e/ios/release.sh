#!/usr/bin/env bash
# An iOS app's release step with bash and curl (7.87 or newer, for --url-query) alone: each DWARF file of the build's dSYM, then the release with the
# commits, its version and build read from the built app's Info.plist, as the SDK reads them, under the service every
# iOS app's SDK sends as, ios.
#   VIGIL_URL=… VIGIL_TOKEN=<ci token> release.sh <App.app> <App.app.dSYM> <project>
set -euo pipefail
app=${1:?usage: release.sh <App.app> <App.app.dSYM> <project>}
dsym=${2:?usage: release.sh <App.app> <App.app.dSYM> <project>}
project=${3:?usage: release.sh <App.app> <App.app.dSYM> <project>}
url=${VIGIL_URL:?release.sh: VIGIL_URL is the vigil server}
auth="Authorization: Bearer ${VIGIL_TOKEN:?release.sh: VIGIL_TOKEN is a ci token}"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Info.plist")
for dwarf in "$dsym"/Contents/Resources/DWARF/*; do
  curl --fail-with-body -sS -H "$auth" --data-binary "@$dwarf" "$url/api/v1/symbols?project=$project"
done
git rev-list --max-count=1000 HEAD |
  curl --fail-with-body -sS -H "$auth" --data-binary @- \
    --url-query "version=$version" --url-query "build=$build" \
    "$url/api/v1/releases?project=$project&service=ios"
