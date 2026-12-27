#!/bin/bash
# Build a Release app, bundle libmpv and its dependencies, verify rpaths/minos/entitlements,
# and create a signed + notarized DMG (or an explicit ad-hoc local test DMG with SIGN_ID="-").
#
# Needs: Xcode, `brew install mpv dylibbundler`.
# For public distribution: a Developer ID Application certificate and a notarytool profile
# created with `xcrun notarytool store-credentials`.
#
# Usage (signed & notarized):
#   SIGN_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=aurora Tools/Package-DMG.sh
# Usage (unsigned/ad-hoc local test only; Gatekeeper will warn on other Macs):
#   SIGN_ID="-" ALLOW_NEWER_DYLIB_MINOS=1 Tools/Package-DMG.sh
set -euo pipefail

: "${SIGN_ID:?Set SIGN_ID (Developer ID Application identity, or '-' for ad-hoc local testing)}"
SKIP_NOTARIZE="${SKIP_NOTARIZE:-0}"
ALLOW_NEWER_DYLIB_MINOS="${ALLOW_NEWER_DYLIB_MINOS:-0}"
TARGET_MACOS="${MACOSX_DEPLOYMENT_TARGET:-}"

IS_ADHOC=0
if [[ "$SIGN_ID" == "-" ]]; then
  IS_ADHOC=1
  SKIP_NOTARIZE=1
elif [[ "$SKIP_NOTARIZE" != "1" ]]; then
  : "${NOTARY_PROFILE:?Set NOTARY_PROFILE (or SKIP_NOTARIZE=1)}"
fi

cd "$(dirname "$0")/.."
REPO_ROOT="$(cd .. && pwd)"

for tool in xcodebuild dylibbundler otool vtool install_name_tool codesign hdiutil ditto python3; do
  command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 1; }
done

OUT="$(mktemp -d)"
XCODEBUILD_ARGS=(
  -project Aurora.xcodeproj -scheme Aurora-Release -configuration Release
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$OUT/dd"
)
if [[ -n "$TARGET_MACOS" ]]; then
  XCODEBUILD_ARGS+=("MACOSX_DEPLOYMENT_TARGET=$TARGET_MACOS")
fi
xcodebuild "${XCODEBUILD_ARGS[@]}" clean build
APP="$OUT/dd/Build/Products/Release/Aurora.app"
BIN="$APP/Contents/MacOS/Aurora"
FRAMEWORKS="$APP/Contents/Frameworks"

mkdir -p "$FRAMEWORKS"
dylibbundler -od -b -x "$BIN" -d "$FRAMEWORKS" -p @executable_path/../Frameworks/

# Strip /opt/homebrew and escaping relative LC_RPATH entries, and deduplicate remaining rpaths
# (dylibbundler can insert duplicate @executable_path/../Frameworks/ entries, which makes dyld abort).
shopt -s nullglob
TARGETS=("$BIN" "$FRAMEWORKS"/*.dylib)
shopt -u nullglob

clean_rpaths() {
  local target="$1"
  local seen=""
  while IFS= read -r rpath; do
    [[ -z "$rpath" ]] && continue
    if [[ "$rpath" == /opt/homebrew* || "$rpath" == @loader_path/..* ]]; then
      install_name_tool -delete_rpath "$rpath" "$target"
    elif [[ "$seen" == *$'\n'"$rpath"$'\n'* ]]; then
      install_name_tool -delete_rpath "$rpath" "$target"
    else
      seen+=$'\n'"$rpath"$'\n'
    fi
  done < <(otool -l "$target" | awk '/cmd LC_RPATH/{getline; getline; sub(/^[[:space:]]*path /, ""); sub(/ \(offset .*/, ""); print}')
}

for target in "${TARGETS[@]}"; do
  clean_rpaths "$target"
done

# Fail if any /opt/homebrew dependency path, /opt/homebrew LC_RPATH, escaping @loader_path/.. rpath,
# or duplicate LC_RPATH remains.
if otool -L "${TARGETS[@]}" | grep -q '/opt/homebrew'; then
  echo "ERROR: /opt/homebrew load paths remain in the bundle:" >&2
  otool -L "${TARGETS[@]}" | grep -n '/opt/homebrew' >&2
  exit 1
fi
for target in "${TARGETS[@]}"; do
  if otool -l "$target" | awk '/cmd LC_RPATH/{getline; getline; print}' | grep -qE '/opt/homebrew|@loader_path/\.\.'; then
    echo "ERROR: Disallowed LC_RPATH remains in $target:" >&2
    otool -l "$target" | awk '/cmd LC_RPATH/{getline; getline; print}' >&2
    exit 1
  fi
  dups="$(otool -l "$target" | awk '/cmd LC_RPATH/{getline; getline; sub(/^[[:space:]]*path /, ""); sub(/ \(offset .*/, ""); print}' | sort | uniq -d)"
  if [[ -n "$dups" ]]; then
    echo "ERROR: Duplicate LC_RPATH remains in $target: $dups" >&2
    exit 1
  fi
done

# Verify minimum macOS version of every bundled dylib against the app binary. Never patch headers.
APP_MINOS="$(vtool -show-build "$BIN" | awk '/^[[:space:]]*minos /{print $2; exit}')"
if [[ -z "$APP_MINOS" ]]; then
  echo "ERROR: Could not determine minos for $BIN" >&2
  exit 1
fi

NEWER_DYLIBS=()
for lib in "$FRAMEWORKS"/*.dylib; do
  [[ -e "$lib" ]] || continue
  LIB_MINOS="$(vtool -show-build "$lib" | awk '/^[[:space:]]*minos /{print $2; exit}')"
  if [[ -z "$LIB_MINOS" ]]; then
    echo "WARNING: Could not read minos for $(basename "$lib")" >&2
    continue
  fi
  if python3 -c "import sys; a=tuple(int(x) for x in sys.argv[1].split('.')); b=tuple(int(x) for x in sys.argv[2].split('.')); sys.exit(0 if b > a else 1)" "$APP_MINOS" "$LIB_MINOS"; then
    NEWER_DYLIBS+=("$(basename "$lib") (minos $LIB_MINOS > app $APP_MINOS)")
  fi
done

if (( ${#NEWER_DYLIBS[@]} > 0 )); then
  echo "Minimum macOS mismatch detected (app minos $APP_MINOS):" >&2
  printf '  - %s\n' "${NEWER_DYLIBS[@]}" >&2
  if [[ "$ALLOW_NEWER_DYLIB_MINOS" != "1" ]]; then
    echo "ERROR: Rebuild dependencies for macOS $APP_MINOS, raise MACOSX_DEPLOYMENT_TARGET, or pass ALLOW_NEWER_DYLIB_MINOS=1 for local testing only." >&2
    exit 1
  fi
  echo "WARNING: Continuing because ALLOW_NEWER_DYLIB_MINOS=1; this DMG will NOT run on macOS $APP_MINOS." >&2
fi

# Sign inside out. Re-signing with our entitlements file drops get-task-allow.
# Ad-hoc signatures have no Team ID, so enabling Hardened Runtime Library Validation
# causes dyld to reject bundled dylibs; match Xcode and disable --options runtime for ad-hoc only.
if (( IS_ADHOC )); then
  CODESIGN_ARGS=(--force --sign "$SIGN_ID" --timestamp=none)
else
  CODESIGN_ARGS=(--force --options runtime --sign "$SIGN_ID" --timestamp)
fi

for lib in "$FRAMEWORKS"/*.dylib; do
  [[ -e "$lib" ]] || continue
  codesign "${CODESIGN_ARGS[@]}" "$lib"
done
codesign "${CODESIGN_ARGS[@]}" --entitlements App/Resources/Aurora.entitlements "$APP"
codesign --verify --deep --strict "$APP"

if (( ! IS_ADHOC )); then
  if codesign -d --entitlements - "$APP" 2>&1 | grep -q 'get-task-allow'; then
    echo "ERROR: get-task-allow entitlement is still present in Release build." >&2
    exit 1
  fi
fi

mkdir "$OUT/dmg"
ditto "$APP" "$OUT/dmg/Aurora.app"
ln -s /Applications "$OUT/dmg/Applications"
if [[ -f "$REPO_ROOT/LICENSE" ]]; then
  cp "$REPO_ROOT/LICENSE" "$OUT/dmg/LICENSE"
fi
if [[ -f "$REPO_ROOT/THIRD_PARTY_LICENSES.md" ]]; then
  cp "$REPO_ROOT/THIRD_PARTY_LICENSES.md" "$OUT/dmg/THIRD_PARTY_LICENSES.md"
elif [[ -f "$REPO_ROOT/08_REFERENCES/THIRD_PARTY_LICENSES.md" ]]; then
  cp "$REPO_ROOT/08_REFERENCES/THIRD_PARTY_LICENSES.md" "$OUT/dmg/THIRD_PARTY_LICENSES.md"
fi

hdiutil create -volname Aurora -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/Aurora.dmg"

if (( IS_ADHOC )); then
  echo "WARNING: Ad-hoc/unsigned DMG created (not notarized). macOS Gatekeeper will warn on other Macs." >&2
  echo "Done (ad-hoc local test DMG): $OUT/Aurora.dmg"
  exit 0
fi

codesign --timestamp --sign "$SIGN_ID" "$OUT/Aurora.dmg"
if [[ "$SKIP_NOTARIZE" == "1" ]]; then
  echo "WARNING: SKIP_NOTARIZE=1 set; DMG is signed but NOT notarized or stapled." >&2
  echo "Done (signed, unnotarized): $OUT/Aurora.dmg"
  exit 0
fi

xcrun notarytool submit "$OUT/Aurora.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$OUT/Aurora.dmg"
spctl -a -vv --type open --context context:primary-signature "$OUT/Aurora.dmg"
echo "Done (signed, notarized, stapled): $OUT/Aurora.dmg"
