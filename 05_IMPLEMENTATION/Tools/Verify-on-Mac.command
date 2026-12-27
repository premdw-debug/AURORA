#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo 'Use an Apple Silicon Mac with native Terminal and full Xcode.' >&2
  exit 1
fi
xcodebuild -version
swift --version
if [[ ! -r /opt/homebrew/include/mpv/client.h ]]; then
  echo 'The mpv headers are missing. See README.md for prerequisites.' >&2
  exit 1
fi
(cd Packages && swift test)
xcodebuild -project Aurora.xcodeproj -scheme Aurora-Dev -configuration Debug -destination 'platform=macOS,arch=arm64' clean build
xcodebuild -project Aurora.xcodeproj -scheme Aurora-Release -configuration Release -destination 'platform=macOS,arch=arm64' clean build
echo 'Package tests and both builds passed. Open Aurora.xcodeproj and run Aurora-Dev on My Mac.'
