#!/bin/bash
# Run from anywhere on a Mac with the Swift command-line tools.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/Engine.swift" "$tmp/route-tests"; rmdir "$tmp"' EXIT
# Replace only the platform dependencies. Use the real motion and control code.
sed -e '/^final class KeepAlive:/,$d' \
    -e 's/import MapKit/enum MKDirectionsTransportType { case walking, automobile }/' \
    ios/LocaShift/SpoofEngine.swift > "$tmp/Engine.swift"
echo 'final class KeepAlive { func start() {} ; func stop() {} }' >> "$tmp/Engine.swift"
swiftc -swift-version 5 ios/LocaShift/{Geo,ConnectionPolicy,Playback,SpeedReader}.swift "$tmp/Engine.swift" tests/RouteSpeedTests.swift -o "$tmp/route-tests"
"$tmp/route-tests"
swiftc -swift-version 5 ios/LocaShift/{Geo,ConnectionPolicy,Playback,SpeedReader}.swift "$tmp/Engine.swift" tests/DeliveryTests.swift -o "$tmp/route-tests"
"$tmp/route-tests"
