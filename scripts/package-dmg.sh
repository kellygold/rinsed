#!/bin/bash
# Create a Developer ID signed and notarized Apple Silicon disk image of Rinsed.
# Same recipe as Paper In's release script. No model files ship in the app: they are added at set-up.
#   RINSED_SIGN_IDENTITY   your "Developer ID Application: …" identity (name or SHA-1)
#   RINSED_NOTARY_PROFILE  a notarytool Keychain profile (xcrun notarytool store-credentials <name>)
#   RINSED_SIGN_ONLY=1     stop after signing, before anything is sent to Apple (for checking the build)
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo 'This DMG target is Apple Silicon (arm64) only.' >&2; exit 1; }
: "${RINSED_SIGN_IDENTITY:?Set RINSED_SIGN_IDENTITY to your Developer ID Application identity. Use make_app.sh for local ad-hoc builds.}"
[[ -n "${RINSED_SIGN_ONLY:-}" ]] || : "${RINSED_NOTARY_PROFILE:?Set RINSED_NOTARY_PROFILE to a notarytool Keychain profile, or RINSED_SIGN_ONLY=1.}"
rinsed_notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$RINSED_NOTARY_PROFILE" --wait --timeout 30m --output-format json > "$2"
  /usr/bin/plutil -extract status raw -o - "$2" | /usr/bin/grep -qx Accepted
}
RINSED_RELEASE=1 ./make_app.sh >/dev/null
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' build/release/Rinsed.app/Contents/Info.plist)
mkdir -p build/dist
stage=$(mktemp -d "$PWD/build/dmg-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/volume"
app="$stage/volume/Rinsed.app"
ditto build/release/Rinsed.app "$app"
# A release must not carry links out of the app (local model folders). Links inside a framework, pointing at
# its own files, are how frameworks are built and are fine.
root=$(cd "$app" && pwd -P)
outside=""
while IFS= read -r l; do
  # where the link finally leads (not just the folder its target sits in: "../../.." has a parent inside the app
  # and still leads out of it)
  t=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$l")
  if [[ "$t" != "$root"/* ]]; then outside+="$l"$'\n'; fi
done < <(find "$app" -type l)
if [ -n "$outside" ]; then echo 'The app contains links that leave the app; refusing to package.' >&2; echo "$outside" >&2; exit 1; fi
if find "$app" \( -name '*.onnx' -o -name '*.safetensors' \) | grep -q .; then echo 'The app contains model files; refusing to package.' >&2; exit 1; fi
# Sign inside-out with hardened runtime: the bundled library first, then the app. Everything else in the app
# (the shader library, licence texts) is data, sealed by the app's own signature.
find "$app/Contents" -type f -name '*.dylib' -print0 | while IFS= read -r -d '' f; do
  codesign --force --sign "$RINSED_SIGN_IDENTITY" --options runtime --timestamp "$f"
done
# the updater's helpers, inside-out, then its framework
sp="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
  codesign --force --sign "$RINSED_SIGN_IDENTITY" --options runtime --timestamp "$sp/$part"
done
codesign --force --sign "$RINSED_SIGN_IDENTITY" --options runtime --timestamp "$app/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$RINSED_SIGN_IDENTITY" --options runtime --timestamp "$app"
codesign --verify --deep --strict "$app"
if [[ -n "${RINSED_SIGN_ONLY:-}" ]]; then
  rm -rf build/dist/Rinsed-signed.app; ditto "$app" build/dist/Rinsed-signed.app
  echo "Signed (not notarized): build/dist/Rinsed-signed.app"; exit 0
fi
# Staple the app before building the DMG, so the copied app carries its own ticket.
payload="$PWD/build/dist/Rinsed-${version}-arm64.app.unnotarized.zip"
ditto -c -k --keepParent "$app" "$payload"
rinsed_notarize "$payload" "$PWD/build/dist/Rinsed-${version}-arm64.app.notary.json"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
syspolicy_check distribution "$app"
rm "$payload"
dmg="$PWD/build/dist/Rinsed-${version}-arm64.dmg"
candidate="$PWD/build/dist/Rinsed-${version}-arm64.unnotarized.dmg"
# The window a person sees on opening the image: the app, an arrow, the Applications folder (scripts/dmg).
# dmgbuild writes that layout into the image directly, without opening Finder.
rm -f "$candidate"
uv run --quiet --no-project --with dmgbuild dmgbuild -s scripts/dmg/settings.py -D settings="$PWD/scripts/dmg/settings.py" -D app="$app" 'Rinsed PDF Redactor' "$candidate"
codesign --force --sign "$RINSED_SIGN_IDENTITY" --timestamp "$candidate"
hdiutil verify "$candidate"
# Keep an unaccepted candidate under a distinct name, never the release filename.
rinsed_notarize "$candidate" "$PWD/build/dist/Rinsed-${version}-arm64.notary.json"
xcrun stapler staple "$candidate"
xcrun stapler validate "$candidate"
codesign --verify --strict "$candidate"
spctl --assess --type open --context context:primary-signature "$candidate"
mv "$candidate" "$dmg"
(cd build/dist && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
echo "Packaged $dmg (Developer ID signed, notarized and stapled)"
# The update feed: one entry for this version, signed with the update key in the login Keychain (account "rinsed").
# RINSED_DOWNLOAD_PREFIX is where the DMG will be downloadable from, e.g. https://github.com/<owner>/<repo>/releases/download/v0.1/
if [[ -n "${RINSED_DOWNLOAD_PREFIX:-}" ]]; then
  feed=$(mktemp -d); cp "$dmg" "$feed/"; [ -f site/appcast.xml ] && cp site/appcast.xml "$feed/"
  "${SPARKLE_BIN:-/private/tmp/rinsed-release-build/artifacts/sparkle/Sparkle/bin}/generate_appcast" --account rinsed --download-url-prefix "$RINSED_DOWNLOAD_PREFIX" "$feed"
  cp "$feed/appcast.xml" site/appcast.xml; rm -rf "$feed"
  echo "Updated site/appcast.xml: publish the DMG at ${RINSED_DOWNLOAD_PREFIX} before the site."
else echo "Set RINSED_DOWNLOAD_PREFIX to also write the update feed (site/appcast.xml)."; fi
