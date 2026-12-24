#!/bin/bash
# Already available data only. No downloads, installers or device capture.
set -eu
umask 077
cd "$(dirname "$0")/../.."
d=.build/posture23
(cd "$d"; shasum -a 256 -c ../../Tests/Posture/assets.sha256)
model="$d/blazegaze.mlmodelc"
if [[ "${GAZELAB_PACKAGED_CHECK:-0}" == 1 ]]; then
    codesign --verify --strict GazeLab-2.14.app
    model="GazeLab-2.14.app/Contents/Resources/blazegaze.mlmodelc"
    for asset in model.mil coremldata.bin weights/weight.bin; do
        cmp "$d/blazegaze.mlmodelc/$asset" "$model/$asset"
    done
fi
bash Tests/Posture/build.sh
python3 -B Tests/Posture/eyediap.py --test
python3 -B Tests/Posture/photos.py 1 8 2
cat "$d/list1.txt" "$d/list8.txt" > "$d/explore.txt"
cp "$d/list2.txt" "$d/check.txt"
for batch in explore check; do
    "$d/replay" "$model" photos "$d/$batch.txt" > "$d/$batch.jsonl"
done
"$d/replay" "$model" video "$d/reference.mp4" > "$d/clip.jsonl"
bash Tests/Posture/score.sh
python3 -B Tests/Posture/check.py
