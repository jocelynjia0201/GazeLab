#!/bin/zsh
# Run separately from the camera-free tests. Requires a logged-in GUI session.
set -eu
cd "$(dirname "$0")"
d="$(mktemp -d)"
trap 'rm -f "$d/window-test"; rmdir "$d"' EXIT
flags=()
if [[ ${1:-} == --tracking ]]; then
    flags=(-D TRACKING_ONLY -D TRACKING_TEST -D LIQUID_RING -D POSE_TRIAL)
fi
swiftc "${flags[@]}" -target arm64-apple-macosx15.0 -module-cache-path "${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}" -D WINDOWTEST -O -warnings-as-errors *.swift -o "$d/window-test"
"$d/window-test"
