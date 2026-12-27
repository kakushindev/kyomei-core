#!/bin/zsh
# Sign the final, stapled release image and embed its change list in a signed feed.
set -euo pipefail
: "${SPARKLE_PRIVATE_KEY:?Set the exported Sparkle key in release secrets}"
: "${GITHUB_REPOSITORY:?Missing GitHub repository}"
version="${1:?expected release version}"
cd "${0:A:h:h}"
dist=build/dist
base="Kyomei-$version-macOS"
[[ -s "$dist/$base.dmg" && ! -e "$dist/appcast.xml" ]] || { echo "Expected a fresh DMG" >&2; exit 1; }
notes="$dist/$base.txt"
trap 'rm -f "$notes"' EXIT
sed -n '/^### Changes/,/^---$/p' "$dist/RELEASE_NOTES.md" | sed '1d;$d' > "$notes"
[[ -s "$notes" ]] || { echo "Missing release changes" >&2; exit 1; }

releases="https://github.com/$GITHUB_REPOSITORY/releases"
print -r -- "$SPARKLE_PRIVATE_KEY" | build/sparkle/bin/generate_appcast --ed-key-file - \
  --download-url-prefix "$releases/download/v$version/" --full-release-notes-url "$releases/tag/v$version" \
  --embed-release-notes --maximum-deltas 0 "$dist"
feed="$dist/appcast.xml"
grep -Fq "$releases/download/v$version/$base.dmg" "$feed"
# generate_appcast only warns on a key mismatch and can emit an unsigned enclosure.
signature="$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")"
[[ -n "$signature" ]] || { echo "Missing update signature. Check the Sparkle key pair." >&2; exit 1; }
print -r -- "$SPARKLE_PRIVATE_KEY" | build/sparkle/bin/sign_update --ed-key-file - --verify "$dist/$base.dmg" "$signature"
print -r -- "$SPARKLE_PRIVATE_KEY" | build/sparkle/bin/sign_update --ed-key-file - --verify "$feed"
