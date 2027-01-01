#!/bin/zsh
# Compile the editable SVG layers to a native macOS app icon catalog.
# Canvas.icns contains all classic icon sizes for systems without appearance support.
set -eu
out=${1:A}
cd "${0:A:h}"
mkdir -p "$out"
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcrun --find actool >/dev/null 2>&1 && [[ -x /Applications/Xcode.app/Contents/Developer/usr/bin/actool ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if [[ ! -d Canvas.icon ]] || ! xcrun --find actool >/dev/null 2>&1; then
    [[ -s "$out/Canvas.icns" ]] || cp Canvas.icns "$out/"
    echo "Using Canvas.icns"
    exit 0
fi
key=$({ xcodebuild -version; shasum -a 256 Canvas.icon/icon.json Canvas.icon/Assets/*.svg "build-icon.sh"; } | shasum -a 256 | cut -d ' ' -f 1)
built="qa/iconDesign/compiled/$key"
if [[ ! -s "$built/Assets.car" || ! -s "$built/partial.plist" ]]; then
    mkdir -p "$built"
    xcrun actool Canvas.icon --compile "$built" --platform macosx --target-device mac \
        --minimum-deployment-target 15.0 --app-icon Canvas \
        --output-partial-info-plist "$built/partial.plist" --output-format human-readable-text --warnings --errors
fi
[[ $(plutil -extract CFBundleIconName raw "$built/partial.plist") == Canvas ]]
cp "$built/Assets.car" "$out/"
