# Builds the Mac app and its test from the same sources, into .build/next, so they can be tested later.
set -e
cd "$(dirname "$0")/../.."
rm -rf .build/next-new; mkdir -p .build/next-new/Smoke
swift build 2>&1 | grep error: || true
cp -c App/{Cities,Landmarks}.json App/Cities/*.streets .build/next-new/Smoke/
swiftc -O -swift-version 5 -I .build/debug -I .build/checkouts/GRDB.swift/Sources/GRDBSQLite -L .build/debug -lMagratheaKit -lsqlite3 \
    $(ls App/*.swift | grep -vE "/(MagratheaApp|PhotoLibrary|Home|About)\.swift") Tools/FogCheck.swift Tools/Smoke.swift -o .build/next-new/Smoke/MagratheaSmoke 2>&1 | grep error: || true
test -x .build/next-new/Smoke/MagratheaSmoke
xcodebuild -quiet -project Magrathea.xcodeproj -scheme Magrathea -configuration Release -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/Xcode ONLY_ACTIVE_ARCH=YES build > .build/xcode.log 2>&1
A=.build/Xcode/Build/Products/Release/Magrathea.app
codesign --verify --deep --strict $A
test $(ls $A/Contents/Resources/*.streets | wc -l) -eq $(ls App/Cities/*.streets | wc -l)
ditto $A .build/next-new/Magrathea.app
rm -rf .build/next; mv .build/next-new .build/next
echo "ready: $(ls .build/next/Smoke/*.streets | wc -l | tr -d ' ') cities, $(du -sh .build/next/Magrathea.app | cut -f1)"
