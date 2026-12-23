#!/usr/bin/env bash
set -euo pipefail
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for l in json.load(sys.stdin)["devices"].values() for d in l if d["name"].startswith("iPhone")))')
xcrun simctl boot "$device"
trap 'xcrun simctl shutdown "$device"' EXIT
cargo +1.100.1 build --release --frozen -p xauxat-api --target aarch64-apple-ios-sim
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -parse-as-library -import-objc-header lab/mobile/Bridge.h lab/mobile/Probe.swift \
  target/aarch64-apple-ios-sim/release/libxauxat_api.a -o "$RUNNER_TEMP/probe"
codesign -s - --force "$RUNNER_TEMP/probe"
xcrun simctl bootstatus "$device"
xcrun simctl spawn "$device" "$RUNNER_TEMP/probe" | grep -Fx swift-session-ok

app="$RUNNER_TEMP/ProbeUI.app"
bundle=lab.nextm0.ProbeUI
mkdir -p "$app"
cp lab/mobile/ui/Info.plist "$app/"
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -parse-as-library -D PROBE_UI -import-objc-header lab/mobile/Bridge.h lab/mobile/Probe.swift lab/mobile/ui/ProbeApp.swift \
  target/aarch64-apple-ios-sim/release/libxauxat_api.a -o "$app/ProbeUI"
codesign -s - --force "$app"
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle" >/dev/null
data=$(xcrun simctl get_app_container "$device" "$bundle" data)
wait_state() {
  for _ in {1..45}; do
    if [[ -f "$data/Documents/state" ]] && grep -Fxq "$1" "$data/Documents/state"; then return 0; fi
    sleep 1
  done
  echo "Session UI did not reach $1" >&2
  return 1
}
wait_state ready
xcrun simctl launch "$device" com.apple.Preferences >/dev/null
wait_state paused
xcrun simctl launch "$device" "$bundle" >/dev/null
wait_state resumed
echo "swift-session-ui-ok"
