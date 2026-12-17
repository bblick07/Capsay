#!/bin/bash
# Builds build/Capsay-Linux.tar.gz from a Mac or Linux: the Linux app, llama.cpp's server, the
# accessibility helper, install.sh, a Read Me and the license texts.
# Needs the .NET 9 SDK (https://dot.net). Downloads are checked against known checksums.
set -euo pipefail
cd "$(dirname "$0")"

LLAMA_TAR="llama-b12602-bin-ubuntu-vulkan-x64.tar.gz"
LLAMA_SHA="670cc86ce5fff46d524eb929c9881fb3a9dbdd829be334b42888411b2d59f386"
DOTNET="${DOTNET:-$(command -v dotnet || echo "$HOME/.dotnet/dotnet")}"

mkdir -p vendor/download
if [ ! -f vendor/llama/llama-server ]; then
  if [ ! -f vendor/download/llama-linux-vulkan.tar.gz ]; then
    echo "Downloading llama.cpp for Linux..."
    curl -sSL -o vendor/download/llama-linux-vulkan.tar.gz "https://github.com/ggml-org/llama.cpp/releases/download/b12602/$LLAMA_TAR"
  fi
  echo "$LLAMA_SHA  vendor/download/llama-linux-vulkan.tar.gz" | shasum -a 256 -c -
  rm -rf vendor/llama vendor/unpack && mkdir -p vendor/llama vendor/unpack
  tar -xzf vendor/download/llama-linux-vulkan.tar.gz -C vendor/unpack
  cp -P vendor/unpack/llama-b12602/* vendor/llama/
  rm -rf vendor/unpack
  # Only the server and the libraries it loads.
  find vendor/llama -type f -perm -u+x ! -name '*.so*' ! -name 'llama-server' -delete
  find vendor/llama -name 'libllama-*-impl.so*' ! -name 'libllama-server-impl.so*' -delete
fi

echo "Building..."
rm -rf publish
DOTNET_CLI_TELEMETRY_OPTOUT=1 "$DOTNET" publish Capsay/Capsay.Linux.csproj -c Release -o publish/Capsay --nologo -v quiet \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=false

mkdir -p publish/Capsay/llama
cp -P vendor/llama/* publish/Capsay/llama/
cp "Read Me First.txt" install.sh publish/Capsay/
chmod +x publish/Capsay/install.sh publish/Capsay/capsay publish/Capsay/llama/llama-server
cp -R Licenses publish/Capsay/
cp ../Windows/Licenses/llama.cpp-LICENSE.txt ../Windows/Licenses/onnxruntime-LICENSE.txt ../Windows/Licenses/sherpa-onnx-LICENSE.txt \
   ../Windows/Licenses/dotnet-runtime-LICENSE.txt ../Windows/Licenses/dotnet-runtime-THIRD-PARTY-NOTICES.txt ../Windows/Licenses/words-NOTICE.txt publish/Capsay/Licenses/

mkdir -p ../build
rm -f ../build/Capsay-Linux.tar.gz
# GNU-style permissions and no Mac metadata, so it unpacks cleanly on Linux.
# Owner shown as root, not whoever built it.
(cd publish && if tar --version 2>/dev/null | grep -q GNU; then
  tar --owner=0 --group=0 --numeric-owner -czf ../../build/Capsay-Linux.tar.gz Capsay
else
  COPYFILE_DISABLE=1 tar --no-xattrs --uid 0 --gid 0 --uname root --gname root -czf ../../build/Capsay-Linux.tar.gz Capsay
fi)
echo "Done: $(cd ../build && pwd)/Capsay-Linux.tar.gz ($(du -h ../build/Capsay-Linux.tar.gz | cut -f1))"
