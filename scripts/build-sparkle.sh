#!/bin/zsh
# Compile the optional updater for release packaging or CI without signing credentials.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
fetch_archive() {
  local file="$1" url="$2" checksum="$3"
  if [[ ! -f "$file" ]]; then
    curl --fail --location --proto '=https' --retry 3 -o "$file.tmp" "$url"
    mv "$file.tmp" "$file"
  fi
  echo "$checksum  $file" | shasum -a 256 -c -
}

archive=build/Sparkle-2.11.1.tar.xz
fetch_archive "$archive" \
  https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz \
  d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
rm -rf build/sparkle
mkdir build/sparkle
tar -xf "$archive" -C build/sparkle Sparkle.framework bin LICENSE

frameworks="$PWD/build/sparkle"
link=()
if [[ "${CODESIGN_IDENTITY:--}" == "-" ]]; then
  # Ad hoc code has no Team ID. Merge Sparkle so hardened library validation can stay on.
  source=build/Sparkle-2.11.1-source.tar.gz
  fetch_archive "$source" \
    https://codeload.github.com/sparkle-project/Sparkle/tar.gz/7653e0fd5fedeac1951de8059ca891396f8b808c \
    04864fe488392351a83486d51fed7225848a30173c4750bcb4128c6de61cf10b
  src=build/sparkle/source
  mkdir "$src"
  tar -xzf "$source" -C "$src" --strip-components 1
  printf '\nMERGEABLE_LIBRARY = YES\n' >> "$src/Configurations/ConfigFrameworkRelease.xcconfig"
  # Keep the dependency build's package caches separate from the user's SwiftPM cache.
  mkdir -p build/sparkle-home
  HOME="$PWD/build/sparkle-home" CFFIXED_USER_HOME="$PWD/build/sparkle-home" \
    xcodebuild -quiet -project "$src/Sparkle.xcodeproj" -scheme Sparkle -configuration Release \
    -derivedDataPath "$PWD/build/sparkle-derived" -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO SPARKLE_EMBED_INSTALLER_LAUNCHER_XPC_SERVICE=0 \
    SPARKLE_EMBED_DOWNLOADER_XPC_SERVICE=0 build
  frameworks="$PWD/build/sparkle-derived/Build/Products/Release"
  link=(-Xlinker -merge_framework -Xlinker Sparkle)
fi

swift build -c release "$@" --product SoundcoreMac -Xswiftc -DKYOMEI_SPARKLE \
  -Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" $link \
  -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
