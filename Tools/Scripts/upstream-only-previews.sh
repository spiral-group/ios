#!/bin/bash
#
# Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
#
# AGENT-PLATFORM (1.0.4, «Faster snapshot runs», operator 2026-11-27): the upstream previews Spiral doesn't touch,
# which PreviewTests renders on the iPhone in English only (`PreviewTests.upstreamOnlySuites`).
#
# A preview counts when it isn't a SpiralGatedPreview and nothing Spiral wrote is near it: no `AGENT-PLATFORM`
# marker and no Spiral copyright in its screen's folder (ElementX/Sources/Screens/<Screen>/; Screens/Timeline is one
# folder, as every timeline row draws with Spiral's bubbles), or in its own file for a preview outside the screens.
#
# Usage: Tools/Scripts/upstream-only-previews.sh           prints the suites, one per line
#        Tools/Scripts/upstream-only-previews.sh --check   fails when PreviewTests.swift lists others
#
# Once Spiral touches such a screen it leaves the list, and its iPad and pseudo-language references are recorded
# again. run-preview-tests.sh runs --check before every run, so a stale list stops the run.

set -euo pipefail
cd "$(dirname "$0")/../.."

suites=$(python3 - <<'EOF'
import os, re

def unit(path):
    match = re.match(r"(ElementX/Sources/Screens/[^/]+)/", path)
    return match.group(1) if match else path

def spiral_touched(unit_path):
    if unit_path.endswith(".swift"):
        files = [unit_path]
    else:
        files = [os.path.join(root, name) for root, _, names in os.walk(unit_path) for name in names if name.endswith(".swift")]
    for path in files:
        text = open(path, errors="ignore").read()
        if "AGENT-PLATFORM" in text or "Spiral authors" in text:
            return True
    return False

suites = []
for root, _, names in os.walk("ElementX/Sources"):
    for name in names:
        if not name.endswith(".swift"):
            continue
        path = os.path.join(root, name)
        for match in re.finditer(r"struct ([A-Za-z0-9_]+)_Previews: ([^{]*)", open(path, errors="ignore").read()):
            conformances = match.group(2)
            if "TestablePreview" not in conformances or "SpiralGatedPreview" in conformances:
                continue
            if not spiral_touched(unit(path)):
                type_name = match.group(1)
                suites.append(type_name[0].lower() + type_name[1:])
print("\n".join(sorted(suites)))
EOF
)

if [ "${1:-}" = "--check" ]; then
    listed=$(sed -n '/static let upstreamOnlySuites/,/\]/p' PreviewTests/Sources/PreviewTests.swift | grep -oE '"[A-Za-z0-9_]+"' | tr -d '"' | LC_ALL=C sort)
    if [ "$listed" != "$suites" ]; then
        echo "PreviewTests.upstreamOnlySuites is out of date (< listed, > computed):"
        diff <(echo "$listed") <(echo "$suites") || true
        exit 1
    fi
    # A suite that joined the list keeps no iPad or pseudo-language reference: nothing would compare it again.
    leftovers=$(for suite in $suites; do
        ls PreviewTests/Sources/__Snapshots__/PreviewTests | grep -F "$suite." | grep -E "^$suite\." | grep -v "iPhone-en-GB" || true
    done)
    if [ -n "$leftovers" ]; then
        echo "References no test compares any more (the iPhone in English only for these suites); delete them:"
        echo "$leftovers"
        exit 1
    fi
    echo "PreviewTests.upstreamOnlySuites is up to date ($(echo "$suites" | wc -l | tr -d ' ') suites)."
else
    echo "$suites"
fi
