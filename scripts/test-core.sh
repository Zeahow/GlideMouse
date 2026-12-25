#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build/core-tests"
SWIFTC="${SWIFTC:-$(xcrun --find swiftc)}"
# Optional XCTest runner: full Xcode (including XCTest.framework) is required.
SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
FRAMEWORKS="${XCTEST_FRAMEWORK_DIR:-/Library/Developer/CommandLineTools/Library/Developer/Frameworks}"
if [[ ! -d "$FRAMEWORKS/XCTest.framework" && -z "${XCTEST_FRAMEWORK_DIR:-}" ]]; then
    DEVELOPER="$(xcode-select -p)"
    for candidate in \
        "$DEVELOPER/Platforms/MacOSX.platform/Developer/Library/Frameworks" \
        "$DEVELOPER/Library/Frameworks"; do
        if [[ -d "$candidate/XCTest.framework" ]]; then
            FRAMEWORKS="$candidate"
            break
        fi
    done
fi
mkdir -p "$BUILD"

# Keep generated discovery outside Tests so SwiftPM never sees a second main.
/usr/bin/python3 -I - "$ROOT/Tests/MouseCoreTests" "$BUILD/main.swift" <<'PY'
import pathlib
import re
import sys

tests = pathlib.Path(sys.argv[1])
runner = pathlib.Path(sys.argv[2])
suites = []
for source in sorted(tests.glob("*Tests.swift")):
    text = source.read_text()
    classes = re.findall(r"final\s+class\s+(\w+)\s*:\s*XCTestCase", text)
    methods = re.findall(r"\bfunc\s+(test\w+)\s*\(\s*\)", text)
    if len(classes) != 1 or not methods or len(methods) != len(set(methods)):
        raise SystemExit(f"Cannot discover unique synchronous tests in {source}")
    suites.append((classes[0], methods))
if not suites:
    raise SystemExit("No XCTest suites found")
lines = ["import XCTest", ""]
for name, methods in suites:
    lines += [f"extension {name} {{",
              f"    static let allTests: [(String, ({name}) -> () throws -> Void)] = ["]
    lines += [f'        ("{method}", {method}),' for method in methods]
    lines += ["    ]", "}", ""]
lines += ["XCTMain(["]
lines += [f"    testCase({name}.allTests)," for name, _ in suites]
lines += ["])", ""]
runner.write_text("\n".join(lines))
print(f"Discovered {sum(len(methods) for _, methods in suites)} XCTest cases")
PY

if [[ ! -d "$FRAMEWORKS/XCTest.framework" ]]; then
    printf '%s\n' \
        'XCTest.framework is not installed in the selected developer tools; tests cannot run.' \
        'Install/select full Xcode, or set XCTEST_FRAMEWORK_DIR to a directory containing XCTest.framework.' >&2
    exit 1
fi

"$SWIFTC" -swift-version 5 -sdk "$SDK" \
    -target "$(uname -m)-apple-macosx14.0" \
    -enable-testing -parse-as-library -emit-module -emit-library \
    -module-name MouseCore -emit-module-path "$BUILD/MouseCore.swiftmodule" \
    "$ROOT"/Sources/MouseCore/*.swift -o "$BUILD/libMouseCore.dylib"

"$SWIFTC" -swift-version 5 -sdk "$SDK" \
    -target "$(uname -m)-apple-macosx14.0" \
    -I "$BUILD" -L "$BUILD" -lMouseCore \
    -F "$FRAMEWORKS" -framework XCTest \
    -Xlinker -rpath -Xlinker "$BUILD" \
    -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
    "$ROOT"/Tests/MouseCoreTests/*.swift "$BUILD/main.swift" \
    -o "$BUILD/MouseCoreTests"

"$BUILD/MouseCoreTests"
