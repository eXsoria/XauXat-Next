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
