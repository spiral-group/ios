#!/bin/bash
#
# Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
#
# AGENT-PLATFORM (1.0.5, Brief 0088): compares the app's PhoneNumberNormalizer with Google's libphonenumber, which Android
# bundles: a contact has to give the same hash on both. Run it when PhoneNumberKit's pin moves, with Android's jar.
#
# Usage: Tools/PhoneNumberComparison/compare.sh <libphonenumber-x.y.z.jar> <SourcePackages>
#   the jar: ~/.gradle/caches/modules-2/files-2.1/com.googlecode.libphonenumber/libphonenumber/<version>/*/
#   SourcePackages: of a build of this project, with the checkout of PhoneNumberKit at the pinned version
# Prints each difference and the counts; exits 1 when a number comes out wrong or one Google refuses is let through.

set -euo pipefail
jar=${1:?the libphonenumber jar}
library=$(cd "${2:?the SourcePackages directory}/checkouts/PhoneNumberKit" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/Sources/compare"
cp "$root/Tools/PhoneNumberComparison/main.swift" \
   "$root/ElementX/Sources/Services/AgentPlatform/Contacts/PhoneNumberNormalizer.swift" "$work/Sources/compare/"
cat > "$work/Package.swift" <<EOF
// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "compare",
                      platforms: [.macOS(.v14)],
                      dependencies: [.package(path: "$library")],
                      targets: [.executableTarget(name: "compare", dependencies: ["PhoneNumberKit"])])
EOF
java -cp "$jar" "$root/Tools/PhoneNumberComparison/Cases.java" > "$work/cases.tsv"
swift build --package-path "$work" -c release -j 6 >&2
"$work/.build/release/compare" "$work/cases.tsv"
