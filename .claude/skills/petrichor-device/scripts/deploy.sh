#!/usr/bin/env bash
# Build PetrichoriOS for a generic iOS device and install it on the connected
# iPhone through devicectl.
#
# The generic destination is the point: Xcode 26.6 cannot mount a Developer Disk
# Image for iOS 27 beta, so any destination naming the actual device fails before
# compiling. Signing and installation do not need the DDI, so this path works.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../../../.." && pwd)

configuration=Debug
launch=true
console=false
build_only=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)    configuration=Release ;;
    --no-launch)  launch=false ;;
    --console)    console=true ;;
    --build-only) build_only=true ;;
    -h|--help)    sed -n '2,9p' "$0"; exit 0 ;;
    *)            echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done

run() { echo "→ $*"; "$@"; }

t_start=$(date +%s)
device=""
if [[ "$build_only" == false ]]; then
  device=$("$here/device-id.sh")
  echo "Device: $device"
fi

# Share DerivedData and cloned SwiftPM packages across git worktrees so
# switching branches never recompiles GRDB from scratch, with a lock to prevent
# concurrent deploys from clobbering each other's build products.
dd_dir="${PETRICHOR_IOS_DERIVED_DATA:-$HOME/Library/Caches/Petrichor/DerivedData-iOS}"
spm_dir="${PETRICHOR_SPM_CACHE:-$HOME/Library/Caches/Petrichor/spm}"
mkdir -p "$dd_dir" "$spm_dir"

lock_dir="$dd_dir.lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
  holder=$(cat "$lock_dir/pid" 2>/dev/null || echo "unknown")
  echo "Another iOS deploy is holding $lock_dir (pid=$holder); wait for it or remove the stale lock." >&2
  exit 1
fi
echo "$$" > "$lock_dir/pid"
trap 'rm -rf "$lock_dir"' EXIT

cd "$repo"

build_args=(
  -project Petrichor.xcodeproj
  -scheme PetrichoriOS
  -destination 'generic/platform=iOS'
  -configuration "$configuration"
  -clonedSourcePackagesDirPath "$spm_dir"
  -derivedDataPath "$dd_dir"
  -allowProvisioningUpdates
  ARCHS=arm64
  ONLY_ACTIVE_ARCH=YES
)

# Keep --release faithful to production (wholemodule + dSYM) so on-device perf
# checks match what ships; apply fast Debug-only flags only in Debug builds.
if [[ "$configuration" == Debug ]]; then
  build_args+=(ENABLE_DEBUG_DYLIB=NO DEBUG_INFORMATION_FORMAT=dwarf)
fi

if command -v xcbeautify >/dev/null 2>&1; then
  echo "→ xcodebuild ${build_args[*]} build"
  set -o pipefail
  xcodebuild "${build_args[@]}" build | xcbeautify
else
  run xcodebuild "${build_args[@]}" build
fi
t_build=$(date +%s)

app="$dd_dir/Build/Products/${configuration}-iphoneos/Petrichor.app"
[[ -d "$app" ]] || { echo "Built product not found at $app" >&2; exit 1; }

bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")

if [[ "$build_only" == true ]]; then
  echo "✅ Built $bundle_id ($app) in $((t_build - t_start))s"
  exit 0
fi

run xcrun devicectl device install app --device "$device" "$app"
t_install=$(date +%s)

if [[ "$launch" == true ]]; then
  args=(--device "$device" --terminate-existing)
  [[ "$console" == true ]] && args+=(--console)
  run xcrun devicectl device process launch "${args[@]}" "$bundle_id"
fi

t_end=$(date +%s)
echo "✅ Deployed $bundle_id in $((t_end - t_start))s (build $((t_build - t_start))s, install $((t_install - t_build))s)"
