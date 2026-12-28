#!/bin/zsh
set -eu
cd "$(dirname "$0")"
# Keep the original demo intact. A test build must never replace a signed app.
app="${GAZELAB_OUTPUT:-../GazeLab-Local.app}"
identity="${GAZELAB_SIGN_IDENTITY:-Apple Development}"
trial="${GAZELAB_POSE_TRIAL:-0}"
version=2.14
build=28
minimal=0
if [[ "$app" == "../GazeLab-2.15.1.app" || "$app" == "../GazeLab-2.15.2.app" ||
      "$app" == "../GazeLab-2.15.3.app" || "$app" == "../GazeLab-2.15.4.app" ||
      "$app" == "../GazeLab-2.16.0.app" || "$app" == "../GazeLab-2.16.1.app" ||
      "$app" == "../GazeLab-2.16.2.app" || "$app" == "../GazeLab-2.16.3.app" ||
      "$app" == "../GazeLab-2.16.4.app" || "$app" == "../GazeLab-2.16.5.app" ]]; then
    minimal=1
fi
if [[ "$app" == "../GazeLab-2.14.1.app" || "$app" == "../GazeLab-2.15.app" || "$minimal" == 1 ]]; then
    trial=1
    version=2.14.1
    build=29
    if [[ "$app" == "../GazeLab-2.15.app" ]]; then
        version=2.15
        build=30
    elif [[ "$minimal" == 1 ]]; then
        version=2.15.1
        build=31
        if [[ "$app" == "../GazeLab-2.15.2.app" ]]; then
            version=2.15.2
            build=32
        elif [[ "$app" == "../GazeLab-2.15.3.app" ]]; then
            version=2.15.3
            build=33
        elif [[ "$app" == "../GazeLab-2.15.4.app" ]]; then
            version=2.15.4
            build=34
        elif [[ "$app" == "../GazeLab-2.16.0.app" ]]; then
            version=2.16.0
            build=35
        elif [[ "$app" == "../GazeLab-2.16.1.app" ]]; then
            version=2.16.1
            build=36
        elif [[ "$app" == "../GazeLab-2.16.2.app" ]]; then
            version=2.16.2
            build=37
        elif [[ "$app" == "../GazeLab-2.16.3.app" ]]; then
            version=2.16.3
            build=38
        elif [[ "$app" == "../GazeLab-2.16.4.app" ]]; then
            version=2.16.4
            build=39
        elif [[ "$app" == "../GazeLab-2.16.5.app" ]]; then
            version=2.16.5
            build=40
        fi
        if [[ "${GAZELAB_CHAT_CHECK:-0}" == "1" || "${GAZELAB_CONTROL_CHECK:-0}" == "1" || "${GAZELAB_DEVICE_CHECK:-0}" == "1" ]]; then
            echo "$version 极简追踪版不能与专项检查模式混合构建。" >&2
            exit 1
        fi
    fi
    if [[ "$identity" == "-" ]]; then
        echo '此独立版必须使用与 GazeLab-Local 相同的开发签名。' >&2
        exit 1
    fi
fi
if [[ "$trial" == 1 ]]; then
    if [[ "$app" != "../GazeLab-$version.app" || -e "$app" || -L "$app" ]]; then
        echo "只允许新建独立的 GazeLab-$version.app。" >&2
        exit 1
    fi
    (cd ../.build/posture23 && grep '  blazegaze.mlmodelc/' ../../Tests/Posture/assets.sha256 | shasum -a 256 -c -)
fi
if [[ "$identity" == "-" && "$app" == "../GazeLab-Local.app" ]]; then
    echo '临时签名只能用于单独的测试副本。' >&2
    exit 1
fi
if [[ "$identity" == "Apple Development" ]]; then
    identities="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')"
    if [[ -z "$identities" || "$identities" == *$'\n'* ]]; then
        echo '当前环境无法确定唯一的本机开发签名。保留原应用，不改用临时签名。' >&2
        exit 1
    fi
    identity="$identities"
fi
d="$(mktemp -d)"
bundle="$d/GazeLab.app"
# Only remove the temporary bundle created by this invocation.
trap 'rm -rf "$d/certificates" "$bundle/Contents/Resources"; rm -f "$d/ExpectedTarget.swift" "$bundle/Contents/MacOS/GazeLab" "$bundle/Contents/Info.plist" "$bundle/Contents/_CodeSignature/CodeResources"; rmdir "$bundle/Contents/_CodeSignature" "$bundle/Contents/MacOS" "$bundle/Contents" "$bundle" "$d" 2>/dev/null || true' EXIT
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/Info.plist"
flags=()
if [[ "${GAZELAB_CHAT_CHECK:-0}" == "1" ]]; then
    flags=(-D WINDOWTEST -D CONTROLTEST -D CHATCHECK ../Tests/ControlRun.swift ../Tests/ChatCheck.swift)
elif [[ "${GAZELAB_CONTROL_CHECK:-0}" == "1" ]]; then
    fixture="../GazeLab-Target.app"
    codesign --verify --strict "$fixture"
    digest="$(shasum -a 256 "$fixture/Contents/MacOS/GazeLab-Target" | awk '{print $1}')"
    printf 'let expectedFixtureDigest = "%s"\n' "$digest" > "$d/ExpectedTarget.swift"
    flags=(-D WINDOWTEST -D CONTROLTEST -D SIGNEDCONTROLTEST ../Tests/ControlRun.swift "$d/ExpectedTarget.swift")
elif [[ "${GAZELAB_DEVICE_CHECK:-0}" == "1" ]]; then
    flags=(-D DEVICECHECK ../Tests/LiveInput.swift)
fi
if [[ "$trial" == 1 ]]; then
    flags+=(-D POSE_TRIAL)
    if [[ "$version" == "2.15" || "$minimal" == 1 ]]; then
        flags+=(-D LIQUID_RING)
    fi
    if [[ "$minimal" == 1 ]]; then
        flags+=(-D TRACKING_ONLY)
    fi
    if [[ "$version" == "2.15.3" || "$version" == "2.15.4" || "$version" == "2.16.0" || "$version" == "2.16.1" || "$version" == "2.16.2" || "$version" == "2.16.3" || "$version" == "2.16.4" || "$version" == "2.16.5" ]]; then
        flags+=(-D SOLID_RING)
    fi
    if [[ "$version" == "2.15.4" || "$version" == "2.16.0" || "$version" == "2.16.1" || "$version" == "2.16.2" || "$version" == "2.16.3" || "$version" == "2.16.4" || "$version" == "2.16.5" ]]; then
        flags+=(-D EDGE_RING)
    fi
    if [[ "$version" == "2.16.4" || "$version" == "2.16.5" ]]; then
        flags+=(-D STEADY_RING)
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $build" "$bundle/Contents/Info.plist"
    resources="$bundle/Contents/Resources"
    mkdir -p "$resources/blazegaze.mlmodelc/weights"
    for asset in model.mil coremldata.bin weights/weight.bin; do
        cp "../.build/posture23/blazegaze.mlmodelc/$asset" "$resources/blazegaze.mlmodelc/$asset"
    done
    cp ../Tests/Posture/WebEyeTrack-LICENSE.txt "$resources/"
    echo 'BlazeGaze · WebEyeTrack · https://github.com/RedForestAI/WebEyeTrack
MacGaze Core ML conversion · https://github.com/AACTools/MacGaze/releases/tag/v0.1.0-assets' > "$resources/Model.txt"
fi
swiftc "${flags[@]}" -target arm64-apple-macosx15.0 -module-cache-path "${SWIFTC_CACHE:-$TMPDIR/GazeLabModuleCache}" -O *.swift -o "$bundle/Contents/MacOS/GazeLab"
codesign --force --timestamp=none --sign "$identity" "$bundle"
codesign --verify --strict "$bundle"
reference="$app"
if [[ "$version" == "2.14.1" || "$version" == "2.15" || "$minimal" == 1 ]]; then
    reference="../GazeLab-Local.app"
    codesign --verify --strict "$reference"
fi
if [[ -d "$reference" ]]; then
    old="$(codesign -d -r- "$reference" 2>&1 | sed -n 's/^#* *designated => //p')"
    [[ -n "$old" ]] && codesign --verify --strict -R="$old" "$bundle" || {
        echo '签名身份不匹配，保留原应用。' >&2
        exit 1
    }
fi
if [[ "$minimal" == 1 ]]; then
    new="$(codesign -d -r- "$bundle" 2>&1 | sed -n 's/^#* *designated => //p')"
    [[ -n "$new" ]] && codesign --verify --strict -R="$new" "$reference" || {
        echo '本机版未通过独立版的签名核对，停止创建。' >&2
        exit 1
    }
    # The same team may have several development certificates.
    mkdir "$d/certificates"
    codesign -d --extract-certificates="$d/certificates/local" "$reference"
    codesign -d --extract-certificates="$d/certificates/trial" "$bundle"
    if ! codesign -dv --verbose=4 "$reference" 2>&1 | grep '^Authority=Apple Development:' >/dev/null ||
       ! cmp -s "$d/certificates/local0" "$d/certificates/trial0"; then
        echo '两个版本必须使用同一 Apple Development 开发签名。' >&2
        exit 1
    fi
fi
if [[ "$trial" == 1 ]]; then
    mkdir "$app"
fi
ditto "$bundle" "$app"
codesign --verify --strict "$app"
