#!/usr/bin/env bash
# Play promo video (1920x1080, ~29 s) from record_promo.sh's recording:
# opening photo → five real screens → end card, with motion and sound.
#
#   tool/store_shots/make_promo.sh [lang] → build/store-shots/video/<lang>/xchat-promo-<lang>.mp4
#
# Motion: the phone slides in and floats, each headline line slides up and
# fades in one after the other, screens push sideways into each other, the
# end card's icon and text come in in turn. Sound: promo_audio.py's original
# music plus a soft tick per headline and an end chime.
# Layers come from promo_frames.swift (run it first). Each screen's cut starts
# a little after its mark in marks.txt, once its pictures have loaded.
#
# promo_video.sh runs all three steps per language with the lines in
# promo_lines.json. By hand, the English video (youtu.be/GkL-G7qL5xA) is:
#   tool/store_shots/record_promo.sh en
#   swift tool/store_shots/promo_frames.swift en build/store-shots/video/en/layers \
#     android/app/src/main/res/ic_launcher.png "Private chat" "for the people you trust." \
#     "Private chat & calls. No phone number." "Get it on Google Play"
#   tool/store_shots/make_promo.sh en
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
LANG_CODE="${1:-en}"
V="build/store-shots/video/$LANG_CODE"
L="$V/layers"
OPENING_PHOTO="${OPENING_PHOTO:-$HOME/Documents/xchat-store-art/feature/feature_A.png}"
FPS=30
XF=0.5   # transition length
RTL=0
case "$LANG_CODE" in ar|fa|he|iw|ur) RTL=1 ;; esac
if [ "$RTL" = 1 ]; then PHONE_X=150; SIGN=-1; PUSH=slideright; FLIP="hflip,"   # text sits on the right: mirror the photo
else PHONE_X=1338; SIGN=1; PUSH=slideleft; FLIP=""; fi

mark() { awk -v s="$1" '$1 == s {print $2}' "$V/marks.txt"; }
calc() { python3 -c "print(round($1, 3))"; }

# screen, headline key, seconds after the mark to start, length
SEGMENTS=(
  "private private -1.6 7.0"
  "group group -1.4 6.0"
  "delete delete -0.4 3.6"
  "call calls -0.7 4.6"
  "invite invite -1.5 3.6"
)
OPEN_LEN=3.4
END_LEN=3.8

enc=(-c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -r $FPS)
ease_in() { echo "$2*pow(max(0\,1-(t-$1)/0.5)\,2)"; }   # slide offset that settles to 0

# screenrecord writes a frame only when the screen changes, so a screen that
# holds still has no frames to cut. Make it a steady frame rate first.
ffmpeg -v error -y -i "$V/raw.mp4" -vf "fps=$FPS" -c:v libx264 -preset fast -crf 14 -pix_fmt yuv420p "$V/raw_cfr.mp4"

parts=(); lens=()

# Opening: photo cropped to 16:9 and slowly zooming; shade, then each line.
ffmpeg -v error -y -loop 1 -t $OPEN_LEN -i "$OPENING_PHOTO" -loop 1 -t $OPEN_LEN -i "$L/opening_shade.png" \
  -loop 1 -t $OPEN_LEN -i "$L/opening_1.png" -loop 1 -t $OPEN_LEN -i "$L/opening_2.png" -filter_complex "
  [0:v]${FLIP}crop=iw:iw*9/16:0:(ih-iw*9/16)/3,scale=3840:2160,zoompan=z='min(zoom+0.0007\,1.08)':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=$((FPS * 4)):s=1920x1080:fps=$FPS[ph];
  [1:v]format=rgba,fade=t=in:st=0.1:d=0.6:alpha=1[sh];
  [2:v]format=rgba,fade=t=in:st=0.5:d=0.5:alpha=1[l1];
  [3:v]format=rgba,fade=t=in:st=0.9:d=0.5:alpha=1[l2];
  [ph][sh]overlay=0:0[a];
  [a][l1]overlay=x=0:y='$(ease_in 0.5 40)':eval=frame[b];
  [b][l2]overlay=x=0:y='$(ease_in 0.9 40)':eval=frame,fade=t=in:st=0:d=0.5" \
  -t $OPEN_LEN "${enc[@]}" "$V/part0.mp4"
parts+=("$V/part0.mp4"); lens+=($OPEN_LEN)

i=1
for seg in "${SEGMENTS[@]}"; do
  read -r screen key offset len <<<"$seg"
  start=$(calc "$(mark "$screen") + $offset")
  ffmpeg -v error -y -ss "$start" -t "$len" -i "$V/raw_cfr.mp4" -loop 1 -t "$len" -i "$L/bg.png" \
    -loop 1 -t "$len" -i "$L/mask.png" -loop 1 -t "$len" -i "$L/cap_${key}_1.png" -loop 1 -t "$len" -i "$L/cap_${key}_2.png" \
    -filter_complex "
    [0:v]fps=$FPS,scale=432:960,format=rgba[ph];
    [2:v]format=gray,scale=432:960[m];
    [ph][m]alphamerge,fade=t=in:st=0:d=0.35:alpha=1[phm];
    [1:v][phm]overlay=x='$PHONE_X+$SIGN*300*pow(max(0\,1-t/0.65)\,2)':y='60+7*sin(2*PI*t/3.2)':eval=frame[a];
    [3:v]format=rgba,fade=t=in:st=0.2:d=0.45:alpha=1[l1];
    [4:v]format=rgba,fade=t=in:st=0.45:d=0.45:alpha=1[l2];
    [a][l1]overlay=x=0:y='$(ease_in 0.2 44)':eval=frame[b];
    [b][l2]overlay=x=0:y='$(ease_in 0.45 44)':eval=frame" \
    -t "$len" "${enc[@]}" "$V/part$i.mp4"
  parts+=("$V/part$i.mp4"); lens+=("$len")
  i=$((i + 1))
done

# End card: glow, icon drops in, then the text rises; fades out at the end.
ffmpeg -v error -y -loop 1 -t $END_LEN -i "$L/end_bg.png" -loop 1 -t $END_LEN -i "$L/end_icon.png" \
  -loop 1 -t $END_LEN -i "$L/end_text.png" -filter_complex "
  [1:v]format=rgba,fade=t=in:st=0.1:d=0.4:alpha=1[ic];
  [2:v]format=rgba,fade=t=in:st=0.55:d=0.5:alpha=1[tx];
  [0:v][ic]overlay=x=0:y='-$(ease_in 0.1 50)':eval=frame[a];
  [a][tx]overlay=x=0:y='$(ease_in 0.55 36)':eval=frame,fade=t=out:st=$(calc "$END_LEN - 0.6"):d=0.6" \
  -t $END_LEN "${enc[@]}" "$V/part$i.mp4"
parts+=("$V/part$i.mp4"); lens+=($END_LEN)

# Transitions: sideways pushes between the opening and the screens,
# a plain fade into the end card. Collect the times for the sound.
inputs=(); filter=""; prev="0:v"; offset=0; transitions=(); ticks=()
for p in "${parts[@]}"; do inputs+=(-i "$p"); done
offset=$(calc "${lens[0]} - $XF")
last=$(( ${#parts[@]} - 1 ))
for idx in $(seq 1 $last); do
  kind=$PUSH; [ "$idx" = "$last" ] && kind=fade
  filter+="[$prev][$idx:v]xfade=transition=$kind:duration=$XF:offset=$offset[x$idx];"
  prev="x$idx"
  transitions+=("$(calc "$offset + $XF / 2")")
  [ "$idx" != "$last" ] && ticks+=("$(calc "$offset + 0.2")")
  chime=$offset
  offset=$(calc "$offset + ${lens[$idx]} - $XF")
done
total=$(calc "$offset + $XF")
ticks=("0.5" "${ticks[@]}")

# No whoosh on the transitions (WHOOSH=1 brings it back): music, ticks, chime.
whooshes=""; [ "${WHOOSH:-0}" = 1 ] && whooshes="$(IFS=,; echo "${transitions[*]}")"
python3 tool/store_shots/promo_audio.py "$V/music.wav" "$V/sfx.wav" "$total" \
  "$whooshes" "$(IFS=,; echo "${ticks[*]}")" "$(calc "$chime + 0.15")"

ffmpeg -v error -y "${inputs[@]}" -i "$V/music.wav" -i "$V/sfx.wav" -filter_complex "
  ${filter%;};
  [$((last + 1)):a]aecho=0.8:0.6:70|140:0.22|0.12,lowpass=f=9500,afade=t=in:st=0:d=0.6,afade=t=out:st=$(calc "$total - 1.4"):d=1.4[mu];
  [$((last + 2)):a]highpass=f=120[fx];
  [mu][fx]amix=inputs=2:weights='1 0.8':normalize=0,aformat=channel_layouts=stereo,loudnorm=I=-16:TP=-1.5:LRA=11[au]" \
  -map "[$prev]" -map "[au]" -t "$total" "${enc[@]}" -c:a aac -b:a 160k -ar 48000 -movflags +faststart \
  "$V/xchat-promo-$LANG_CODE.mp4"
rm -f "$V"/part*.mp4
echo "$V/xchat-promo-$LANG_CODE.mp4 ($total s)"
