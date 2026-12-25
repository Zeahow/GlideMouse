#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/self-test-guard-tests"
SDK="${SDKROOT:-$(xcrun --show-sdk-path)}"
SWIFTC="${SWIFTC:-$(xcrun --find swiftc)}"
mkdir -p "$BUILD"
COMMON=(-swift-version 5 -sdk "$SDK" -target "$(uname -m)-apple-macosx14.0" -warnings-as-errors -D GLIDE_ENABLE_TEST_HOOKS -D GLIDE_ENABLE_SELF_TEST)
"$SWIFTC" "${COMMON[@]}" -whole-module-optimization -parse-as-library \
    -module-name MouseCore -emit-module -emit-object \
    -emit-module-path "$BUILD/MouseCore.swiftmodule" \
    "$ROOT"/Sources/MouseCore/*.swift -o "$BUILD/MouseCore.o"
"$SWIFTC" "${COMMON[@]}" -I "$BUILD" \
    "$ROOT/Sources/GlideMouse/AppSettings.swift" \
    "$ROOT/Sources/GlideMouse/ActionExecutor.swift" \
    "$ROOT/Sources/GlideMouse/ScrollDeviceResolver.swift" \
    "$ROOT/Sources/GlideMouse/ScrollEventTransform.swift" \
    "$ROOT/Sources/GlideMouse/PointerGestureInput.swift" \
    "$ROOT/Sources/GlideMouse/NativeScrollRouting.swift" \
    "$ROOT/Sources/GlideMouse/SessionAccessState.swift" \
    "$ROOT/Sources/GlideMouse/ButtonCaptureFilter.swift" \
    "$ROOT/Sources/GlideMouse/ScrollOutputWorker.swift" \
    "$ROOT/Sources/GlideMouse/MouseEventService.swift" \
    "$ROOT/Sources/GlideMouse/GestureEndToEndTest.swift" \
    "$ROOT/Tests/SelfTestSmoke/main.swift" "$BUILD/MouseCore.o" \
    -o "$BUILD/SelfTestSmoke"
# Construction-only hooks replace lock reads/posts/warps and suppress report writes.
# Never calls run(), queries AX, starts a tap/thread, or injects system input.
"$BUILD/SelfTestSmoke"
