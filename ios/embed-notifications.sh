#!/bin/bash
# The signed candidate tool builds the extension in a fresh private folder.
# Unsigned archives and simulators must not depend on a third Apple profile.
set -euo pipefail
[[ -n ${XAU_NSE_PRODUCT:-} ]] || exit 0
[[ $CONFIGURATION == Release && $PLATFORM_NAME == iphoneos && $CODE_SIGNING_ALLOWED == YES ]]
[[ $XAU_NSE_PRODUCT == /*/NotificationService.appex && -d $XAU_NSE_PRODUCT && ! -L $XAU_NSE_PRODUCT ]]
id=$(plutil -extract CFBundleIdentifier raw -o - "$XAU_NSE_PRODUCT/Info.plist")
[[ $id == "$PRODUCT_BUNDLE_IDENTIFIER".* && $id != "$XAU_SHARE_ID" ]]
codesign --verify --strict "$XAU_NSE_PRODUCT"
codesign -dv --verbose=4 "$XAU_NSE_PRODUCT" 2>&1 | grep -Fxq "TeamIdentifier=$DEVELOPMENT_TEAM"
destination="$TARGET_BUILD_DIR/$PLUGINS_FOLDER_PATH/NotificationService.appex"
[[ ! -e $destination && ! -L $destination ]]
mkdir -p "$TARGET_BUILD_DIR/$PLUGINS_FOLDER_PATH"
/usr/bin/ditto "$XAU_NSE_PRODUCT" "$destination"
