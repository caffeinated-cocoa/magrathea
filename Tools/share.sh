#!/bin/zsh
# Brings Build/Magrathea-Latest.zip up to date, to give to a friend with an Apple silicon Mac on macOS 26 or later. It isn't notarized,
# so they'll have to allow it in System Settings → Privacy & Security the first time.
# `zsh Tools/share.sh public` makes Build/Magrathea.zip instead, for a release on GitHub. Nobody's name is in its signature.
set -eu
cd "$(dirname "$0")/.."
# With a timestamp, the signature outlasts the certificate.
zip=Magrathea-Latest.zip sign=(--timestamp --sign "Apple Development")
case ${1:-} in
"") ;;
public) zip=Magrathea.zip sign=(--timestamp=none --sign -);;
*) echo "public, or nothing" >&2; exit 1;;
esac
xcodebuild -quiet -project Magrathea.xcodeproj -scheme Magrathea -configuration Release \
    -destination "platform=macOS,arch=arm64" -derivedDataPath .build/Xcode ONLY_ACTIVE_ARCH=YES build
rm -rf .build/Share; mkdir -p .build/Share Build
app=.build/Share/Magrathea.app rights=.build/Share/Magrathea.entitlements
ditto .build/Xcode/Build/Products/Release/Magrathea.app "$app"
# GRDB's license has to go wherever the app does.
{
    print "Magrathea\n"; cat LICENSE
    print "\n\nGRDB.swift (https://github.com/groue/GRDB.swift)\n"; cat .build/Xcode/SourcePackages/checkouts/GRDB.swift/LICENSE
    print "\n\nStreet maps and time zones\n"
    print "© OpenStreetMap contributors (https://www.openstreetmap.org/copyright), under the Open Database License"
    print "(https://opendatacommons.org/licenses/odbl/1-0/). Time zones are by way of timezone-boundary-builder."
} > "$app/Contents/Resources/Licenses.txt"
# Keep the sandbox and Photos access, but not the debugger's.
codesign -d --entitlements "$rights" --xml "$app"
if plutil -extract 'com\.apple\.security\.get-task-allow' raw "$rights" >/dev/null 2>&1; then
    plutil -remove 'com\.apple\.security\.get-task-allow' "$rights"
fi
for right in app-sandbox personal-information.photos-library network.client; do grep -q "com.apple.security.$right" "$rights"; done
# Signing over the last signature can leave parts of it behind, with the name in it.
codesign --remove-signature "$app"
# Debug symbols name folders on this Mac.
strip -S -x "$app/Contents/MacOS/Magrathea" 2>/dev/null
codesign --force --options runtime --entitlements "$rights" $sign "$app"
codesign --verify --deep --strict "$app"
if grep -rqa "$HOME" "$app"; then echo "This Mac's folders are still in the app"; exit 1; fi
if [[ ${1:-} == public ]]; then
    codesign -dvv "$app" 2>&1 | grep -qx "Signature=adhoc"
    if grep -rqa "$(id -F)" "$app"; then echo "Your name is still in the app"; exit 1; fi
fi
# The last one stays until this one's whole.
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" .build/Share/Magrathea.zip
mv -f .build/Share/Magrathea.zip Build/$zip
du -h Build/$zip
