#!/usr/bin/env bash
# AGENT-PLATFORM (Brief 0067): the checks an Xcode archive should pass before
# the operator presses Product > Archive. Spiral has no CI, no fastlane and
# (ADR-0005) no pushed artifacts, so "the archive builds against the tagged
# SDK" is something this script proves rather than something a remote
# guarantees: a local version's framework and bindings must be the ones its
# PROVENANCE.json recorded at the build.
#
# Usage: Tools/Scripts/preflight-archive.sh        (from the iOS repo root)
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# The local version project.yml names by its path; the sibling checkout while it pins by URL.
COMPONENTS_PATH="$(sed -n 's|^    path: \(\.\./matrix-rust-components-swift.*\)$|\1|p' "$IOS_DIR/project.yml")"
COMPONENTS_DIR="$IOS_DIR/${COMPONENTS_PATH:-../matrix-rust-components-swift}"
FAIL=0
ok()   { printf '  ✓ %s\n' "$1"; }
fail() { FAIL=1; printf '  ✗ %s\n' "$1"; }

echo "[1] iOS working tree"
if [[ -z "$(git -C "$IOS_DIR" status --porcelain)" ]]; then
  ok "clean at $(git -C "$IOS_DIR" rev-parse --short HEAD) ($(git -C "$IOS_DIR" branch --show-current))"
else
  fail "uncommitted changes — an archive must be reproducible from a commit"
fi

echo "[2] version + build number (project.yml is the source of truth)"
MARKETING="$(grep -E '^\s*MARKETING_VERSION:' "$IOS_DIR/project.yml" | awk '{print $2}')"
BUILD="$(grep -E '^\s*CURRENT_PROJECT_VERSION:' "$IOS_DIR/project.yml" | awk '{print $2}')"
# XcodeGen 2.49+ writes ElementX.xcodeproj/project.xcproj (JSON) instead of project.pbxproj.
# The project-level key sits at four spaces under the top-level build settings; targets' own
# keys (e.g. the MapLibre frameworks' preset "1") are indented deeper.
PBX_BUILD="$(grep -E '^    "CURRENT_PROJECT_VERSION": "[0-9]+"' "$IOS_DIR/ElementX.xcodeproj/project.xcproj" | head -1 | grep -oE '[0-9]+' || true)"
if [[ "$BUILD" == "$PBX_BUILD" ]]; then
  ok "$MARKETING ($BUILD) — project.yml and the generated project agree"
else
  fail "project.yml says build $BUILD but the generated project says $PBX_BUILD — run xcodegen"
fi
echo "     (App Store Connect rejects a reused (version, build); bump with: swift run tools bump-build-number)"

echo "[3] secrets ship as nil"
# Element 26.11.3 moved the file to Components/Secrets; a missing file fails
# rather than passing unread.
SECRETS_FILE="$IOS_DIR/Components/Secrets/Secrets.swift"
if [ ! -f "$SECRETS_FILE" ]; then
  fail "Components/Secrets/Secrets.swift is missing: find where Secrets moved"
elif grep -qE ': String\? = "' "$SECRETS_FILE"; then
  fail "Components/Secrets/Secrets.swift carries a non-nil placeholder"
else
  ok "every Secrets entry is nil"
fi

echo "[4] SDK bindings: the pinned release, or a local version as it was built"
# Decision 203: the app takes the components package by URL and exact
# version, and SwiftPM checks the release zip against the checksum in that
# tag's Package.swift. With a local version pinned by its path (cross-repo
# work), the local checks below apply instead.
COMPONENTS_VERSION="$(awk '/^  MatrixRustSDK:/{f=1;next} f&&/^  [A-Za-z]/{f=0} f&&/^    exactVersion:/{print $2}' "$IOS_DIR/project.yml")"
if [[ -n "$COMPONENTS_VERSION" ]]; then
  RESOLVED="$IOS_DIR/ElementX.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  PIN_VERSION="$(python3 -c "import json,sys
pins=json.load(open(sys.argv[1]))['pins']
print(next((p['state'].get('version','') for p in pins if p['identity']=='matrix-rust-components-swift'),''))" "$RESOLVED" 2>/dev/null || true)"
  # SwiftPM records the version without leading zeros (26.07.28 → 26.7.28).
  normalise() { sed -E 's/(^|\.)0+([0-9])/\1\2/g' <<< "$1"; }
  [[ "$(normalise "$PIN_VERSION")" == "$(normalise "$COMPONENTS_VERSION")" ]] \
    && ok "project.yml and Package.resolved pin matrix-rust-components-swift $COMPONENTS_VERSION" \
    || fail "project.yml says $COMPONENTS_VERSION but Package.resolved pins '${PIN_VERSION:-nothing}' — resolve the packages"
  PKG_VERSION="$COMPONENTS_VERSION"
  [[ -d "$COMPONENTS_DIR" ]] \
    && echo "     (note: a sibling $COMPONENTS_DIR exists but is not used while project.yml pins by URL)"
else
  PROV="$COMPONENTS_DIR/PROVENANCE.json"
  CHECK="$IOS_DIR/Tools/Scripts/check-pinned-sdk.sh"
  PKG_VERSION="unknown"
  if [[ -z "$COMPONENTS_PATH" || ! -f "$PROV" ]]; then
    fail "project.yml names no local SDK version (${COMPONENTS_PATH:-no path}): one of ../matrix-rust-components-swift/build/dist"
  else
    PKG_VERSION="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['packageVersion'])" "$PROV")"
    PROV_SRC="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['sourceCommit'])" "$PROV")"
    if CHECKED_PACKAGE="$("$CHECK" 2>&1)"; then
      ok "the framework is the pinned one, and it and the bindings are as built: ${CHECKED_PACKAGE#ok: }"
    else
      fail "${CHECKED_PACKAGE#error: }"
    fi
    SDK_DIR="$IOS_DIR/../matrix-rust-sdk"
    if [[ -d "$SDK_DIR/.git" ]]; then
      if git -C "$SDK_DIR" merge-base --is-ancestor "$PROV_SRC" HEAD 2>/dev/null; then
        ok "SDK checkout contains the source commit the artifact was built from"
      else
        fail "SDK checkout does not contain $PROV_SRC"
      fi
    fi
  fi

fi

echo "[5] entitlements carry no developer-mode associated domain"
if grep -hE 'mode=developer' "$IOS_DIR/ElementX/SupportingFiles/target.yml" "$IOS_DIR/ElementX/SupportingFiles/"*.entitlements 2>/dev/null | grep -vqE '^\s*#'; then
  fail "applinks:…?mode=developer is back — App Store Connect rejects it (Brief 0060 gate)"
else
  ok "no ?mode=developer applink"
fi

echo "[6] acknowledgements match the package graph (Brief 0078)"
if ACK="$(python3 "$IOS_DIR/Tools/Scripts/generate-acknowledgements.py" --check 2>&1)"; then
  ok "${ACK#generate-acknowledgements: }"
else
  fail "Settings.bundle acknowledgements are stale or could not be checked:"
  printf '%s\n' "$ACK" | sed 's/^/       /'
fi

echo "[7] NOTICE has no placeholder left (decision 54)"
# NOTICE ships twice: at the repository root, and inside the app through the
# acknowledgements in Settings.bundle. A draft's "to be filled in" must reach
# neither.
PLACEHOLDERS="$(grep -rlF "to be filled in" "$IOS_DIR/NOTICE" "$IOS_DIR/ElementX/SupportingFiles/Settings.bundle" 2>/dev/null || true)"
if [[ ! -f "$IOS_DIR/NOTICE" ]]; then
  fail "no NOTICE at the repository root: the holder and the source offer go unstated"
elif [[ -z "$PLACEHOLDERS" ]]; then
  ok "NOTICE and the acknowledgements name the holder"
else
  fail "a NOTICE placeholder is still there:"
  printf '%s\n' "$PLACEHOLDERS" | sed "s|^$IOS_DIR/|       |"
fi

echo "[8] every file says whose code it is (NOTICE, decision 86)"
if HEADER_FAULTS="$("$IOS_DIR/Tools/Scripts/check-file-headers.py")"; then
  ok "every listed file is Element's and marked modified; every added file with Element's header is listed; no file has both headers"
else
  fail "file headers that misstate whose code it is (NOTICE):"
  sed 's/^/       /' <<< "$HEADER_FAULTS"
fi

echo
if [[ $FAIL -eq 0 ]]; then
  echo "preflight-archive: ready ✅  ($MARKETING ($BUILD), SDK $PKG_VERSION)"
else
  echo "preflight-archive: NOT ready ✗"
  exit 1
fi
