#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build/smoke-tests"
SWIFTC="$(xcrun --find swiftc)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET="$(uname -m)-apple-macosx14.0"
mkdir -p "$BUILD"

# Use the selected current SDK; this runner needs neither SwiftPM nor XCTest.
"$SWIFTC" -swift-version 5 -sdk "$SDK" -target "$TARGET" \
    -parse-as-library -emit-module -emit-library -module-name MouseCore \
    -emit-module-path "$BUILD/MouseCore.swiftmodule" \
    "$ROOT"/Sources/MouseCore/*.swift -o "$BUILD/libMouseCore.dylib"

"$SWIFTC" -swift-version 5 -sdk "$SDK" -target "$TARGET" \
    -I "$BUILD" -L "$BUILD" -lMouseCore \
    -Xlinker -rpath -Xlinker "$BUILD" \
    "$ROOT/Tests/Smoke/main.swift" -o "$BUILD/MouseCoreSmokeTests"

"$BUILD/MouseCoreSmokeTests"
