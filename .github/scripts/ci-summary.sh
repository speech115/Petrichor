#!/usr/bin/env bash
# CI Summary for .github/workflows/ci.yml: the single required status.
#
# Reads the needs.*.result values and the `changes` flags from the
# environment. A macOS-runner job must succeed when its platform is affected
# and must skip when not: a skip with the platform affected means a broken
# filter, a run with it unaffected means the flags and the job conditions
# disagree. Release Build Check runs on pushes to main/tags and is skipped on
# PRs and manual dispatches. Benchmark (iOS) never gates: it must skip when
# `perf` is false (every PR), and when it runs a failure is a warning.
set -u

fail() {
  echo "::error::$1"
  exit 1
}

# expect <job> <result> <true|false>
expect() {
  if [ "$3" = "true" ]; then
    [ "$2" = "success" ] || fail "$1: $2, but its platform is affected"
  else
    [ "$2" = "skipped" ] || fail "$1: $2, but its platform is not affected"
  fi
}

echo "changes=$CHANGES_RESULT macos=$MACOS ios=$IOS perf=$PERF"
echo "lint=$LINT_RESULT actionlint=$ACTIONLINT_RESULT invariants=$INVARIANTS_RESULT"
echo "build-analyze=$BUILD_RESULT release-build=$RELEASE_RESULT ios-build=$IOS_BUILD_RESULT ios-unit=$IOS_UNIT_RESULT ios-ui=$IOS_UI_RESULT perf=$PERF_RESULT"

[ "$CHANGES_RESULT" = "success" ] || fail "Detect changes: $CHANGES_RESULT"
[ "$LINT_RESULT" = "success" ] || fail "SwiftLint: $LINT_RESULT"
[ "$ACTIONLINT_RESULT" = "success" ] || fail "Workflow Lint: $ACTIONLINT_RESULT"
[ "$INVARIANTS_RESULT" = "success" ] || fail "Architectural Invariants: $INVARIANTS_RESULT"
case "$MACOS:$IOS" in
  true:true | true:false | false:true | false:false) ;;
  *) fail "Detect changes gave no platform flags (macos='$MACOS' ios='$IOS')" ;;
esac

expect "Build & Analyze" "$BUILD_RESULT" "$MACOS"
if [ "$EVENT" = "push" ]; then
  expect "Release Build Check" "$RELEASE_RESULT" "$MACOS"
else
  expect "Release Build Check" "$RELEASE_RESULT" false
fi
expect "iOS Build & Warnings" "$IOS_BUILD_RESULT" "$IOS"
expect "iOS Unit Tests" "$IOS_UNIT_RESULT" "$IOS"
expect "iOS UI Tests" "$IOS_UI_RESULT" "$IOS"
if [ "$PERF" = "true" ]; then
  [ "$PERF_RESULT" = "success" ] || echo "::warning::Benchmark (iOS): $PERF_RESULT (a signal, not a gate; see its job summary)"
else
  expect "Benchmark (iOS)" "$PERF_RESULT" false
fi
echo "All required checks passed for macos=$MACOS ios=$IOS ✅"
