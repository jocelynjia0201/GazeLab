#!/bin/bash
set -eu
umask 077
cd "$(dirname "$0")/../.."
for n in 02 06 24;do
  for t in first last;do
    file=".build/posture25/P_$n/$t"
    ffmpeg -nostdin -v error -i "$file.webm" -an -c:v libx264 -crf 10 -preset veryfast -bf 0 -fps_mode passthrough -video_track_timescale 1000 -enc_time_base 1:1000 "$file.mp4"
    .build/posture23/replay GazeLab-2.14.app/Contents/Resources/blazegaze.mlmodelc video "$file.mp4" > "$file.jsonl"
    wc -l "$file.jsonl"
  done
done
