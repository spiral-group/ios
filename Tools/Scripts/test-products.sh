#!/bin/bash
#
# Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
#
# AGENT-PLATFORM (1.0.5): building the tests apart from running them, behind
# run-unit-tests.sh and run-preview-tests.sh. Sourced, not run:
#
#   source Tools/Scripts/test-products.sh    # after cd to the repo root
#   parse_test_arguments "$@"                # sets BUILD, RUN, BUILD_ARGS, TEST_ARGS, TEST_PRODUCTS
#   build_test_products unit UnitTests       # needs UDID (test-simulator.sh)
#   run_test_products unit                   # sets STATUS and LOG
#
# A build leaves its tests in a folder of its own (`-testProductsPath`), so a
# later build can't change what is tested, and two runs need no build of each
# other: Xcode lets only one build use a DerivedData folder at a time, and the
# unit tests link the app in another way than the snapshots do.
#
# Beside the tests lies what they were built from: the commit, and every file
# that can change the build with its hash, uncommitted ones and the sibling
# checkouts included. `--no-build` compares it with the disk and refuses when
# anything differs.

# Options of our own, what belongs to the build and what to the run. An option not named here goes to the build.
parse_test_arguments() {
    BUILD=true
    RUN=true
    BUILD_ARGS=()
    TEST_ARGS=()
    TEST_PRODUCTS="build/spiral-tests"
    while [ $# -gt 0 ]; do
        case "$1" in
            --no-build) BUILD=false ;;
            --build-only) RUN=false ;;
            -derivedDataPath)
                [ $# -gt 1 ] || { echo "❌ -derivedDataPath needs a path" >&2; exit 2; }
                BUILD_ARGS+=("$1" "$2"); TEST_ARGS+=("$1" "$2"); TEST_PRODUCTS="$2/spiral-tests"; shift ;;
            -only-testing:* | -skip-testing:* | -retry-tests-on-failure | -run-tests-until-failure | -enumerate-tests)
                TEST_ARGS+=("$1") ;;
            -only-testing | -skip-testing | -only-test-configuration | -skip-test-configuration | -resultBundlePath | \
                -resultStreamPath | -test-iterations | -test-repetition-relaunch-enabled | -test-timeouts-enabled | \
                -default-test-execution-time-allowance | -maximum-test-execution-time-allowance | -testLanguage | \
                -testRegion | -parallel-testing-enabled | -parallel-testing-worker-count | \
                -maximum-parallel-testing-workers | -maximum-concurrent-test-simulator-destinations | \
                -test-enumeration-style | -test-enumeration-format | -test-enumeration-output-path)
                [ $# -gt 1 ] || { echo "❌ $1 needs a value" >&2; exit 2; }
                TEST_ARGS+=("$1" "$2"); shift ;;
            *) BUILD_ARGS+=("$1") ;;
        esac
        shift
    done
    if [ "$BUILD" = false ] && [ "$RUN" = false ]; then
        echo "❌ --build-only and --no-build leave nothing to do" >&2
        exit 2
    fi
}

# A checkout's files as they are on disk, uncommitted and new ones included: hash, tab, path.
checkout_files() { # directory, prefix for the paths, [path in it]
    local index tree files
    index=$(mktemp -t spiral-index) || return 1
    # A copy of the index: git reads only the files whose date changed, and the checkout's own index stays as it is.
    files=$(cp "$(git -C "$1" rev-parse --absolute-git-dir)/index" "$index" \
        && export GIT_INDEX_FILE="$index" \
        && git -C "$1" add -A \
        && tree=$(git -C "$1" write-tree) \
        && git -C "$1" ls-tree -r "$tree" ${3:+"$3"}) || { rm -f "${index:?}"; return 1; }
    rm -f "${index:?}"
    printf '%s\n' "$files" | awk -F '\t' -v prefix="$2" '{ split($1, a, " "); print a[1] " " a[3] "\t" prefix $2 }'
}

# Everything that can change the build. Left out: the docs, the snapshots (the run reads them from the checkout), these scripts,
# and what the build itself generates from the files listed.
build_inputs() {
    local files path components
    files=$(checkout_files . "") || return 1
    printf '%s\n' "$files" | awk -F '\t' '
        $2 ~ /^(docs|\.agents|\.claude|\.github)\// || $2 ~ /(^|\/)__Snapshots__\// || $2 ~ /\.md$/ { next }
        $2 ~ /^ElementX\/Sources\/(Mocks\/)?Generated\// || $2 ~ /^(PreviewTests|AccessibilityTests)\/Sources\/Generated/ { next }
        $2 ~ /^Tools\/Scripts\/(run|test)-[a-z0-9-]*\.sh$/ { next }
        { print }'
    # Files git was told to take as unchanged (Secrets.swift, by the checkout hook).
    git ls-files -v | sed -n 's/^[a-z] //p' | while IFS= read -r path; do
        printf '%s\t%s\n' "$(git hash-object "$path")" "$path"
    done
    # The sibling checkouts project.yml reads by path; of the posts shell only its package.
    for path in ../compound-design-tokens ../spiral-app-shell; do
        if [ ! -d "$path" ]; then printf 'missing\t%s\n' "$path"; continue; fi
        if [ "$path" = ../spiral-app-shell ]; then files=$(checkout_files "$path" "$path/" ios) || return 1
        else files=$(checkout_files "$path" "$path/") || return 1; fi
        printf '%s\n' "$files"
    done
    # The local version of the SDK project.yml names. Git ignores its folder, so its files go by their dates and sizes, the
    # framework and the bindings alike. A pin by URL is in the files above (project.yml, Package.resolved).
    components=$(sed -n 's|^    path: \(\.\./matrix-rust-components-swift.*\)$|\1|p' project.yml)
    if [ -n "$components" ]; then
        if [ -d "$components" ]; then
            find "$components" -type f ! -name .DS_Store -exec stat -f '%m %z%t%N' {} + | LC_ALL=C sort -t "$(printf '\t')" -k2
        else
            printf 'missing\t%s\n' "$components"
        fi
    fi
    printf '%s\tXcode\n' "$(xcodebuild -version | tr '\n' ' ')"
}

# What decides the build beside the files: the arguments, but not where it writes or how many cores it takes.
build_settings() {
    local skip=false argument
    for argument in ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}; do
        if [ "$skip" = true ]; then skip=false; continue; fi
        case "$argument" in
            -derivedDataPath | -jobs) skip=true ;;
            *) printf '%s ' "$argument" ;;
        esac
    done
}

build_test_products() { # name, scheme
    local products="$TEST_PRODUCTS/$1" start commit status
    # Gone first: a build that fails leaves nothing to test, not the tests of the one before it.
    rm -rf "${TEST_PRODUCTS:?}/${1:?}"
    mkdir -p "$products"
    build_inputs > "$products/inputs" || { echo "❌ Couldn't read what the build is made from" >&2; exit 1; }
    commit=$(git rev-parse --short=10 HEAD)
    [ -z "$(git status --porcelain)" ] || commit="$commit with uncommitted changes"

    echo "Building $2 at $commit for ${SIM_NAME}…"
    LOG=$(mktemp -t "spiral-build-$1")
    start=$(date +%s)
    set +e
    xcodebuild build-for-testing \
        -project ElementX.xcodeproj \
        -scheme "$2" \
        -destination "platform=iOS Simulator,id=$UDID" \
        -testProductsPath "$products/Tests.xctestproducts" \
        -skipPackagePluginValidation \
        -skipMacroValidation \
        ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} > "$LOG" 2>&1
    status=$?
    set -e
    if [ "$status" -ne 0 ]; then
        grep -E '(^|[^a-z])error: |\*\* TEST BUILD' "$LOG" | sort -u | head -30 || true
        echo "Full log: $LOG"
        echo "❌ $2 did not build (xcodebuild exit $status)"
        exit "$status"
    fi
    build_settings > "$products/settings"
    # Written last: without it there is no build to test.
    echo "$commit, $(date '+%Y-%m-%d %H:%M:%S')" > "$products/built-from"
    echo "Built in $(( $(date +%s) - start )) s. Log: $LOG"
}

# Refuses tests that aren't what the checkout holds now.
check_test_products() { # name
    local products="$TEST_PRODUCTS/$1" now changed
    if [ ! -f "$products/built-from" ]; then
        echo "❌ No finished build of these tests in $products: run without --no-build." >&2
        exit 1
    fi
    echo "Tests built from $(cat "$products/built-from")$(sed 's/^\(..*\)$/, with \1/' "$products/settings")"
    now=$(mktemp -t spiral-inputs)
    build_inputs > "$now" || { echo "❌ Couldn't read what the build is made from" >&2; exit 1; }
    changed=$(diff "$products/inputs" "$now" | awk -F '\t' '/^[<>]/ { print $2 }' | sort -u || true)
    rm -f "${now:?}"
    if [ -n "$changed" ]; then
        echo "❌ The sources aren't the ones the tests were built from; run without --no-build. Changed since:" >&2
        printf '%s\n' "$changed" | head -10 | sed 's/^/     /' >&2
        exit 1
    fi
    if [ "$(build_settings)" != "$(cat "$products/settings")" ]; then
        echo "❌ The tests were built with other settings (\"$(cat "$products/settings")\"); run without --no-build." >&2
        exit 1
    fi
}

# Runs what was built. Prints the failures and the totals; the callers judge STATUS and LOG.
run_test_products() { # name
    LOG=$(mktemp -t "spiral-$1-tests")
    set +e
    xcodebuild test-without-building \
        -testProductsPath "$TEST_PRODUCTS/$1/Tests.xctestproducts" \
        -destination "platform=iOS Simulator,id=$UDID" \
        -collect-test-diagnostics never \
        ${TEST_ARGS[@]+"${TEST_ARGS[@]}"} 2>&1 | tee "$LOG" \
        | grep -E '✘ Test .+ recorded an issue|Test run with|Restarting after|\*\* TEST|xcodebuild: error' | sort -u
    STATUS=${PIPESTATUS[0]}
    set -e
    # The fewest tests any test plan configuration ran.
    RAN=$(grep -oE "Test run with [0-9]+ tests?" "$LOG" | grep -oE "[0-9]+" | sort -n | head -1 || true)
}
