#!/bin/bash
# Compile the production monitor with the in-memory clock and radio in main.swift.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/BLEUnlockSampling.XXXXXX")
trap 'rm -f "$work/Monitor.swift" "$work/BLESampling"; rmdir "$work"' EXIT
{
    echo 'import Foundation'
    sed -n '/^protocol BLEDelegate:/,$p' BLEUnlock/BLE.swift
} > "$work/Monitor.swift"
xcrun swiftc BLEUnlock/DeviceRulePolicy.swift "$work/Monitor.swift" Tests/BLESampling/main.swift -o "$work/BLESampling"
"$work/BLESampling"
