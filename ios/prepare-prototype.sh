#!/bin/bash
# Manual local archive. Never signs in CI or uploads to Apple.
set -euo pipefail
if [[ $# != 4 || $1 != --confirm-reviewed || ! $2 =~ ^[0-9a-f]{40}$ ||
      ! $3 =~ ^[1-9][0-9]{0,3}$ || -z $4 || -n ${CI:-} ]]; then
    echo "Usage on a Mac: bash ios/prepare-prototype.sh --confirm-reviewed SHA BUILD NEW_OUTPUT_DIR" >&2
    exit 1
fi
: "${TEAM_ID:?}" "${APP_ID:?}" "${SHARE_ID:?}"
# Keep optional signing inputs out of the tools fetching public presets and
# the unrelated Xcode settings probe. Validate before creating outputs.
set +x
push_server=${XAUXAT_NTF_SERVER:-}
push_environment=${XAUXAT_PUSH_ENVIRONMENT:-}
share_group=${XAUXAT_SHARE_APP_GROUP:-}
service_id=${XAUXAT_NSE_ID:-}
call_relays_file=${XAUXAT_CALL_RELAYS_FILE:-}
support_contact=${XAUXAT_SUPPORT_CONTACT_B64:-}
unset XAUXAT_NTF_SERVER XAUXAT_PUSH_ENVIRONMENT XAUXAT_SHARE_APP_GROUP XAUXAT_NSE_ID XAUXAT_CALL_RELAYS_FILE XAUXAT_SUPPORT_CONTACT_B64
if [[ -e "$4" || -L "$4" ]]; then
    echo "Choose a new directory outside the checkout" >&2
    exit 1
fi
parent=$(cd -- "$(dirname -- "$4")" && pwd -P)
leaf=$(basename -- "$4")
out="$parent/$leaf"
cd "$(dirname "$0")/.."
root=$(pwd -P)
XAUXAT_NTF_SERVER="$push_server" XAUXAT_PUSH_ENVIRONMENT="$push_environment" XAUXAT_SHARE_APP_GROUP="$share_group" XAUXAT_NSE_ID="$service_id" \
    XAUXAT_SUPPORT_CONTACT_B64="$support_contact" XAUXAT_CALL_RELAYS_FILE="$call_relays_file" APP_ID="$APP_ID" SHARE_ID="$SHARE_ID" python3 -B ci/prepare_ios_push.py --check
if [[ "$out" == "$root"/* || "$(git rev-parse HEAD)" != "$2" ]]; then
    echo "Check the output directory and revision" >&2
    exit 1
fi
umask 077
mkdir "$out"
ref=3d1abbbb916dc742f3fec82fe2901d813be73a40
mq=efaad8e73436d60f5052f07dda6b71151ad5039b
curl -fsS "https://raw.githubusercontent.com/simplex-chat/simplex-chat/$ref/src/Simplex/Chat/Operators/Presets.hs" -o "$out/Presets.hs"
curl -fsS "https://raw.githubusercontent.com/simplex-chat/simplexmq/$mq/src/Simplex/FileTransfer/Client/Presets.hs" -o "$out/Files.hs"
python3 -B ci/simplex_presets.py "$out/Presets.hs" "$out/operators.json" --release-order --xftp-source "$out/Files.hs"
python3 -B ci/prepare_ios_access.py --commit "$2" --operators "$out/operators.json" --build "$3" --confirm-reviewed
XAUXAT_NTF_SERVER="$push_server" XAUXAT_PUSH_ENVIRONMENT="$push_environment" XAUXAT_SHARE_APP_GROUP="$share_group" XAUXAT_NSE_ID="$service_id" \
    XAUXAT_SUPPORT_CONTACT_B64="$support_contact" XAUXAT_CALL_RELAYS_FILE="$call_relays_file" bash ios/verify-device.sh "$out" --candidate "$TEAM_ID" "$APP_ID" "$SHARE_ID" "$3"
printf 'Validated local archive at %s/XauXatNext.xcarchive\n' "$out"
