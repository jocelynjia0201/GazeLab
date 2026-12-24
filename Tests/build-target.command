#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
id="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')"
[[ -n "$id" && "$id" != *$'\n'* ]] || exit 77
p=GazeLab-Target.app/Contents
mkdir -p "$p/MacOS"
cat > "$p/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>GazeLab-Target</string>
<key>CFBundleIdentifier</key><string>local.gazelab.testcontrols</string>
<key>CFBundleName</key><string>GazeLab-Target</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -target arm64-apple-macosx15.0 -parse-as-library -module-cache-path "$TMPDIR/GazeLabModuleCache" Tests/ControlFixture.swift -o "$p/MacOS/GazeLab-Target"
codesign --force --timestamp=none --sign "$id" GazeLab-Target.app
codesign --verify --strict GazeLab-Target.app
