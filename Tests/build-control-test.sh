#!/bin/zsh
set -eu
d=.build/integration
app=$d/ProbeTarget.app/Contents
mkdir -p "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ProbeTarget</string>
<key>CFBundleIdentifier</key><string>local.gazelab.testcontrols</string>
<key>CFBundleName</key><string>GazeFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -parse-as-library -module-cache-path "$TMPDIR/GazeLabModuleCache" Tests/ControlFixture.swift -o "$app/MacOS/ProbeTarget"
codesign --force --sign - "$d/ProbeTarget.app"
swiftc -target arm64-apple-macosx15.0 -module-cache-path "$TMPDIR/GazeLabModuleCache" -warnings-as-errors -D WINDOWTEST -D CONTROLTEST Source/*.swift Tests/ControlRun.swift -o "$d/control"
if [[ "${1:-}" == "--compile-only" ]]; then exit 0; fi
# Generate an offline fixture with silence before and after the short command.
say -v Tingting -r 155 -o "$d/phrase.aiff" '点这儿'
swiftc -module-cache-path "$TMPDIR/GazeLabModuleCache" Tests/PadSpeech.swift -o "$d/pad"
"$d/pad" "$d/phrase.aiff" "$d/phrase.caf"
