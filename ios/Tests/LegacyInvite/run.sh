#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc ../../XauXatNext/Engine/XauInviteGuard.swift ../../XauXatNext/Engine/XauLegacyInvite.swift ../../XauXatNext/XauInviteQR.swift Sender.swift main.swift -o "$tmp/legacy-invite"
"$tmp/legacy-invite"
