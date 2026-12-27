#!/bin/bash
# Unsigned by default. Local signing is explicit and never exports or uploads.
set -euo pipefail
if [[ $# != 1 && ( $# != 6 || ${2:-} != --candidate ) ]] || [[ -z "${1:-}" ]]; then
    echo "Usage: bash ios/verify-device.sh OUTPUT [--candidate TEAM APP_ID SHARE_ID BUILD]" >&2
    exit 1
fi
set +x
push_server=${XAUXAT_NTF_SERVER:-}
push_environment=${XAUXAT_PUSH_ENVIRONMENT:-}
share_group=${XAUXAT_SHARE_APP_GROUP:-}
service_id=${XAUXAT_NSE_ID:-}
call_relays_file=${XAUXAT_CALL_RELAYS_FILE:-}
support_contact=${XAUXAT_SUPPORT_CONTACT_B64:-}
unset XAUXAT_NTF_SERVER XAUXAT_PUSH_ENVIRONMENT XAUXAT_SHARE_APP_GROUP XAUXAT_NSE_ID XAUXAT_CALL_RELAYS_FILE XAUXAT_SUPPORT_CONTACT_B64
flags=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
if [[ $# == 6 ]]; then
    id='^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'
    if [[ ! $3 =~ ^[A-Z0-9]{10}$ || ! $4 =~ $id || ! $5 =~ $id ||
          $5 != "$4".* || $4 == pt.exsoria.xauxat.next.demo || ! $6 =~ ^[1-9][0-9]{0,3}$ ]]; then
        echo "Check the Apple team, registered bundle IDs and build number" >&2
        exit 1
    fi
    flags=("DEVELOPMENT_TEAM=$3" "XAU_APP_ID=$4" "XAU_SHARE_ID=$5" "CURRENT_PROJECT_VERSION=$6"
           CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES)
fi
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
cd "$(dirname "$0")"
archive="$out/XauXatNext.xcarchive"
root=$(cd .. && pwd -P)
if [[ -e "$archive" || -e "$out/DerivedData" || "$out" == "$root" || "$out" == "$root"/* ]]; then
    echo "Choose a new archive directory" >&2
    exit 1
fi
require_clean() {
    local changes
    changes=$(git status --porcelain --untracked-files=normal)
    if [[ -n "$changes" ]]; then
        echo "Use a clean checkout of the reviewed revision" >&2
        exit 1
    fi
    # Xcode's synchronized groups also copy files ignored by Git.
    changes=$(git ls-files --others --ignored --exclude-standard -- XauXatNext Share SharedShare NotificationService \
        ':(exclude)XauXatNext/XauAccess.json' ':(exclude)XauXatNext/XauOperators.json')
    if [[ -n "$changes" ]]; then
        echo "Unexpected ignored build inputs in app or extension" >&2
        exit 1
    fi
}
if [[ $# == 6 ]]; then
    revision=$(git rev-parse HEAD)
    require_clean
    for file in XauAccess.json XauOperators.json; do
        if [[ ! -s XauXatNext/$file || -L XauXatNext/$file ]]; then
            echo "Missing reviewed build inputs" >&2
            exit 1
        fi
    done
fi
XAUXAT_NTF_SERVER="$push_server" XAUXAT_PUSH_ENVIRONMENT="$push_environment" XAUXAT_SHARE_APP_GROUP="$share_group" XAUXAT_NSE_ID="$service_id" \
    XAUXAT_SUPPORT_CONTACT_B64="$support_contact" XAUXAT_CALL_RELAYS_FILE="$call_relays_file" python3 -B ../ci/prepare_ios_push.py "$archive" \
    xcodebuild -project XauXatNext.xcodeproj -scheme XauXatNext -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/DerivedData" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    -archivePath "$archive" "${flags[@]}" archive
unset push_server push_environment share_group service_id call_relays_file support_contact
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
face_id_usage=$(plutil -extract NSFaceIDUsageDescription raw -o - "$app/Info.plist")
test -n "$face_id_usage"
plutil -lint "$app/PrivacyInfo.xcprivacy"
test -s "$app/TorNotices.txt"
test -s "$app/RustNotices.txt"
test -s "$app/RustLibraryNotices.html"
cmp -s "$app/XauXatLicense.txt" ../LICENSE
xcrun lipo "$app/Frameworks/TorRuntime.framework/TorRuntime" -verify_arch arm64
xcrun otool -L "$app/XauXatNext" | grep -F 'TorRuntime.framework/TorRuntime'
if [[ $# == 6 || -e "$app/XauOperators.json" || -e "$app/XauAccess.json" ]]; then
    require_clean
    python3 -B ../ci/check_ios_access.py "$app" --commit "$(git rev-parse HEAD)"
    cmp -s XauXatNext/XauOperators.json "$app/XauOperators.json"
    cmp -s XauXatNext/XauAccess.json "$app/XauAccess.json"
else
    echo "No network configuration packaged. Offline validation only."
fi
if [[ $# == 6 ]]; then
    test "$(git rev-parse HEAD)" = "$revision"
    test "$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" = "$4"
    test "$(plutil -extract CFBundleIdentifier raw -o - "$share/Info.plist")" = "$5"
    test "$(plutil -extract CFBundleVersion raw -o - "$app/Info.plist")" = "$6"
    for item in "$share" "$app"; do
        codesign --verify --strict --deep "$item"
        codesign -dv --verbose=4 "$item" 2>&1 | grep -Fx "TeamIdentifier=$3"
    done
    echo "Local signed archive checked. Apple validation and distribution are separate."
else
    echo "Unsigned arm64 archive checked. No signing or distribution performed."
fi
