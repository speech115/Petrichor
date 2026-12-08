#!/usr/bin/env bash
# Single serialized local entrypoint for Petrichor builds, tests, worktree slots,
# and refactor manifests. Keeps a shared SwiftPM checkout cache, deterministic
# warm DerivedData per checkout/slot, and lockf serialization so concurrent agents
# cannot thrash CPU/RAM or boot duplicate simulators.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: Scripts/xc.sh <command> [args...]

Commands:
  test-core [args...]       Run SwiftPM tests in Packages/PetrichorCore (1-2s, no Xcode)
  test-mac [args...]        Run native macOS unit tests (PetrichorTests, no simulator)
  build-mac [args...]       Build macOS app target (Petrichor)
  build-ios [args...]       Build iOS app target (PetrichoriOS) for shared simulator
  test-ios [args...]        Run iOS unit tests on shared simulator (build-for-testing + lockf sim)
  slot <1|2|3> <ref>        Create or reuse a fixed-path warm worktree slot
  manifest [args...]        Run Scripts/refactor-manifest.py

Env overrides:
  PETRICHOR_CACHE_ROOT      Default: ~/Library/Caches/Petrichor
  PETRICHOR_SPM_CACHE       Default: $PETRICHOR_CACHE_ROOT/spm
  PETRICHOR_SIM_NAME        Default: iPhone 18 Pro Max
  PETRICHOR_XC_JOBS         Default: 6
EOF
}

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 2
fi

cmd="$1"
shift

case "$cmd" in
  -h|--help|help)
    usage
    exit 0
    ;;
esac

repo_root="$(git rev-parse --show-toplevel)"
cache_root="${PETRICHOR_CACHE_ROOT:-$HOME/Library/Caches/Petrichor}"
spm_dir="${PETRICHOR_SPM_CACHE:-$cache_root/spm}"
sim_name="${PETRICHOR_SIM_NAME:-iPhone 18 Pro Max}"
jobs="${PETRICHOR_XC_JOBS:-6}"

mkdir -p "$cache_root" "$spm_dir"

if [[ "$repo_root" == "$cache_root/slots/slot-"* ]]; then
  slot_id="$(basename "$repo_root")"
elif [[ -d "$repo_root/.git" ]]; then
  slot_id="main"
else
  path_hash="$(printf '%s' "$repo_root" | shasum -a 256 | cut -c1-8)"
  slot_id="$(basename "$repo_root")-$path_hash"
fi

dd_mac="$cache_root/dd-${slot_id}-macOS"
dd_ios="$cache_root/dd-${slot_id}-iOS"
build_lock="$cache_root/build.lock"
sim_lock="$cache_root/sim.lock"

git_dir="$(git -C "$repo_root" rev-parse --git-dir)"
if [[ "$git_dir" != /* ]]; then
  git_dir="$repo_root/$git_dir"
fi
stamp_file="$git_dir/petrichor-last-build"

write_stamp() {
  date +%s > "$stamp_file"
}

xc_common=(
  -project "$repo_root/Petrichor.xcodeproj"
  -clonedSourcePackagesDirPath "$spm_dir"
  -skipPackagePluginValidation
  -skipMacroValidation
  -jobs "$jobs"
  ONLY_ACTIVE_ARCH=YES
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGN_IDENTITY=-
)

run_locked_build() {
  /usr/bin/lockf -k "$build_lock" xcodebuild "$@"
}

run_locked_sim_test() {
  /usr/bin/lockf -k "$sim_lock" xcodebuild "$@"
}

case "$cmd" in
  test-core)
    exec swift test \
      --package-path "$repo_root/Packages/PetrichorCore" \
      --scratch-path "$cache_root/spm-core-build" \
      "$@"
    ;;

  build-mac)
    run_locked_build build \
      -scheme Petrichor \
      -destination 'platform=macOS' \
      -derivedDataPath "$dd_mac" \
      "${xc_common[@]}" \
      "$@"
    write_stamp
    ;;

  test-mac)
    run_locked_build test \
      -scheme Petrichor \
      -destination 'platform=macOS' \
      -derivedDataPath "$dd_mac" \
      "${xc_common[@]}" \
      "$@"
    write_stamp
    ;;

  build-ios)
    run_locked_build build \
      -scheme PetrichoriOS \
      -destination "platform=iOS Simulator,name=$sim_name" \
      -derivedDataPath "$dd_ios" \
      "${xc_common[@]}" \
      "$@"
    write_stamp
    ;;

  test-ios)
    test_filter_args=("$@")
    has_filter=false
    for arg in "$@"; do
      case "$arg" in
        -only-testing:*|-skip-testing:*)
          has_filter=true
          break
          ;;
      esac
    done
    if [[ "$has_filter" == false ]]; then
      test_filter_args=(-only-testing:PetrichoriOSTests "${test_filter_args[@]}")
    fi

    run_locked_build build-for-testing \
      -scheme PetrichoriOS \
      -destination "platform=iOS Simulator,name=$sim_name" \
      -derivedDataPath "$dd_ios" \
      "${xc_common[@]}" \
      "${test_filter_args[@]}"

    run_locked_sim_test test-without-building \
      -scheme PetrichoriOS \
      -destination "platform=iOS Simulator,name=$sim_name" \
      -derivedDataPath "$dd_ios" \
      "${xc_common[@]}" \
      "${test_filter_args[@]}"
    write_stamp
    ;;

  slot)
    if [[ $# -ne 2 ]]; then
      echo "Usage: Scripts/xc.sh slot <1|2|3> <ref-or-branch>" >&2
      exit 2
    fi
    slot_num="$1"
    ref="$2"
    case "$slot_num" in
      1|2|3) ;;
      *)
        echo "Invalid slot '$slot_num' (expected 1, 2, or 3)." >&2
        exit 2
        ;;
    esac
    slot_dir="$cache_root/slots/slot-$slot_num"
    mkdir -p "$cache_root/slots"

    if [[ -d "$slot_dir" ]]; then
      if [[ -n "$(git -C "$slot_dir" status --porcelain)" ]]; then
        echo "Refusing to reuse $slot_dir: worktree has uncommitted changes." >&2
        exit 1
      fi
      git -C "$repo_root" fetch -q origin main || true
      if git -C "$slot_dir" rev-parse --verify --quiet "$ref" >/dev/null; then
        git -C "$slot_dir" checkout -q "$ref"
      else
        git -C "$slot_dir" checkout -q -b "$ref" origin/main
      fi
    else
      git -C "$repo_root" fetch -q origin main || true
      if git -C "$repo_root" rev-parse --verify --quiet "$ref" >/dev/null; then
        git -C "$repo_root" worktree add -q "$slot_dir" "$ref"
      else
        git -C "$repo_root" worktree add -q -b "$ref" "$slot_dir" origin/main
      fi
    fi
    echo "$slot_dir"
    ;;

  manifest)
    exec python3 "$repo_root/Scripts/refactor-manifest.py" "$@"
    ;;

  *)
    echo "Unknown command: $cmd" >&2
    usage >&2
    exit 2
    ;;
esac
