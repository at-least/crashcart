#!/usr/bin/env bash
# Starts (or reuses) vigil's emulator and prints its adb serial on stdout.
# Progress goes to stderr. Android is built and tested on Linux: a headless
# google_apis image of the host's own architecture, under KVM.
#
# The port is vigil's own, so another project's emulator on the machine is
# not taken for it; adb lists it as
# emulator-5580. Not `adb connect host:port`: AGP's connectedAndroidTest
# mishandles a network serial. -read-only: an unclean stop otherwise leaves
# *.avd/*.lock behind, and every later start dies with "Running multiple
# emulators with the same AVD".
set -euo pipefail

sdk="${ANDROID_HOME:-$HOME/Android/sdk}"
adb="$sdk/platform-tools/adb"
port=5580
serial="emulator-$port"
avd=vigil-api34
machine=$(uname -m)
case "$machine" in
  x86_64) abi=x86_64 ;;
  aarch64 | arm64) abi=arm64-v8a ;;
  *)
    echo "no Android system image for $machine" >&2; exit 1
    ;;
esac
image="system-images;android-34;google_apis;$abi"

if [[ ! -e /dev/kvm ]]; then
  echo "this machine has no /dev/kvm, which the emulator runs under: run this where KVM is, its processor's virtualization turned on in the firmware" >&2
  exit 1
fi
# GitHub's machine keeps KVM from the account the gate runs as
if [[ "${GITHUB_ACTIONS:-}" == true && ! -w /dev/kvm ]]; then
  echo "opening /dev/kvm to every account of this GitHub machine" >&2
  sudo chmod 0666 /dev/kvm
fi
if [[ ! -w /dev/kvm ]]; then
  account=$(id -un)
  echo "$account may not write /dev/kvm, which the emulator runs under: sudo usermod -aG kvm $account, then log in anew" >&2
  exit 1
fi
# an Android SDK may come without the emulator, as that of GitHub's machine does
[[ -x "$sdk/emulator/emulator" ]] || "$sdk/cmdline-tools/latest/bin/sdkmanager" emulator >&2
[[ -d "$sdk/system-images/android-34/google_apis/$abi" ]] ||
  "$sdk/cmdline-tools/latest/bin/sdkmanager" "$image" >&2
# one folder for both tools: without it avdmanager writes an AVD under XDG_CONFIG_HOME where that is set, as on GitHub's
# machine, and the emulator looks under HOME alone
export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
mkdir -p "$ANDROID_AVD_HOME"
"$sdk/emulator/emulator" -list-avds | grep -x "$avd" >/dev/null ||
  echo no | "$sdk/cmdline-tools/latest/bin/avdmanager" create avd -n "$avd" -k "$image" -d pixel_6 >&2

booted() {
  local completed
  # adb fails while no such device is there
  completed=$("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') || true
  [[ "$completed" == 1 ]]
}
if ! booted; then
  # a file of this run's: another run's emulator would write over a fixed path
  log=$(mktemp "${TMPDIR:-/tmp}/vigil-emulator.XXXXXX")
  echo "starting $avd as $serial (log: $log)" >&2
  nohup "$sdk/emulator/emulator" -avd "$avd" -read-only -port "$port" -no-window -no-audio \
    -no-boot-anim -no-snapshot -memory 3072 -cores 4 >"$log" 2>&1 &
  emu=$!
  for _ in $(seq 150); do
    kill -0 "$emu" 2>/dev/null || {
      tail -20 "$log" >&2
      echo "$avd exited during boot" >&2; exit 1
    }
    booted && break
    sleep 2
  done
  booted || {
    echo "$avd did not boot in 300 s (log: $log)" >&2; exit 1
  }
fi
# a booted emulator-5580 proves nothing: whatever else listens on the adb
# port (an SSH tunnel left on it) answers as one
running_avd="$("$adb" -s "$serial" emu avd name 2>/dev/null | head -1 | tr -d '\r')"
[[ "$running_avd" == "$avd" ]] || {
  echo "$serial is not $avd (it reports \"$running_avd\")" >&2; exit 1
}
# an AVD made for another architecture keeps its name: it is the wrong one
running_abi="$("$adb" -s "$serial" shell getprop ro.product.cpu.abi | tr -d '\r')"
[[ "$running_abi" == "$abi" ]] || {
  echo "$avd runs $running_abi, not this host's $abi: avdmanager delete avd -n $avd" >&2; exit 1
}
echo "$serial"
