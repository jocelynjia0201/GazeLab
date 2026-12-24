#!/bin/zsh
# Build a local synthetic movie, never capture the display.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -D RING_PREVIEW -O -target arm64-apple-macosx15.0 -module-cache-path "${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}" \
    Source/FollowRing.swift Source/LiquidRing.swift Source/LiquidRingTests.swift Tests/RingPreview.swift -o .build/ring-preview
.build/ring-preview | ffmpeg -nostdin -loglevel error -y -f rawvideo -pix_fmt rgba -s 1440x900 -r 60 -i - \
    -an -c:v libx264 -crf 16 -preset veryfast -pix_fmt yuv420p -movflags +faststart .build/GazeLab-2.15.mp4
