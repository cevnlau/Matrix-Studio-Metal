#!/bin/zsh
set -euo pipefail
dest="${1:A}"
cd "${0:A:h}/.."
mkdir -p "$dest/MacOS" "$dest/Resources/LocalAI"
cp Flow.metal "$dest/Resources/"
cp LocalAI/Skills/*.txt "$dest/Resources/LocalAI/"
swiftc -module-cache-path cache -swift-version 5 -target arm64-apple-macos15.0 -j 6 ${SWIFT_FLAGS:--O} CLI/Corpus.swift .local/ArchiveMaterial.swift ${${(f)"$(ls *.swift)"}:#Main.swift} LocalAI/Numeric/*.swift -o "$dest/MacOS/msm-reconstruct"
codesign -fs - "$dest/MacOS/msm-reconstruct"
