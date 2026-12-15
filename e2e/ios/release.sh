#!/usr/bin/env bash
# An iOS app's release step with bash and curl alone: each DWARF file of the build's dSYM, then the release with the
# commits, its version and build read from the built app's Info.plist, as the SDK reads them.
#   CRASHCART_URL=… CRASHCART_TOKEN=<ci token> release.sh <App.app> <App.app.dSYM> <project>
set -euo pipefail
app=${1:?usage: release.sh <App.app> <App.app.dSYM> <project>}
dsym=${2:?usage: release.sh <App.app> <App.app.dSYM> <project>}
project=${3:?usage: release.sh <App.app> <App.app.dSYM> <project>}
url=${CRASHCART_URL:?release.sh: CRASHCART_URL is the crashcart server}
auth="Authorization: Bearer ${CRASHCART_TOKEN:?release.sh: CRASHCART_TOKEN is a ci token}"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Info.plist")
for dwarf in "$dsym"/Contents/Resources/DWARF/*; do
  curl --fail-with-body -sS -H "$auth" --data-binary "@$dwarf" "$url/api/v1/symbols?project=$project"
done
git rev-list --max-count=1000 HEAD |
  curl --fail-with-body -sS -H "$auth" --data-binary @- \
    "$url/api/v1/releases?project=$project&version=$version&build=$build"
