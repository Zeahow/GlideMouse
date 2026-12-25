#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/native"
DEST="${OUTPUT_APP:-$ROOT/dist/GlideMouse.app}"
SDK="${SDKROOT:-$(xcrun --show-sdk-path)}"
ARCH="$(uname -m)"
SWIFTC="${SWIFTC:-$(xcrun --find swiftc)}"
PIN="$ROOT/Resources/SigningIdentity.sha1"
if [[ ! -f "$PIN" ]]; then
    printf 'No pinned signing identity. Run python3 -I scripts/setup-signing.py first.\n' >&2
    exit 1
fi
read -r SIGNING_IDENTITY < "$PIN"
if [[ ! "$SIGNING_IDENTITY" =~ ^[[:xdigit:]]{40}$ ]]; then
    printf 'Invalid signing identity pin; refusing to sign.\n' >&2
    exit 1
fi
IDENTITIES="$(security find-identity -v -p codesigning)"
if [[ "$IDENTITIES" != *"$SIGNING_IDENTITY"* ]]; then
    printf 'Pinned signing identity is unavailable or untrusted; no ad-hoc fallback.\n' >&2
    exit 1
fi
REQUIREMENT="=designated => identifier \"local.GlideMouse\" and certificate leaf = H\"$SIGNING_IDENTITY\""

if [[ -e "$DEST" || -L "$DEST" ]]; then
    printf 'Refusing to overwrite an existing app: %s\nMove it aside before rebuilding.\n' "$DEST" >&2
    exit 1
fi
mkdir -p "$BUILD" "$ROOT/dist" "$(dirname "$DEST")"
COMMON=(-swift-version 5 -sdk "$SDK" -target "$ARCH-apple-macosx14.0" -O -warnings-as-errors)
if [[ "${ENABLE_SELF_TEST:-0}" == "1" ]]; then
    COMMON+=(-D GLIDE_ENABLE_SELF_TEST)
fi
"$SWIFTC" "${COMMON[@]}" -whole-module-optimization -parse-as-library \
    -module-name MouseCore -emit-object -emit-module \
    -emit-module-path "$BUILD/MouseCore.swiftmodule" \
    "$ROOT"/Sources/MouseCore/*.swift -o "$BUILD/MouseCore.o"
"$SWIFTC" "${COMMON[@]}" -parse-as-library -I "$BUILD" \
    "$ROOT"/Sources/GlideMouse/*.swift "$BUILD/MouseCore.o" \
    -o "$BUILD/GlideMouse"

STAGING="$(mktemp -d "$ROOT/dist/.staging.XXXXXX")"
APP="$STAGING/GlideMouse.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/GlideMouse" "$APP/Contents/MacOS/GlideMouse"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
# Stable local certificate identity. Never fall back to a per-build cdhash requirement.
codesign --force --sign "$SIGNING_IDENTITY" --identifier local.GlideMouse \
    --requirements "$REQUIREMENT" --timestamp=none "$APP"
codesign --verify --strict --verbose=2 \
    --test-requirement "=identifier \"local.GlideMouse\" and certificate leaf = H\"$SIGNING_IDENTITY\"" "$APP"
mv "$APP" "$DEST"
rmdir "$STAGING"
printf '\nBuilt app: %s\nNo app was installed or launched.\n' "$DEST"
