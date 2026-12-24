#!/bin/zsh
set -eu
cd "$(dirname "$0")"
d="$(mktemp -d)"
trap 'rm -f "$d/test"; rmdir "$d"' EXIT
swiftc -target arm64-apple-macosx15.0 -module-cache-path "${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}" -D SELFTEST *.swift -o "$d/test"
"$d/test"
