#!/bin/bash
# Turns the masters from scripts/demo/record-hero.sh into the landing page's
# hero media:
#
#   docs/assets/media/hero-<profile>.mp4          H.264 High, yuv420p, +faststart, no audio
#   docs/assets/media/hero-<profile>.webm         VP9, yuv420p, no audio
#   docs/assets/media/hero-<profile>-poster.jpg   the first frame
#
# Usage: scripts/demo/encode-hero.sh [desktop] [mobile]      (default: both)
#
# The take is trimmed to its exact 8 s loop and rotated so the video opens
# on the open tray: [open … seam][seam … open]. The seam is the take's own
# start/end (identical frames) and the loop point is a cut inside one
# continuous recording, so both joins are invisible. Each video is encoded
# at the best quality that fits DEMO_MAX_BYTES and scored with VMAF against
# the lossless, already scaled reference.
set -euo pipefail
cd "$(dirname "$0")/../.."

IN="${DEMO_OUT:-build/demo}"
DEST="docs/assets/media"
FPS="${DEMO_FPS:-30}"
MAX_BYTES="${DEMO_MAX_BYTES:-1500000}"
if [ "$#" -gt 0 ]; then PROFILES=("$@"); else PROFILES=(desktop mobile); fi

command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || { echo "ffmpeg and ffprobe are required" >&2; exit 1; }
mkdir -p "$DEST"
FF=(ffmpeg -hide_banner -loglevel error -y)
size() { stat -f %z "$1"; }

vmaf() {   # vmaf <encoded> <reference>  → mean score, frames paired by index; n/a without libvmaf
  ffmpeg -hide_banner -nostats -i "$1" -i "$2" \
    -lavfi "[0:v]settb=1/${FPS},setpts=N[d];[1:v]settb=1/${FPS},setpts=N[r];[d][r]libvmaf=n_threads=8" -f null - 2>&1 \
    | sed -n 's/.*VMAF score: \([0-9.]*\).*/\1/p' | tail -1
}

REPORT="$IN/hero-report.txt"
: > "$REPORT"

for profile in "${PROFILES[@]}"; do
  json="$IN/hero-$profile.json"
  [ -f "$json" ] || { echo "Missing $json: run scripts/demo/record-hero.sh $profile first" >&2; exit 1; }
  # ok, master, t0, rotateAt, duration, output width and height.
  read -r OK MASTER T0 ROT DUR W H <<EOF
$(python3 - "$json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print(r.get("ok"), r.get("master", "-"), r.get("t0", 0), r.get("rotateAt", 0), r.get("duration", 0),
      int(r["output"]["w"]), int(r["output"]["h"]))
PY
)
EOF
  [ "$OK" = "True" ] && [ "$MASTER" != "-" ] || { echo "$json is not a clean recorded take" >&2; exit 1; }
  master="$IN/$MASTER"
  ref="$IN/hero-$profile-ref.mov"   # exact 1/FPS timestamps (Matroska would round them to ms)
  a_start=$(python3 -c "print($T0 + $ROT)")
  loop_end=$(python3 -c "print($T0 + $DUR)")

  echo "== $profile: trim, rotate at ${ROT}s, scale to ${W}x${H} @ ${FPS} fps" >&2
  "${FF[@]}" -i "$master" -filter_complex "\
[0:v]fps=${FPS},split[x][y];\
[x]trim=start=${a_start}:end=${loop_end},setpts=PTS-STARTPTS[a];\
[y]trim=start=${T0}:end=${a_start},setpts=PTS-STARTPTS[b];\
[a][b]concat=n=2:v=1:a=0,scale=${W}:${H}:flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p[v]" \
    -map "[v]" -an -c:v libx264 -preset medium -qp 0 \
    -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv "$ref"

  frames=$(ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$ref")
  want=$(python3 -c "print(round($DUR * $FPS))")
  [ "$frames" = "$want" ] || { echo "$profile: the loop has $frames frames, expected $want" >&2; exit 1; }

  mp4="$DEST/hero-$profile.mp4"
  webm="$DEST/hero-$profile.webm"
  poster="$DEST/hero-$profile-poster.jpg"
  COLOR=(-colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv)

  # H.264: the best quality that fits the budget. CRF 18 is the ceiling:
  # below it the files grow by half while VMAF stays flat on this content.
  for crf in 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32; do
    # High@4.2 with 4 reference frames: within reach of phone hardware decoders.
    "${FF[@]}" -i "$ref" -an -c:v libx264 -preset veryslow -crf "$crf" -profile:v high -level:v 4.2 -refs 4 \
      -pix_fmt yuv420p "${COLOR[@]}" -movflags +faststart "$mp4"
    [ "$(size "$mp4")" -le "$MAX_BYTES" ] && break
  done
  [ "$(size "$mp4")" -le "$MAX_BYTES" ] || { echo "$mp4 does not fit $MAX_BYTES bytes" >&2; exit 1; }
  mp4_crf=$crf

  # VP9, constant quality, two passes.
  pass="$IN/hero-$profile-vp9"
  for crf in 24 26 28 30 32 34 36 38 40 42 44; do
    VP9=(-an -c:v libvpx-vp9 -b:v 0 -crf "$crf" -deadline good -row-mt 1 -tile-columns 2 -g 240 -pix_fmt yuv420p "${COLOR[@]}")
    "${FF[@]}" -i "$ref" "${VP9[@]}" -cpu-used 4 -pass 1 -passlogfile "$pass" -f null /dev/null
    "${FF[@]}" -i "$ref" "${VP9[@]}" -cpu-used 1 -pass 2 -passlogfile "$pass" "$webm"
    [ "$(size "$webm")" -le "$MAX_BYTES" ] && break
  done
  [ "$(size "$webm")" -le "$MAX_BYTES" ] || { echo "$webm does not fit $MAX_BYTES bytes" >&2; exit 1; }
  webm_crf=$crf

  # The poster is the video's first frame, so playback starts without a jump.
  "${FF[@]}" -i "$ref" -frames:v 1 -q:v 3 -pix_fmt yuvj420p "$poster"

  for f in "$mp4" "$webm"; do
    info=$(ffprobe -v error -select_streams v:0 -count_frames \
      -show_entries stream=codec_name,width,height,pix_fmt,nb_read_frames:format=duration -of default=nw=1:nk=0 "$f" | tr '\n' ' ')
    audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$f" | wc -l | tr -d ' ')
    score=$(vmaf "$f" "$ref"); [ -n "$score" ] || score="n/a"
    case "$f" in *.mp4) crf=$mp4_crf ;; *) crf=$webm_crf ;; esac
    echo "$f  $(size "$f") bytes  crf=$crf  vmaf=$score  audio_streams=$audio  $info" | tee -a "$REPORT"
  done
  # +faststart: the moov atom comes before the media data.
  python3 - "$mp4" <<'PY' | tee -a "$REPORT"
import sys
d = open(sys.argv[1], "rb").read()
print("%s  faststart=%s" % (sys.argv[1], 0 <= d.find(b"moov") < d.find(b"mdat")))
PY
  dims=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$poster")
  echo "$poster  $(size "$poster") bytes  $dims" | tee -a "$REPORT"
done
echo "Report: $REPORT" >&2
