#!/usr/bin/env bash
# Play promo video for one or more languages: record the walk, draw the
# layers with that language's lines (promo_lines.json), cut the video.
#
#   tool/store_shots/promo_video.sh [lang…]   (default: every language in promo_lines.json)
#   → build/store-shots/video/<lang>/xchat-promo-<lang>.mp4
#
# Needs the store screenshot build on the screenshot emulator, as capture.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
LINES=tool/store_shots/promo_lines.json
ICON=android/app/src/main/res/ic_launcher.png

langs=("$@")
if [ ${#langs[@]} = 0 ]; then
  while IFS= read -r l; do langs+=("$l"); done < <(python3 -c "import json; print('\n'.join(k for k in json.load(open('$LINES')) if not k.startswith('_')))")
fi

line() { python3 -c "import json,sys; print(json.load(open('$LINES'))[sys.argv[1]][sys.argv[2]][int(sys.argv[3])])" "$1" "$2" "$3"; }

for lang in "${langs[@]}"; do
  echo "== $lang"
  t0=$SECONDS
  tool/store_shots/record_promo.sh "$lang" >/dev/null
  swift tool/store_shots/promo_frames.swift "$lang" "build/store-shots/video/$lang/layers" "$ICON" \
    "$(line "$lang" open 0)" "$(line "$lang" open 1)" "$(line "$lang" end 0)" "$(line "$lang" end 1)" >/dev/null
  tool/store_shots/make_promo.sh "$lang"
  echo "   $((SECONDS - t0)) s"
done
