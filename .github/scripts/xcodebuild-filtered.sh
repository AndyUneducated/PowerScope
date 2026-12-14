#!/bin/bash
# Runs xcodebuild and prints only the lines matching a pattern, as the workflows always did.
# When the run fails, it also prints what that filter hides: compiler crashes ("Stack dump",
# "While emitting IR ...") and the failed build commands carry no "error:" line, so a
# failure used to leave nothing in the log to act on.
#
# Usage: xcodebuild-filtered.sh '<grep -E pattern>' <xcodebuild arguments...>
set -o pipefail

pattern="$1"
shift
log="$(mktemp)"

if xcodebuild "$@" 2>&1 | tee "$log" | grep -E "$pattern"; then
  exit 0
fi

echo "::group::Failure details (unfiltered xcodebuild output)"
grep -nE -A2 \
  "error|Stack dump|Please submit a bug report|^[0-9]+\.[[:space:]]+While |Assertion failed|Fatal error|failed with a nonzero exit code|The following build commands failed|Testing failed|\*\* .* FAILED \*\*" \
  "$log" | grep -v "com.apple.linkd" | cut -c1-500 | head -200
echo "::endgroup::"
echo "Last lines of the log:"
tail -15 "$log" | cut -c1-500
exit 1
