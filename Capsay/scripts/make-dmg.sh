#!/bin/zsh
# Makes build/Capsay.dmg, one file to share: Capsay, Ollama (copied from /Applications),
# a link to Applications, the Read Me and the license texts. Models download on first use.
#   scripts/make-dmg.sh             uses build/Capsay.app (run scripts/build-app.sh first)
#   NO_OLLAMA=1 scripts/make-dmg.sh leaves Ollama out (voice typing only, about 20 MB)
set -euo pipefail
cd "${0:A:h}/.."
[[ -d build/Capsay.app ]] || scripts/build-app.sh
STAGE=build/dmg
rm -rf "$STAGE" build/Capsay.dmg
mkdir -p "$STAGE"
ditto build/Capsay.app "$STAGE/Capsay.app"
if [[ -z "${NO_OLLAMA:-}" ]]; then
  [[ -d /Applications/Ollama.app ]] || { echo "Ollama.app isn't in /Applications."; exit 1; }
  ditto /Applications/Ollama.app "$STAGE/Ollama.app"
  codesign --verify --deep --strict "$STAGE/Ollama.app"
fi
ln -s /Applications "$STAGE/Applications"
cp "Resources/Read Me First.txt" "$STAGE/"
ditto Resources/Licenses "$STAGE/Licenses"
codesign --verify --deep --strict "$STAGE/Capsay.app"
hdiutil create -quiet -volname Capsay -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov build/Capsay.dmg
rm -rf "$STAGE"
echo "Made build/Capsay.dmg ($(du -h build/Capsay.dmg | cut -f1))"
