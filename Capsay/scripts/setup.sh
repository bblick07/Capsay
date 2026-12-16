#!/bin/zsh
# Builds Capsay, downloads the default models, and installs the app.
#   scripts/setup.sh                 build, download models, install to /Applications, open
#   scripts/setup.sh --no-install    build and download only
#   STT=whisperBaseEn CLEANUP=none scripts/setup.sh      choose models to prefetch
#     STT:     parakeetV3 (default) | whisperSmallEn | whisperBaseEn | bark3
#     CLEANUP: s1Mini (default) | qwen08 | none
set -euo pipefail
cd "${0:A:h}/.."

[[ "$(uname -m)" == arm64 ]] || { echo "Capsay needs an Apple Silicon Mac."; exit 1; }
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ]] || { echo "Capsay needs macOS 15 or later."; exit 1; }
xcrun --find swift >/dev/null 2>&1 || { echo "Install Xcode 26 or later first."; exit 1; }

scripts/build-app.sh

echo "Downloading models and preparing them for this Mac (once; a few minutes)..."
build/Capsay.app/Contents/MacOS/Capsay --download --stt "${STT:-parakeetV3}" --cleanup "${CLEANUP:-s1Mini}"

[[ "${1:-}" == "--no-install" ]] && exit 0
pkill -x Capsay 2>/dev/null && sleep 1 || true
rm -rf /Applications/Capsay.app
ditto build/Capsay.app /Applications/Capsay.app
open /Applications/Capsay.app
echo "Installed. Grant Microphone and Accessibility in the window that opens."
