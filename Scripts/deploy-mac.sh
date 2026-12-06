#!/usr/bin/env bash
# Fast incremental arm64 build and install of Petrichor for macOS into
# /Applications/Petrichor.app (no DMG, no notarization, shared cache across
# git worktrees).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/.." && pwd)

configuration=Release
app_name="Petrichor.app"
bundle_id="org.Petrichor"
dest=""
launch=true
wholemodule=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)       configuration=Debug; app_name="Petrichor Dev.app"; bundle_id="org.Petrichor.debug" ;;
    --dev)         configuration=Dev; app_name="Petrichor Dev.app"; bundle_id="org.Petrichor.debug" ;;
    --dest)        dest="$2"; shift ;;
    --no-launch)   launch=false ;;
    --wholemodule) wholemodule=true ;;
    -h|--help)     sed -n '2,5p' "$0"; exit 0 ;;
    *)             echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done

dest="${dest:-/Applications/$app_name}"
dd_dir="${PETRICHOR_MAC_DERIVED_DATA:-$HOME/Library/Caches/Petrichor/DerivedData-macOS}"
spm_dir="${PETRICHOR_SPM_CACHE:-$HOME/Library/Caches/Petrichor/spm}"
team_id="${PETRICHOR_TEAM_ID:-DQFRVE6G9U}"
sign_identity="${PETRICHOR_SIGN_IDENTITY:-Apple Development}"

mkdir -p "$dd_dir" "$spm_dir"
cd "$repo"

if [[ ! -f Configuration/Secrets.xcconfig ]]; then
  echo "⚠️  Configuration/Secrets.xcconfig is absent in this checkout; online keys will be blank." >&2
fi

t_start=$(date +%s)

build_args=(
  -project Petrichor.xcodeproj
  -scheme Petrichor
  -configuration "$configuration"
  -destination 'platform=macOS'
  -clonedSourcePackagesDirPath "$spm_dir"
  -derivedDataPath "$dd_dir"
  ARCHS=arm64
  ONLY_ACTIVE_ARCH=YES
  ENABLE_DEBUG_DYLIB=NO
  DEBUG_INFORMATION_FORMAT=dwarf
  CODE_SIGN_STYLE=Automatic
  CODE_SIGN_IDENTITY="$sign_identity"
  DEVELOPMENT_TEAM="$team_id"
  CODE_SIGNING_REQUIRED=YES
  CODE_SIGNING_ALLOWED=YES
  ENABLE_HARDENED_RUNTIME=YES
)

if [[ "$wholemodule" == false ]]; then
  build_args+=(SWIFT_COMPILATION_MODE=incremental)
fi

echo "→ Building Petrichor ($configuration, arm64) into $dd_dir"
if command -v xcbeautify >/dev/null 2>&1; then
  set -o pipefail
  xcodebuild "${build_args[@]}" build | xcbeautify
else
  xcodebuild "${build_args[@]}" build
fi
t_build=$(date +%s)

built_app="$dd_dir/Build/Products/$configuration/$app_name"
[[ -d "$built_app" ]] || { echo "Built app not found at $built_app" >&2; exit 1; }

codesign --verify --deep --strict "$built_app"

if [[ "$dest" == "/Applications/$app_name" ]] && pgrep -x "${app_name%.app}" >/dev/null 2>&1; then
  echo "→ Quitting running ${app_name%.app}"
  osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x "${app_name%.app}" >/dev/null 2>&1 || break
    sleep 0.5
  done
  if [[ "$dest" == "/Applications/$app_name" ]] && pgrep -x "${app_name%.app}" >/dev/null 2>&1; then
    pkill -x "${app_name%.app}" || true
    sleep 0.5
  fi
fi

dest_dir=$(dirname "$dest")
dest_base=$(basename "$dest")
stage="$dest_dir/.${dest_base}.staging.$$"
backup="$dest_dir/.${dest_base}.backup.$$"

cleanup() {
  rm -rf "$stage"
}
trap cleanup EXIT

echo "→ Installing to $dest"
ditto "$built_app" "$stage"
codesign --verify --deep --strict "$stage"

if [[ -d "$dest" ]]; then
  mv "$dest" "$backup"
fi

if mv "$stage" "$dest"; then
  rm -rf "$backup"
else
  if [[ -d "$backup" ]]; then
    mv "$backup" "$dest" || true
  fi
  echo "Failed to swap $dest" >&2
  exit 1
fi

if [[ "$launch" == true ]]; then
  echo "→ Launching $dest"
  open "$dest"
fi

t_end=$(date +%s)
echo "✅ Updated $dest in $((t_end - t_start))s (build $((t_build - t_start))s, install $((t_end - t_build))s)"
