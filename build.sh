#!/bin/zsh
set -eu
cd "$(dirname "$0")"
out=${1:-./dist}
app="$out/Matrix Studio Metal Personal.app"
zsh prepare-local.sh
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" cache
swiftc -module-cache-path cache -swift-version 5 -target arm64-apple-macos15.0 -j 6 ${SWIFT_FLAGS:--O} *.swift .local/ArchiveMaterial.swift CLI/Corpus.swift -o "$app/Contents/MacOS/FlowLab"
swiftc -module-cache-path cache -swift-version 5 -target arm64-apple-macos15.0 -j 6 ${SWIFT_FLAGS:--O} LiveTransport.swift CLI/*.swift -o "$app/Contents/MacOS/msm"
codesign --force --sign - "$app/Contents/MacOS/msm"
cp Info.plist "$app/Contents/"
cp Docs/MSM-CLI.md "$app/Contents/Resources/MSM-CLI.txt"
cp Flow.metal "$app/Contents/Resources/"
# Only the reviewed JSON declarations ship. A new build must not pick up QA or user plug-ins.
mkdir -p "$app/Contents/Resources/Plugins"
for package in Plugins/*.msmplugin; do
    target="$app/Contents/Resources/Plugins/$(basename "$package")"
    mkdir -p "$target"
    cp "$package"/*.json "$target/"
done
cp Docs/art/Dark.png "$app/Contents/Resources/WelcomeDark.png"
mkdir -p "$app/Contents/Resources/Examples"
cp Examples/*.msm "$app/Contents/Resources/Examples/"
if [[ -e Canvas.icns ]]; then cp Canvas.icns "$app/Contents/Resources/"; fi
if [[ -e README.txt ]]; then cp README.txt "$app/Contents/Resources/使用说明.txt"; fi
./build-icon.sh "$app/Contents/Resources"
zsh Artwork/build-document.sh "$app/Contents/Resources"
zsh LocalAI/compile-infer.sh "$app/Contents"
zsh LocalAI/compile-tool.sh "$app/Contents"
mkdir -p "$app/Contents/Resources/Diffusion"
cp LocalAI/Diffusion/worker.py LocalAI/Diffusion/requirements.txt "$app/Contents/Resources/Diffusion/"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
