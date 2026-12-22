#!/bin/bash
# Run from a macOS checkout with Xcode.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 XauXatNext/XauInviteQR.swift Tests/QR/main.swift -o "$work/qr-test"
"$work/qr-test"
test "$(grep -c 'INFOPLIST_KEY_NSCameraUsageDescription = ' XauXatNext.xcodeproj/project.pbxproj)" = 2
