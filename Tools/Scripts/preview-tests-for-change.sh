#!/bin/bash
#
# Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
#
# AGENT-PLATFORM (1.0.4, «Faster snapshot runs», targeted records): the PreviewTests a change can affect, as
# `-only-testing:` arguments for `run-preview-tests.sh`. A full record is only for an upstream sync, a new test OS
# or a release (AGENTS.md § test tiers); everything else records the screens it touched.
#
# Usage: Tools/Scripts/preview-tests-for-change.sh [--pre-glass] [base [head]]
#   base defaults to main; without head the working tree is included as well.
#   e.g. args=$(Tools/Scripts/preview-tests-for-change.sh) && Tools/Scripts/run-preview-tests.sh --record $args
#   It exits 2, listing nothing, when it finds no preview: a bare --record would record the whole suite.
#        Tools/Scripts/run-preview-tests.sh --record --pre-glass $(Tools/Scripts/preview-tests-for-change.sh --pre-glass)
#
# What counts as touched: a changed Swift file under ElementX/Sources/Screens/<Screen>/ touches every preview of
# that screen's folder, and every screen folder that names a type declared in that file (one step: a shared
# rule such as `SpiralAgentProfile` reaches the pages that show it); any other changed Swift file under
# ElementX/Sources touches the previews it declares. A changed file in Screens/Timeline, which every timeline draws
# its rows with, touches every timeline preview. Changed files outside the screens are listed on stderr: they may
# reach screens this doesn't find.
# A preview that conforms to SpiralGatedPreview is also tested by SpiralGatedPreviewTests (and is the only kind the
# pre-glass lane runs). A change to shared UI (Compound, the theme, fonts, a view used by many screens) is not
# found this way: run everything then.

set -euo pipefail
cd "$(dirname "$0")/../.."

PRE_GLASS=false
REFS=()
for arg in "$@"; do
    case "$arg" in
        --pre-glass) PRE_GLASS=true ;;
        *) REFS+=("$arg") ;;
    esac
done
BASE="${REFS[0]:-main}"
HEAD_REF="${REFS[1]:-}"

if [ -n "$HEAD_REF" ]; then
    changed=$(git diff --name-only "$BASE"..."$HEAD_REF" | grep -E '^ElementX/Sources/.*\.swift$' | sort -u || true)
else
    changed=$( { git diff --name-only "$BASE"...HEAD; git diff --name-only HEAD; git ls-files --others --exclude-standard; } \
        | grep -E '^ElementX/Sources/.*\.swift$' | sort -u || true)
fi

screen_folder() { # the screen folder a file belongs to, or nothing
    if [[ "$1" =~ ^(ElementX/Sources/Screens/[^/]+)/ ]] && [[ "$1" != ElementX/Sources/Screens/Timeline/* ]]; then
        echo "${BASH_REMATCH[1]}"
    fi
}

files=()
folders=()
timeline=false
while IFS= read -r file; do
    [ -n "$file" ] || continue
    if [[ "$file" == ElementX/Sources/Screens/Timeline/* ]]; then
        # Every timeline draws its rows with these: a change here reaches all of them.
        timeline=true
        echo "note: $file is in Screens/Timeline, shared by every timeline; all timeline previews are listed" >&2
        continue
    fi
    folder=$(screen_folder "$file")
    if [ -n "$folder" ]; then
        folders+=("$folder")
        # One step out: the other screen folders that name a type this file declares.
        if [ -f "$file" ]; then
            while IFS= read -r name; do
                while IFS= read -r user; do
                    other=$(screen_folder "$user")
                    [ -n "$other" ] && folders+=("$other")
                done < <(grep -rlw --include='*.swift' "$name" ElementX/Sources/Screens || true)
            done < <(grep -oE '^(nonisolated |@MainActor |final )*(struct|class|enum|protocol|actor) [A-Z][A-Za-z0-9_]+' "$file" \
                | awk '{print $NF}' | grep -v '_Previews$' | sort -u)
        fi
    elif [[ "$file" == ElementX/Sources/Screens/* ]]; then
        [ -f "$file" ] && files+=("$file")
    else
        [ -f "$file" ] && files+=("$file")
        echo "note: $file is outside the screens; it may reach screens not listed" >&2
    fi
done <<< "$changed"
if [ "$timeline" = true ]; then
    while IFS= read -r timelineFile; do files+=("$timelineFile"); done < <(find ElementX/Sources/Screens/Timeline -name '*.swift')
    while IFS= read -r timelineFile; do files+=("$timelineFile"); done \
        < <(grep -rlE 'struct [A-Za-z0-9_]*(Timeline|Conversation|RoomScreen)[A-Za-z0-9_]*_Previews:' ElementX/Sources || true)
fi
if [ ${#folders[@]} -gt 0 ]; then
    while IFS= read -r folder; do
        while IFS= read -r sibling; do files+=("$sibling"); done < <(find "$folder" -name '*.swift')
    done < <(printf '%s\n' "${folders[@]}" | sort -u)
fi

if [ ${#files[@]} -eq 0 ]; then
    # Never an empty list: `run-preview-tests.sh --record $(…)` would then record the whole suite.
    echo "no preview found for this change: run the whole suite without --record, then record what fails" >&2
    exit 2
fi

printf '%s\n' "${files[@]}" | sort -u | while IFS= read -r file; do
    grep -hoE 'struct [A-Za-z0-9_]+_Previews: [^{]*' "$file" || true
done | sort -u | while IFS= read -r declaration; do
    [[ "$declaration" == *TestablePreview* ]] || continue
    type=${declaration#struct }
    type=${type%%_Previews*}
    suite="$(echo "${type:0:1}" | tr '[:upper:]' '[:lower:]')${type:1}"
    if [ "$PRE_GLASS" != true ]; then
        echo "-only-testing:PreviewTests/PreviewTests/$suite()"
    fi
    if [[ "$declaration" == *SpiralGatedPreview* ]]; then
        echo "-only-testing:PreviewTests/SpiralGatedPreviewTests/$suite()"
    fi
done
exit 0
