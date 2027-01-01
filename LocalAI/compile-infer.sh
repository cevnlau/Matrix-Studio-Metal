#!/bin/zsh
set -euo pipefail
dest="${1:A}"
cd "${0:A:h}"
fw="$PWD/Vendor/llama.framework"
if ! test -e "$fw/llama"; then ditto -x -k Vendor/mac.zip Vendor; fi
test -e "$fw/llama"
mkdir -p "$dest/MacOS" "$dest/Frameworks" "$dest/Resources/LocalAI"
ditto "$fw" "$dest/Frameworks/llama.framework"
codesign -fs - "$dest/Frameworks/llama.framework"
cp Vendor/LICENSE.llama "$dest/Resources/LocalAI/"
clang++ -arch arm64 -mmacosx-version-min=15.0 -std=c++17 -Wno-deprecated-declarations -O2 -I"$fw/Headers" -F"$PWD/Vendor" -framework llama -Wl,-rpath,@executable_path/../Frameworks Inference.cpp -o "$dest/MacOS/msm-infer"
codesign -fs - "$dest/MacOS/msm-infer"
clang++ -arch arm64 -mmacosx-version-min=15.0 -std=c++17 -Wno-deprecated-declarations -fobjc-arc -O2 -I"$fw/Headers" -F"$PWD/Vendor" -framework Foundation -framework Accelerate -framework llama -Wl,-rpath,@executable_path/../Frameworks ModelView.mm -o "$dest/MacOS/msm-model"
codesign -fs - "$dest/MacOS/msm-model"
