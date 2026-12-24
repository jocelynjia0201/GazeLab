#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/posture23
files=()
for f in Source/*.swift; do
    case "$f" in Source/main.swift|*Tests.swift) continue;; esac
    files+=("$f")
done
swiftc -D POSTURE_REPLAY -O -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path "${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}" "${files[@]}" Tests/Posture/*.swift -o .build/posture23/replay
