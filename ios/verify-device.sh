#!/bin/bash
# Unsigned device archive only. Never contacts App Store Connect or a relay.
set -euo pipefail
if [[ $# != 1 || -z "$1" ]]; then
    echo "Provide a new output directory outside the checkout" >&2
    exit 1
fi
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
cd "$(dirname "$0")"
archive="$out/XauXatNext.xcarchive"
if [[ -e "$archive" ]]; then
    echo "Choose a new archive directory" >&2
    exit 1
fi
xcodebuild -project XauXatNext.xcodeproj -scheme XauXatNext -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/DerivedData" \
    -archivePath "$archive" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO archive
app="$archive/Products/Applications/XauXatNext.app"
share="$app/PlugIns/Share.appex"
for item in "$app" "$share"; do
    test "$(plutil -extract CFBundleShortVersionString raw -o - "$item/Info.plist")" = 2.0
    test "$(plutil -extract CFBundleVersion raw -o - "$item/Info.plist")" = \
         "$(plutil -extract CFBundleVersion raw -o - "$app/Info.plist")"
    executable=$(plutil -extract CFBundleExecutable raw -o - "$item/Info.plist")
    xcrun lipo "$item/$executable" -verify_arch arm64
done
test -s "$app/PrivacyInfo.xcprivacy"
plutil -lint "$app/PrivacyInfo.xcprivacy"
test -s "$app/TorNotices.txt"
xcrun lipo "$app/Frameworks/TorRuntime.framework/TorRuntime" -verify_arch arm64
xcrun otool -L "$app/XauXatNext" | grep -F 'TorRuntime.framework/TorRuntime'
if [[ -e "$app/XauOperators.json" || -e "$app/XauAccess.json" ]]; then
    test -z "$(git status --porcelain --untracked-files=normal)"
    python3 ../ci/check_ios_access.py "$app" --commit "$(git rev-parse HEAD)"
else
    echo "No network configuration packaged. Offline validation only."
fi
echo "Unsigned arm64 archive checked. No signing or distribution performed."
