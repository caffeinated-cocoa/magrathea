#!/bin/zsh
# Checks the iPhone app, as Tools/smoke.sh does the Mac's: makes a simulator and a made-up photo library if
# they're not there yet, builds, uses the app with the UI test in PhoneTests, and saves pictures of it.
#
#     zsh Tools/phone.sh                  everything
#     zsh Tools/phone.sh test1Home        just these tests
#
# Only ever touches its own simulator. Pictures and memory readings end up in .build/phone/shots.
set -eu
cd "${0:A:h}/.."
work="$PWD/.build/phone"
shots="$work/shots"
name="Magrathea iPhone"
app=com.caffeinatedcocoa.Magrathea2
mkdir -p "$shots"

sim=$(xcrun simctl list devices | sed -n "s/^ *$name (\([0-9A-F-]*\)) (.*/\1/p" | head -1)
if [[ -z "$sim" ]]; then sim=$(xcrun simctl create "$name" "iPhone 18 Pro"); fi
echo "$sim" > "$work/simulator"

# The photos are only added once, unless the script that makes them has changed.
library=$(md5 -q Tools/phone-photos.swift)
marker="$HOME/Library/Developer/CoreSimulator/Devices/$sim/data/magrathea-photos"
if [[ "$(cat "$marker" 2>/dev/null)" != "$library" ]]; then
    echo "Making photos…"
    rm -rf "$work/photos"
    swift -O Tools/phone-photos.swift "$work/photos"
    xcrun simctl shutdown "$sim" 2>/dev/null || true
    xcrun simctl erase "$sim"
    xcrun simctl boot "$sim"
    xcrun simctl bootstatus "$sim" > /dev/null
    echo "Adding them to the simulator, which takes a couple of minutes…"
    xcrun simctl addmedia "$sim" "$work"/photos/*
    echo "$library" > "$marker"
fi
xcrun simctl boot "$sim" 2>/dev/null || true
xcrun simctl bootstatus "$sim" > /dev/null
# Or the keyboard explains itself in the middle of a picture.
xcrun simctl spawn "$sim" defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool true
# The same time in every picture.
xcrun simctl status_bar "$sim" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 2>/dev/null || true

build=(-project Magrathea.xcodeproj -scheme "Magrathea iPhone" -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$work/DerivedData")
echo "Building…"
if ! xcodebuild $build build-for-testing > "$work/build.log" 2>&1; then
    grep -E "error:" "$work/build.log" | sort -u | head -30
    exit 1
fi
# A clean start: nothing saved from last time.
xcrun simctl uninstall "$sim" $app 2>/dev/null || true
xcrun simctl install "$sim" "$work/DerivedData/Build/Products/Debug-iphonesimulator/Magrathea.app"
xcrun simctl privacy "$sim" grant photos $app

# A full run leaves only its own pictures.
(( $# )) || rm -f "$shots"/*.png(N)

# Takes the pictures the test can't, while a finger is down, and reads the app's memory.
rm -f "$shots/.ask" "$shots/memory.txt"
(
    while sleep 0.2; do
        [[ -f "$shots/.ask" ]] || continue
        request=$(cat "$shots/.ask")
        rm -f "$shots/.ask"
        case "$request" in
            frames\ *)
                # A short filmstrip, to check movement.
                for i in {1..6}; do xcrun simctl io "$sim" screenshot "$shots/${request#frames }-$i.png" > /dev/null 2>&1; done ;;
            picture\ *)
                parts=(${=request})
                sleep $parts[3]
                xcrun simctl io "$sim" screenshot "$shots/$parts[2].png" > /dev/null 2>&1 ;;
            warn)
                # As the Simulator's Debug menu does it.
                touch "$(xcrun simctl getenv "$sim" SIMULATOR_MEMORY_WARNINGS)" ;;
            memory\ *)
                pid=$(pgrep -f "Devices/$sim/.*/Magrathea.app/Magrathea" | head -1)
                [[ -n "$pid" ]] && echo "${request#memory }: $(footprint $pid 2>/dev/null | grep -E 'phys_footprint' | tr -s ' ' | tr '\n' ' ')" >> "$shots/memory.txt" ;;
        esac
    done
) &
watcher=$!
trap 'kill $watcher 2>/dev/null || true' EXIT

only=()
for test in "$@"; do
    [[ "$test" == */* ]] || test="PhoneTests/$test"
    only+=("-only-testing:Magrathea iPhone Tests/$test")
done
rm -rf "$work/result.xcresult"
echo "Testing…"
passed=0
TEST_RUNNER_SHOTS="$shots" xcodebuild $build $only -resultBundlePath "$work/result.xcresult" \
    -parallel-testing-enabled NO test-without-building > "$work/test.log" 2>&1 || passed=1
grep -E "Test Case .*(passed|failed)|: error:|Executed [0-9]+ test" "$work/test.log" | sed "s|$PWD/||" | sort -u
cat "$shots/memory.txt" 2>/dev/null || true
echo "Pictures are in $shots"
exit $passed
