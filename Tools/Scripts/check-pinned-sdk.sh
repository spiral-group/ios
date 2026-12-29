#!/bin/bash
#
# Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
#
# AGENT-PLATFORM (1.0.5): the local SDK version project.yml names by its path is the one it pins by its framework's
# checksum, and lies there as it was built. A version cut again under the same number is another SDK: it stops the build
# until the pin says so (as Android pins version and sha256). Nothing to check once project.yml pins the published
# release: SwiftPM has that one's checksum. Run by the app's build phase and by preflight-archive.sh.
#
#   Tools/Scripts/check-pinned-sdk.sh [project.yml]      says what it is, or `error: …` and exits 1

set -euo pipefail

fail() { echo "error: $*" >&2; exit 1; }

project=${1:-"$(dirname "${BASH_SOURCE[0]}")/../../project.yml"}
[ -f "$project" ] || fail "there is no $project"
path=$(sed -n 's|^    path: \(\.\./matrix-rust-components-swift.*\)$|\1|p' "$project")
[ -n "$path" ] || exit 0

components="$(dirname "$project")/$path"
[ -x "$components/check-local-package.sh" ] \
    || fail "$path is not a local SDK version: name one of ../matrix-rust-components-swift/build/dist."
pinned=$(sed -n 's|^    frameworkSHA256: \([0-9a-f]\{64\}\)$|\1|p' "$project")
[ -n "$pinned" ] || fail "project.yml names $path without its frameworkSHA256: take it from its PROVENANCE.json."
recorded=$(/usr/bin/plutil -extract frameworkSHA256 raw -o - "$components/PROVENANCE.json" 2>/dev/null) \
    || fail "$path has no frameworkSHA256 in its PROVENANCE.json."
[ "$recorded" = "$pinned" ] \
    || fail "$path was cut again: its framework is $recorded, project.yml pins $pinned. Pin the one you mean."
"$components/check-local-package.sh" "$components"
