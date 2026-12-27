#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

xcodebuild -project Aurora.xcodeproj -scheme Aurora-Dev -configuration Debug -destination 'platform=macOS,arch=arm64' build

SETTINGS="$(xcodebuild -project Aurora.xcodeproj -scheme Aurora-Dev -configuration Debug -destination 'platform=macOS,arch=arm64' -showBuildSettings)"
TARGET_DIR="$(echo "$SETTINGS" | awk -F ' = ' '/^[[:space:]]*TARGET_BUILD_DIR = /{print $2; exit}')"
WRAPPER="$(echo "$SETTINGS" | awk -F ' = ' '/^[[:space:]]*WRAPPER_NAME = /{print $2; exit}')"
APP_PATH="$TARGET_DIR/$WRAPPER"

if [[ -z "$TARGET_DIR" || -z "$WRAPPER" || ! -d "$APP_PATH" ]]; then
  echo "Could not locate built AURORA app bundle at: $APP_PATH" >&2
  exit 1
fi

echo "Launching $APP_PATH..."
open "$APP_PATH"
