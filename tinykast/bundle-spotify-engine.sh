#!/bin/bash
# Builds the Spotify add-on's helper from a spotify-engine checkout at the pinned commit and puts it
# in a built app as Contents/Helpers/spotify-engine. The binary is never committed here.
# Usage: tinykast/bundle-spotify-engine.sh <spotify-engine checkout> [<app bundle>]
# CODE_SIGN_IDENTITY overrides the identity the helper and the app are signed with again.
set -euo pipefail

PINNED="ff52401f8801e684a31fb16d10485be1484afb74"
BINARY="omarchy-spotify-backend"

[ $# -ge 1 ] || { sed -n '2,5p' "$0" >&2; exit 64; }
checkout=$(cd "$1" && pwd)
# Both paths are the caller's, so they are made absolute before the script moves to the repository.
app="${2:-}"
if [ -n "$app" ]; then
    [ -d "$app" ] || { echo "✗ $app is not a built app; build it first" >&2; exit 66; }
    app=$(cd "$app" && pwd)
fi
cd "$(dirname "$0")/.."
app="${app:-build/DerivedData/Build/Products/Debug/Tinykast Dev.app}"

[ -d "$app/Contents/MacOS" ] || { echo "✗ $app is not a built app; build it first" >&2; exit 66; }
head=$(git -C "$checkout" rev-parse HEAD)
[ "$head" = "$PINNED" ] || { echo "✗ the checkout is at $head, not the pinned $PINNED" >&2; exit 65; }
[ -z "$(git -C "$checkout" status --porcelain --untracked-files=no)" ] \
    || { echo "✗ the checkout has uncommitted changes" >&2; exit 65; }

cargo build --release --locked --manifest-path "$checkout/backend/Cargo.toml"

identity="${CODE_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity=-
    ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Tinycast Self-Signed" || identity="Tinycast Self-Signed"
fi

helper="$app/Contents/Helpers/spotify-engine"
mkdir -p "$app/Contents/Helpers"
install -m 0755 "$checkout/backend/target/release/$BINARY" "$helper"
codesign --force --options runtime --sign "$identity" "$helper"
# The app's seal covers its helpers, so the app is signed again, keeping what it was signed with.
codesign --force --preserve-metadata=identifier,entitlements,requirements,flags,runtime --sign "$identity" "$app"
codesign --verify --strict "$app"

echo "✓ $("$helper" version) at ${PINNED:0:8} is in $app"
echo "  sha256 before signing: $(shasum -a 256 "$checkout/backend/target/release/$BINARY" | cut -d' ' -f1)"
