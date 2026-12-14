#!/usr/bin/env bash
# One command for the razorpay_flutter_customui E2Es:   bash e2e/run_all.sh [AVD_NAME]   (default Pixel_9)
# Needs the otp-assist repo checked out next to this one (or OTP_ASSIST_REPO=<path>).
set -u
AVD="${1:-Pixel_9}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
find_dev() {
  for d in $(adb devices | awk 'NR>1 && $2=="device"{print $1}'); do
    [ "$(adb -s "$d" emu avd name 2>/dev/null | head -1 | tr -d '\r')" = "$AVD" ] && { echo "$d"; return; }
  done
}
DEV="$(find_dev)"
if [ -z "$DEV" ]; then
  echo "Starting emulator $AVD ..."; flutter emulators --launch "$AVD" >/dev/null 2>&1
  for _ in $(seq 1 90); do DEV="$(find_dev)"; [ -n "$DEV" ] && break; sleep 2; done
fi
[ -z "$DEV" ] && { echo "Could not find or start emulator $AVD"; exit 1; }
adb -s "$DEV" wait-for-device
until [ "$(adb -s "$DEV" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; do sleep 2; done
echo "Using $AVD = $DEV"
(cd "$ROOT/e2e/host_app" && flutter pub get >/dev/null)
python3 "$ROOT/e2e/customui_e2e.py" -d "$DEV"
