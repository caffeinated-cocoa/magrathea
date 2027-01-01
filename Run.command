#!/bin/zsh
set -eu
cd "$(dirname "$0")"
# The app still works without the maps, but no streets light up.
[[ -n "$(print App/Cities/*.streets(N[1]))" ]] || zsh Tools/packs.sh get || echo "No street maps this time"
xcodebuild -quiet -project Magrathea.xcodeproj -scheme Magrathea -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/Xcode \
    ONLY_ACTIVE_ARCH=YES build
mkdir -p Build
rm -rf Build/Magrathea.app
ditto .build/Xcode/Build/Products/Release/Magrathea.app Build/Magrathea.app
open Build/Magrathea.app
