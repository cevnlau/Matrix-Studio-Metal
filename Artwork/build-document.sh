#!/bin/zsh
set -euo pipefail
out=${1:A}
cd "${0:A:h}/.."
mkdir -p "$out" cache
work="$PWD/cache/msm-document-art"
mkdir -p "$work"
icons="$work/ProjectDocument.iconset"
mkdir -p "$icons"
swiftc -module-cache-path cache -swift-version 5 ProjectDocument.swift Artwork/RenderDocument.swift -o "$work/render"
"$work/render" "$icons"
iconutil -c icns "$icons" -o "$out/ProjectDocument.icns"
test -s "$out/ProjectDocument.icns"
