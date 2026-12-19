#!/bin/bash
# Runs xcodebuild and, when it fails, posts the compiler errors as annotations
# and on the run's summary page, which anyone can read on a public repository.
set -uo pipefail
LOG="${XCBUILD_LOG:-xcodebuild.log}"
xcodebuild "$@" > "$LOG" 2>&1
status=$?
grep -E "(error|warning): |BUILD (SUCCEEDED|FAILED)|\*\* " "$LOG" | grep -v "warning: " | tail -60 || true
if [ $status -ne 0 ]; then
  {
    echo "### xcodebuild failed"
    echo '```'
    grep -E "error: |Command .* failed|returned non-zero" "$LOG" | sort -u | head -60
    echo '```'
    echo '<details><summary>Last 80 lines</summary>'
    echo
    echo '```'
    tail -80 "$LOG"
    echo '```'
    echo '</details>'
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  grep -E "error: " "$LOG" | sort -u | head -40 | while IFS= read -r line; do
    msg=${line//'%'/'%25'}
    echo "::error title=xcodebuild::${msg}"
  done
  if ! grep -q "error: " "$LOG"; then
    tail -30 "$LOG" | while IFS= read -r line; do echo "::error title=xcodebuild tail::${line//'%'/'%25'}"; done
  fi
fi
exit $status
