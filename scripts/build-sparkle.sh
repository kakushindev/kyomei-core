#!/bin/zsh
# Compile the optional updater for release packaging or CI without signing credentials.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
archive=build/Sparkle-2.11.1.tar.xz
if [[ ! -f "$archive" ]]; then
  curl --fail --location --proto '=https' --retry 3 -o "$archive.tmp" \
    https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz
  mv "$archive.tmp" "$archive"
fi
echo "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98  $archive" | shasum -a 256 -c -
rm -rf build/sparkle
mkdir build/sparkle
tar -xf "$archive" -C build/sparkle Sparkle.framework bin LICENSE

swift build -c release "$@" --product SoundcoreMac -Xswiftc -DKYOMEI_SPARKLE \
  -Xswiftc "-F$PWD/build/sparkle" -Xlinker "-F$PWD/build/sparkle" \
  -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
