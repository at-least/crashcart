#!/usr/bin/env bash
# Runs the binary the box will run before it is copied there: release-smoke.sh [--in-debian] <binary>.
# Run on Debian 13, the box's release. It refuses a binary that loads a library of a package outside the run section of
# debian/packages.txt (what the box installs, RUNBOOK.md Install step 1), needs a glibc symbol newer than Debian 13's,
# or says another version than scripts/release-version.sh, then makes its database with `init` on an empty directory
# and starts it there as the unit does (umask 027, the settings of crashcart.env), creates a project, sends RUNBOOK.md's deploy-check batch and one to /v1/batches, reads /health, asks
# the attention tool, and stops it with SIGTERM. Telegram's API is an address where nothing listens: the run tells
# no one, and its one getMe that gets no answer is the journal's one error line let stand. With --in-debian the binary runs alone in a bare debian:trixie
# container holding only the run section's packages, as an account without rights; that needs Docker and Debian's
# mirror.
set -euo pipefail
in_debian=false
if [[ ${1:-} == --in-debian ]]; then
  in_debian=true
  shift
fi
binary=$(realpath "$1")
version=$("$(dirname "$0")/release-version.sh")
fail() {
  echo "release-smoke: $1" >&2
  exit 1
}

. /etc/os-release
[[ $VERSION_ID == 13 ]] || fail "runs on Debian 13, the box's release, whose packages it reads; this is $PRETTY_NAME"
list=debian/packages.txt
run_packages=" $("$(dirname "$0")/../debian/section.sh" run | tr '\n' ' ')"
libraries=$(env -i ldd "$binary")
! grep -q 'not found' <<<"$libraries" || fail "$binary needs a library this machine lacks: $(grep 'not found' <<<"$libraries")"
while read -r library; do
  owner=$(dpkg -S "$(realpath "$library")" | cut -d: -f1)
  [[ $run_packages == *" $owner "* ]] \
    || fail "$binary loads $library of the package $owner, which the run section of $list does not name: build with make linux (--static-swift-stdlib), or add $owner there"
done < <(sed -n 's/.* => \(\/[^ ]*\) .*/\1/p' <<<"$libraries")
# Debian 13's glibc, the box's: a binary built where glibc is newer may need a symbol the box lacks
debian_13_glibc=2.41
needed=$(objdump -T "$binary" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n 1)
[[ $(printf '%s\n%s\n' "$needed" "$debian_13_glibc" | sort -V | tail -n 1) == "$debian_13_glibc" ]] \
  || fail "$binary needs GLIBC_$needed, newer than Debian 13's $debian_13_glibc"
dynamic=$(readelf -d "$binary")
runpath=$(sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p' <<<"$dynamic")
[[ $runpath != */home/* && $runpath != */Users/* ]] \
  || fail "$binary looks for libraries in a home directory ($runpath): build with make linux"

if $in_debian; then
  name=crashcart-release-smoke-$$
  data=/data
  program=/crashcart
  listen=0.0.0.0:9003
  docker run -d --rm --name "$name" -p 127.0.0.1::9003 -v "$binary":/crashcart:ro debian:trixie sleep 600 >/dev/null
  trap 'docker rm -f "$name" >/dev/null' EXIT
  docker exec "$name" sh -c "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    ${run_packages% } >/dev/null && mkdir /data && chown 65534:65534 /data"
  box() { docker exec -u 65534:65534 "$name" sh -c "$1"; }
else
  data=$(mktemp -d)
  program=$binary
  listen=127.0.0.1:0
  trap 'box "kill \$(cat $data/pid 2>/dev/null) 2>/dev/null" || true; rm -rf "$data"' EXIT
  box() { sh -c "$1"; }
fi
settings="DATABASE_PATH=$data/crashcart.db PUBLIC_URL=https://crashcart.example LISTEN_ADDR=$listen"
settings+=" TELEGRAM_BOT_TOKEN=1:release-smoke TELEGRAM_CHAT_IDS=1 TELEGRAM_API_URL=http://127.0.0.1:9"

said=$(box "$program version")
[[ $said == "crashcart $version" ]] || fail "\`crashcart version\` says '$said', not 'crashcart $version'"

made=$(box "$settings $program init" 2>&1) || fail "init did not make the database: $made"
box "umask 027; $settings $program serve > $data/journal 2> $data/stderr & echo \$! > $data/pid; wait \$!; echo \$? > $data/exit" &
for _ in $(seq 100); do
  box "grep -q 'serve: listening' $data/journal" 2>/dev/null && break
  sleep 0.1
done
box "grep -q 'serve: listening' $data/journal" || fail "serve did not listen: $(box "cat $data/stderr $data/journal" | tail -5)"
box "grep -q '\"version\":\"$version\"' $data/journal" || fail "serve: listening does not say version $version"
if $in_debian; then
  mapping=$(docker port "$name" 9003)
  port=${mapping##*:}
else
  port=$(box "cat $data/journal" | sed -n 's/.*"msg":"serve: listening".*"port":\([0-9]*\).*/\1/p' | head -1)
fi
url=http://127.0.0.1:$port
mode=$(box "stat -c %a $data/crashcart.db")
[[ $mode == 640 ]] || fail "the database is mode $mode, not 640"

key=$(box "$settings $program project create android" | sed -n 's/^created android, ingest key //p')
[[ -n $key ]] || fail "project create printed no ingest key"
batch='{"batchID":"'$(cat /proc/sys/kernel/random/uuid)'","launch":{"installID":"dec0de00-0000-4000-8000-000000000001","version":"deploy-check","build":"'$version'","environment":"deploy-check","osVersion":"0","deviceModel":"curl","platform":"android","iosAppBinaries":[]},"launchStart":false,"logs":[],"metricKitDiagnostics":[],"androidExits":[{"reason":10,"status":0,"importance":100,"pssKB":0,"rssKB":0,"at":'$(date +%s%3N)',"processName":"deploy-check","pid":1}]}'
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
got=$(status -X POST "$url/v1/SendBatch" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' -d "$batch")
[[ $got == 200 ]] || fail "the deploy-check batch was answered $got, not 200"
got=$(status -X POST "$url/v1/batches" -H 'Content-Type: application/json' -d '{}')
[[ $got == 400 ]] || fail "a batch sent to /v1/batches, as an SDK before SendBatch sends, was answered $got, not 400"
health=$(curl -fsS "$url/health") || fail "/health did not answer"
[[ $health == ok,* ]] || fail "/health says '$health'"
token=$(box "$settings $program token create release-smoke" | sed -n 's/^token release-smoke (agent): //p')
[[ -n $token ]] || fail "token create printed no token"
got=$(status "$url/api/v1/attention" -H "Authorization: Bearer $token")
[[ $got == 200 ]] || fail "the attention tool was answered $got, not 200"
box "grep -q '\"msg\":\"ingest: stored\".*\"reports\":1' $data/journal" || fail "the journal has no ingest: stored line with the batch's report"

box "kill -TERM \$(cat $data/pid)"
for _ in $(seq 100); do
  box "test -e $data/exit" && break
  sleep 0.1
done
ended=$(box "cat $data/exit") || fail "serve did not end within 10 s of SIGTERM"
[[ $ended == 0 ]] || fail "serve ended with $ended after SIGTERM, not 0: $(box "tail -3 $data/stderr")"
errors=$(box "grep '\"level\":\"error\"' $data/journal" | grep -v '"msg":"telegram: getMe failed"' || true)
[[ -z $errors ]] || fail "the journal has an error line: $(head -3 <<<"$errors")"
echo "release-smoke: $binary ($version) made its database with init, started$($in_debian && echo ' in bare debian:trixie'), stored a batch, answered /health and the attention tool, and stopped clean"
