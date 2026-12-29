#!/bin/bash
# AGENT-PLATFORM: reproducible full-UnitTests gate.
#
# Upstream string assertions (DateTests, RoomEventStringBuilderTests, the
# demote* alert-button lookups, UTType descriptions…) assume an ENGLISH
# simulator. Fresh simulators inherit the host macOS language (ru on the
# operator's Mac), so this script finds-or-creates a dedicated en-locale
# simulator named "Spiral-UnitTests-en-27" (iOS 27.2) and runs the whole
# UnitTests scheme on it. BUILDING.md § Tests says what the tests need.
#
# Usage: Tools/Scripts/run-unit-tests.sh [--no-build | --build-only] [extra xcodebuild args…]
#   e.g. Tools/Scripts/run-unit-tests.sh -only-testing:UnitTests/DateTests
#        Tools/Scripts/run-unit-tests.sh --no-build -only-testing:UnitTests/FooTests
#
# --no-build tests what this script built last (with the same -derivedDataPath)
# and says which commit that was. It refuses when a source has changed since.
# --build-only builds and tests nothing. Tools/Scripts/test-products.sh has both.
#
# A run that executed no test fails: a typo in -only-testing: would otherwise
# report success.

set -euo pipefail
cd "$(dirname "$0")/../.."

# iOS 27.2 since the Element X 26.11.3 sync (27.0 from the 1.0.2 sync): upstream's expected sizes in
# MediaUploadingPreprocessorTests are iOS 27's transcoder output. Branches
# still on 26.5 keep their own "Spiral-UnitTests-en".
SIM_NAME="Spiral-UnitTests-en-27"
DEVICE_TYPE="iPhone 17 Pro"
RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-2"

source Tools/Scripts/test-simulator.sh
source Tools/Scripts/test-products.sh
parse_test_arguments "$@"

find_test_simulator "$SIM_NAME" "$DEVICE_TYPE" "$RUNTIME"
if [ "$BUILD" = true ]; then
    build_test_products unit UnitTests
else
    check_test_products unit
fi
if [ "$RUN" = false ]; then
    # A simulator made just now gets its first boot here, so that the first run finds it in English.
    [ "$CREATED" = false ] || start_test_simulator
    exit 0
fi

start_test_simulator
echo "Running UnitTests on $SIM_NAME ($UDID)…"
run_test_products unit

echo
echo "Full log: $LOG"
if [ -z "$RAN" ] || [ "$RAN" -eq 0 ]; then
    echo "❌ UnitTests ran no test (xcodebuild exit $STATUS): check the -only-testing: names."
    [ "$STATUS" -ne 0 ] || STATUS=1
elif [ "$STATUS" -ne 0 ]; then
    echo "❌ UnitTests FAILED (xcodebuild exit $STATUS)"
else
    echo "✅ UnitTests PASSED"
fi
exit "$STATUS"
