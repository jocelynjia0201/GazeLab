#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=.build/posture23
cat "$d/explore.jsonl" "$d/check.jsonl" > "$d/photos.jsonl"
"$d/replay" score "$d/photos.jsonl" photos > "$d/photos.csv"
"$d/replay" score "$d/clip.jsonl" "$d/targets.json" > "$d/clip.csv"
python3 Tests/Posture/report.py "$d/photos.csv" "$d/clip.csv" > "$d/summary.csv"
python3 -B Tests/Posture/pairs.py "$d/photos.csv" > "$d/pairs.csv"
"$d/replay" score "$d/photos.jsonl" routes > "$d/routes.csv"
python3 Tests/Posture/align.py
"$d/replay" score "$d/aligned.jsonl" routes > "$d/aligned.csv"
python3 -B Tests/Posture/repeat.py > "$d/repeat.csv"
python3 -B Tests/Posture/safety.py > "$d/safety.csv"
python3 -B Tests/Posture/large.py > "$d/large.csv"
python3 -B Tests/Posture/point.py > "$d/point.csv"
