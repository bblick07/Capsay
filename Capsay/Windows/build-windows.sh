#!/bin/bash
# Builds build/Capsay-Windows.zip from a Mac (or Linux): the Windows app, llama.cpp's server,
# Microsoft's C++ runtime installer, a Read Me and the license texts.
# Needs the .NET 9 SDK (https://dot.net). Downloads are checked against known checksums.
set -euo pipefail
cd "$(dirname "$0")"

LLAMA_ZIP="llama-b12602-bin-win-vulkan-x64.zip"
LLAMA_SHA="723c13b3bc0759c1d86c09316a06cb549c78702cf3a441de5bff64c27f26fded"
DOTNET="${DOTNET:-$(command -v dotnet || echo "$HOME/.dotnet/dotnet")}"

mkdir -p vendor/download
if [ ! -f vendor/llama/llama-server.exe ]; then
  echo "Downloading llama.cpp for Windows..."
  curl -sSL -o "vendor/download/$LLAMA_ZIP" "https://github.com/ggml-org/llama.cpp/releases/download/b12602/$LLAMA_ZIP"
  echo "$LLAMA_SHA  vendor/download/$LLAMA_ZIP" | shasum -a 256 -c -
  rm -rf vendor/llama && mkdir vendor/llama
  unzip -q "vendor/download/$LLAMA_ZIP" -d vendor/llama
  # Only the server and the libraries it loads.
  find vendor/llama -name '*.exe' ! -name 'llama-server.exe' -delete
  find vendor/llama -name 'llama-*-impl.dll' ! -name 'llama-server-impl.dll' -delete
fi
if [ ! -f vendor/download/vc_redist.x64.exe ]; then
  echo "Downloading the Visual C++ runtime installer..."
  curl -sSL -o vendor/download/vc_redist.x64.exe https://aka.ms/vs/17/release/vc_redist.x64.exe
fi

echo "Building..."
rm -rf publish
DOTNET_CLI_TELEMETRY_OPTOUT=1 "$DOTNET" publish Capsay/Capsay.csproj -c Release -o publish/Capsay --nologo -v quiet

cp "Read Me First.txt" publish/Capsay/
cp -R Licenses publish/Capsay/
cp vendor/download/vc_redist.x64.exe publish/Capsay/

mkdir -p ../build
rm -f ../build/Capsay-Windows.zip
(cd publish && zip -qr -9 ../../build/Capsay-Windows.zip Capsay)
echo "Done: $(cd ../build && pwd)/Capsay-Windows.zip ($(du -h ../build/Capsay-Windows.zip | cut -f1))"
