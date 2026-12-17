#!/usr/bin/env bash
# Wrapper around xcodebuild that treats the log content as the source of truth,
# not the process exit code.
#
# Why: xcodebuild is known to exit 0 even when compilation fails, when test cases
# fail, or when the log contains "** BUILD FAILED **" / "** TEST FAILED **".
# Relying on exit status alone causes `make test` (which chains build-ios →
# build-catalyst → build-tvos → test-unit) to keep running past real failures.
#
# Behavior:
#   1. Run `xcodebuild "$@"` under `script` so it still sees a PTY.
#   2. Normalize the captured transcript into a plain-text log.
#   2.5 Drop the known Xcode 26 Catalyst Metal-toolchain linker warning.
#   3. Replay the normalized log through xcbeautify when available.
#   4. Scan the log for error markers. If any are found, or the xcodebuild
#      invocation itself exited non-zero, exit with a non-zero status so make
#      halts the chain. macOS system-log lines that the test host prints for
#      accessibility bundles missing from the OS are not build errors and are
#      skipped by the scan (they stay in the printed log).
#   5. On failure, print the error lines and the failed or crashed tests,
#      which xcbeautify leaves out of the replayed log.
#
# Usage:
#   run_xcodebuild.sh <xcodebuild arguments...>
#   run_xcodebuild.sh --scan-log <log file>   Only normalize and scan an
#                                             existing log; exit 1 on errors.
#
# Env:
#   XCBUILD_LABEL  Optional label (e.g. "build-ios") used in failure messages.

set -u -o pipefail

LABEL="${XCBUILD_LABEL:-xcodebuild}"

# Patterns that must never appear in a successful log.
#   - "** BUILD FAILED **", "** TEST FAILED **", "** ARCHIVE FAILED **"
#   - "error:" lines from clang/swiftc/ld (preceded by space after file:line:col:
#     or at start of line)
ERR_RE='(^|[[:space:]])error:|^\*\* (BUILD|TEST|ARCHIVE|CLEAN|ANALYZE) FAILED \*\*|^Testing failed:|^Failing tests:'

# System-log lines that match ERR_RE but are not build or test failures.
#   - "<date> <time> MuseAmp[pid:tid] [AXLoading] Failed to load item ...
#     error: Error Domain=AXLoading ..." when an accessibility bundle such as
#     RealityFoundation or ScreenTimeUI is missing from /System/iOSSupport.
#   - The app's own log (AppLog, Dog's "* |<level>| <yyyy-MM-dd_HH-mm-ss>| ..."
#     lines), which the test host prints. Tests that feed the app bad input
#     on purpose (a dropped file that is not a playlist, MenuDragDropTests)
#     make it log the failure, and a message that quotes an NSError carries
#     "error:". A failing test still fails the run through xcodebuild's exit
#     status and "Failing tests:". Matched with grep -n's "<line>:" prefix.
IGNORED_ERR_RE='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+[+-][0-9]{4} [^[:space:]]+\[[0-9]+:[0-9]+\] \[AXLoading\] Failed to load item .* error: Error Domain=AXLoading |^[0-9]+:\* \|[a-z]+\| [0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}\| '

# Prints the "line:text" of every error line in the given log, or nothing.
error_lines() {
    grep -En "$ERR_RE" "$1" | grep -Ev "$IGNORED_ERR_RE" || true
}

# Prints what xcbeautify leaves out of a failed test run: the "Failing tests:"
# and "Testing failed:" blocks, which name each failed or crashed test, and the
# lines where the test host crashed and xcodebuild relaunched it.
failure_details() {
    awk '
        /^(Failing tests|Testing failed):$/ { block = 1; print; next }
        block && /^[[:space:]]*$/ { block = 0; next }
        block { print; next }
        /Restarting after unexpected exit|encountered an error \(|[Cc]rash(ed)? with signal|Test crashed/ { print }
    ' "$1"
}

RAW_LOG=$(mktemp -t "museamp-${LABEL//\//_}.raw.XXXXXX.log")
LOG=$(mktemp -t "museamp-${LABEL//\//_}.XXXXXX.log")
trap 'rm -f "$RAW_LOG" "$LOG"' EXIT

ARGS=("$@")
WORKSPACE_PATH=""
PROJECT_PATH=""

select_xcode_container() {
    local filtered=()
    local i=0

    while [ $i -lt ${#ARGS[@]} ]; do
        case "${ARGS[$i]}" in
            -workspace)
                if [ $((i + 1)) -lt ${#ARGS[@]} ]; then
                    WORKSPACE_PATH="${ARGS[$((i + 1))]}"
                fi
                i=$((i + 2))
                ;;
            -project)
                if [ $((i + 1)) -lt ${#ARGS[@]} ]; then
                    PROJECT_PATH="${ARGS[$((i + 1))]}"
                fi
                i=$((i + 2))
                ;;
            *)
                filtered+=("${ARGS[$i]}")
                i=$((i + 1))
                ;;
        esac
    done

    if [ -n "$WORKSPACE_PATH" ] && [ -d "$WORKSPACE_PATH" ] && [ -f "$WORKSPACE_PATH/contents.xcworkspacedata" ]; then
        ARGS=(-workspace "$WORKSPACE_PATH" "${filtered[@]}")
        return
    fi

    if [ -n "$PROJECT_PATH" ]; then
        ARGS=(-project "$PROJECT_PATH" "${filtered[@]}")
        return
    fi

    ARGS=("${filtered[@]}")
}

capture_with_script() {
    if script -q "$RAW_LOG" xcodebuild "$@" >/dev/null 2>&1; then
        XC_STATUS=0
    else
        XC_STATUS=$?
    fi
}

capture_direct() {
    : >"$RAW_LOG"
    if xcodebuild "$@" >"$RAW_LOG" 2>&1; then
        XC_STATUS=0
    else
        XC_STATUS=$?
    fi
}

normalize_log() {
    perl -ne '
        s/\r/\n/g;
        s/\x08//g;
        s/\x04//g;
        # Concurrent stderr can cut the Process Instance Registry notice for linkd or contactsd at any character,
        # right before the next log timestamp. Strip only the cut-off notice, so the entry after it is still checked.
        BEGIN { @cut_notices = map { qq{Error Domain=NSCocoaErrorDomain Code=4097 "connection to service named com.apple.$_} } qw(linkd.autoShortcut contactsd.persistence); }
        s{^[^\n]*Unable to re-register with Process Instance Registry, error: (.*?)(?=[0-9]{4}-[0-9]{2}-[0-9]{2})}{my $cut = $1; (grep { index($_, $cut) == 0 } @cut_notices) ? "" : $&}gme;
        # When the Contacts store retries long enough, CoreData prints one block
        # (addPersistentStoreWithType ... 4097, or 134060 on CI, then userInfo, storeType, URL).
        # The block is held and dropped only if it names contactsd or the
        # AddressBook store; any other CoreData block prints as it was.
        if (@held) {
            if (m{CoreData: (?:error|warning|annotation): }) { push @held, $_; next; }
            print @held unless join("", @held) =~ m{com\.apple\.contactsd|AddressBook};
            @held = ();
        }
        if (m{CoreData: error: addPersistentStoreWithType:configuration:URL:options:error: returned error NSCocoaErrorDomain \((?:4097|134060)\)}) { push @held, $_; next; }
        next if m{Metal\.xctoolchain/usr/lib/swift/maccatalyst};
        next if m{CoreData: error: Failed to create NSXPCConnection};
        # The test host reaching for the Contacts store on a Mac where contactsd is unreachable (headless workers).
        next if m{CoreData: error: (?:Unable to create token NSXPCConnection|NSXPCStoreConnectionManager failed to initialize any connections).*(?:com\.apple\.contactsd|AddressBook)};
        next if m{connection to service named com\.apple\.linkd\.autoShortcut};
        # SwiftPM falls back to a direct fetch when two fetches race on its shared repository cache
        # (for example "commit-graph-chain.lock" vanishing mid-copy). A real failure still prints its own error line.
        next if m{^skipping cache due to an error: };
        print;
        END { print @held unless join("", @held) =~ m{com\.apple\.contactsd|AddressBook}; }
    ' "$1" >"$2"
}

if [ "${1:-}" = "--scan-log" ]; then
    if [ $# -ne 2 ] || [ ! -f "$2" ]; then
        echo "usage: $0 --scan-log <log file>" >&2
        exit 2
    fi
    normalize_log "$2" "$LOG"
    SCAN_ERRORS=$(error_lines "$LOG")
    if [ -n "$SCAN_ERRORS" ]; then
        echo "❌ [$LABEL] errors in $2:" >&2
        printf '%s\n' "$SCAN_ERRORS" | head -40 >&2
        exit 1
    fi
    echo "[$LABEL] no errors in $2"
    exit 0
fi

select_xcode_container

capture_direct "${ARGS[@]}"
normalize_log "$RAW_LOG" "$LOG"

if [ "${XCBUILD_FORCE_PTY:-0}" = "1" ] && grep -F "is not a workspace file" "$LOG" >/dev/null 2>&1; then
    capture_with_script "${ARGS[@]}"
    normalize_log "$RAW_LOG" "$LOG"
fi

if [ -n "$PROJECT_PATH" ] && grep -F "is not a workspace file" "$LOG" >/dev/null 2>&1; then
    filtered_args=()
    i=0
    while [ $i -lt ${#ARGS[@]} ]; do
        if [ "${ARGS[$i]}" = "-workspace" ]; then
            i=$((i + 2))
            continue
        fi
        filtered_args+=("${ARGS[$i]}")
        i=$((i + 1))
    done
    ARGS=(-project "$PROJECT_PATH" "${filtered_args[@]}")
    capture_direct "${ARGS[@]}"
    normalize_log "$RAW_LOG" "$LOG"
fi

if command -v xcbeautify >/dev/null 2>&1; then
    xcbeautify --disable-colored-output --disable-logging <"$LOG"
else
    cat "$LOG"
fi

ERROR_LINES=$(error_lines "$LOG")
FOUND_ERRORS=0
if [ -n "$ERROR_LINES" ]; then
    FOUND_ERRORS=1
fi

if [ "$XC_STATUS" -ne 0 ] || [ "$FOUND_ERRORS" -ne 0 ]; then
    echo "" >&2
    echo "❌ [$LABEL] xcodebuild failed (exit=$XC_STATUS, errors_in_log=$FOUND_ERRORS)" >&2
    if [ "$FOUND_ERRORS" -ne 0 ]; then
        echo "---- first 40 error lines from log ----" >&2
        printf '%s\n' "$ERROR_LINES" | head -40 >&2
        echo "---------------------------------------" >&2
    fi
    DETAILS=$(failure_details "$LOG")
    if [ -n "$DETAILS" ]; then
        echo "---- failed and crashed tests ----" >&2
        printf '%s\n' "$DETAILS" | head -80 >&2
        echo "----------------------------------" >&2
    fi
    # Prefer propagating the original xcodebuild exit status when it's non-zero;
    # otherwise fail with 1 because the log says the run is bad.
    if [ "$XC_STATUS" -ne 0 ]; then
        exit "$XC_STATUS"
    fi
    exit 1
fi
