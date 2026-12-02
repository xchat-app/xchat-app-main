#!/usr/bin/env bash
# Screen recording of the store screenshot walk, for the Play promo video.
#
#   tool/store_shots/record_promo.sh [lang]   → build/store-shots/video/<lang>/raw.mp4 + marks.txt
#
# Same setup as capture.sh (store screenshot build already installed on the
# screenshot emulator, content and pictures pushed), but instead of a
# screenshot per screen it records the whole walk, lingers on each screen,
# scrolls the chats a little, and notes when each screen settled
# (marks.txt: "<screen> <seconds since recording started>"). make_promo.sh cuts
# the video from those marks.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
LANG_CODE="${1:-en}"
SERIAL="${SERIAL:-emulator-5558}"
ADB="${ADB:-$(command -v adb || echo /opt/homebrew/share/android-commandlinetools/platform-tools/adb)}"
ART_DIR="${ART_DIR:-$HOME/Documents/xchat-store-art}"
PKG=com.oxchat.lite
ACTIVITY=com.oxchat.nostr.MainActivity
DEVICE_DIR="/sdcard/Android/data/$PKG/files/store-shots"
OUT="build/store-shots/video/$LANG_CODE"
mkdir -p "$OUT"

adb() { "$ADB" -s "$SERIAL" "$@"; }
demo() { adb shell am broadcast -a com.android.systemui.demo -e command "$@" >/dev/null; }

# How long to stay on each screen once it has settled, and what to do there.
linger() {
  case "$1" in
    private) sleep 1.2; adb shell input swipe 540 900 540 1500 1800; sleep 1.0
             adb shell input swipe 540 1500 540 900 1500; sleep 1.5 ;;
    group)   sleep 1.0; adb shell input swipe 540 900 540 1400 1600; sleep 1.0
             adb shell input swipe 540 1400 540 900 1400; sleep 1.2 ;;
    delete)  sleep 3.5 ;;
    call)    sleep 4.5 ;;
    invite)  sleep 4.0 ;;
    *)       sleep 2 ;;
  esac
}

adb shell settings put global sysui_demo_allowed 1
adb shell settings put system time_12_24 12
demo enter
demo clock -e hhmm 0941
demo network -e wifi show -e level 4 -e fully true
demo network -e mobile show -e slot 0 -e level 4 -e datatype none -e activity none -e fully true
demo battery -e level 100 -e plugged false -e powersave false
demo notifications -e visible false
trap 'demo exit || true' EXIT

adb shell am force-stop "$PKG"
adb shell pm clear "$PKG" >/dev/null
adb shell rm -rf "$DEVICE_DIR" /sdcard/xchat_promo.mp4
adb shell am start -n "$PKG/$ACTIVITY" >/dev/null
until adb shell ls "$DEVICE_DIR" >/dev/null 2>&1; do sleep 0.5; done

# Pictures first, then the content that names them (as in capture.sh).
tmp="$(mktemp -d)"
for f in "$ART_DIR/$LANG_CODE"/*.png; do
  name="$(basename "${f%.*}")"; size=1600
  case "$name" in avatar_*) size=640 ;; esac
  sips -s format jpeg -s formatOptions 88 -Z "$size" "$f" --out "$tmp/$name.jpg" >/dev/null
done
adb shell mkdir -p "$DEVICE_DIR/art"
adb push "$tmp/." "$DEVICE_DIR/art/" >/dev/null
adb shell "chmod 644 $DEVICE_DIR/art/*"
rm -rf "$tmp"

# Start recording just before the app gets its content.
adb shell screenrecord --bit-rate 16000000 /sdcard/xchat_promo.mp4 &
rec=$!
start=$(python3 -c 'import time; print(time.time())')
sleep 1
adb push "tool/store_shots/content/$LANG_CODE.json" "$DEVICE_DIR/content.json.part" >/dev/null 2>&1
adb shell "chmod 644 $DEVICE_DIR/content.json.part && mv $DEVICE_DIR/content.json.part $DEVICE_DIR/content.json"

: >"$OUT/marks.txt"
while :; do
  listing="$(adb shell ls "$DEVICE_DIR" 2>/dev/null | tr -d '\r' || true)"
  marker="$(printf '%s\n' "$listing" | grep '^ready-' | head -n 1 || true)"
  if [ -n "$marker" ]; then
    screen="${marker#ready-}"
    t=$(python3 -c "import time; print(round(time.time() - $start, 2))")
    echo "$screen $t" | tee -a "$OUT/marks.txt"
    linger "$screen"
    adb shell rm "$DEVICE_DIR/$marker"
  elif printf '%s\n' "$listing" | grep -qx done; then
    break
  fi
  sleep 0.2
done
sleep 1
adb shell pkill -INT screenrecord || true
wait "$rec" 2>/dev/null || true
sleep 2
adb pull /sdcard/xchat_promo.mp4 "$OUT/raw.mp4" >/dev/null
adb shell am force-stop "$PKG"
echo "recorded $OUT/raw.mp4"
