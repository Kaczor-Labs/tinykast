#!/bin/bash
# Builds the Debug app and runs every suite, as CI does. Extra arguments go to xcodebuild, such as
# -only-testing:TinycastTests/TinykastHostTests.
set -euo pipefail
cd "$(dirname "$0")/.."
source tinykast/constants.sh

# Only a valid identity counts: signing with an untrusted one stops on a keychain prompt.
identity=()
security find-identity -v -p codesigning 2>/dev/null | grep -q "Tinycast Self-Signed" || identity=(CODE_SIGN_IDENTITY=-)

exec xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DERIVED_DATA" -quiet \
    ${identity[@]+"${identity[@]}"} "$@"
