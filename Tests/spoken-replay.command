#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
d="$(mktemp -d)"
trap 'rm -f "$d/phrase.aiff" "$d/phrase.caf" "$d/pad" "$d/replay"; rmdir "$d"' EXIT
cache="${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}"
swiftc -module-cache-path "$cache" Tests/PadSpeech.swift -o "$d/pad"
swiftc -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path "$cache" \
    Source/LocalCommandSpeech.swift Tests/SpokenReplay.swift -o "$d/replay"
for phrase in '帮我看下这个' '点这里'; do
    say -v Tingting -r 155 -o "$d/phrase.aiff" "$phrase"
    "$d/pad" "$d/phrase.aiff" "$d/phrase.caf"
    "$d/replay" "$d/phrase.caf"
done
if [[ "${1:-}" == "--window" ]]; then
    GAZELAB_SYNTHETIC_COMMAND="$d/phrase.caf" ./Source/window-test.command
fi
