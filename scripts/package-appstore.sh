#!/bin/bash
# Builds the Mac App Store variant (sandboxed, no updater, no network permission), signs it for the store and
# wraps it in the installer package that App Store Connect takes.
#
# Needs, once, from the Apple Developer account:
#   - an "Apple Distribution" certificate and a "Mac Installer Distribution" certificate in the login Keychain
#     (Xcode > Settings > Accounts > Manage Certificates > +)
#   - a Mac App Store provisioning profile for the bundle ID, downloaded from developer.apple.com
#
#   scripts/package-appstore.sh --check                     say what is there and what is missing; build nothing
#   RINSED_MAS_PROFILE=/path/to/profile.provisionprofile scripts/package-appstore.sh
#
# To upload as well, give an App Store Connect API key (its file in ~/.appstoreconnect/private_keys/):
#   RINSED_ASC_KEY=<key id> RINSED_ASC_ISSUER=<issuer id>
# Without one, the script stops at the package: upload with scripts/appstore/upload-with-xcode.sh (the account signed
# in to Xcode), or drop the package on Apple's Transporter app.
#
# Rehearsal on a Mac without the store certificates (the result cannot be uploaded):
#   RINSED_MAS_APP_CERT="Developer ID Application: …" RINSED_MAS_PKG_CERT=none RINSED_MAS_PROFILE=none
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${DEVELOPER_DIR:-}" ] || { [ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; }
say() { printf '%s\n' "$*"; }
stop() { say "NOT READY: $*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }

bundle_id=$(sed -n 's/.*CFBundleIdentifier<\/key><string>\([^<]*\)<.*/\1/p' make_app.sh)
version=$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\([^<]*\)<.*/\1/p' make_app.sh)
build=$(sed -n 's/.*CFBundleVersion<\/key><string>\([^<]*\)<.*/\1/p' make_app.sh)
app_cert=${RINSED_MAS_APP_CERT:-$(security find-identity -v -p codesigning | grep -o -E '"(Apple Distribution|3rd Party Mac Developer Application): [^"]*"' | head -1 | tr -d '"' || true)}
pkg_cert=${RINSED_MAS_PKG_CERT:-$(security find-identity -v | grep -o -E '"(3rd Party Mac Developer Installer|Mac Installer Distribution): [^"]*"' | head -1 | tr -d '"' || true)}
profile=${RINSED_MAS_PROFILE:-}

missing=0
have() { say "  ok       $1"; }
need() { say "  MISSING  $1"; missing=$((missing + 1)); }
say "Rinsed $version ($build), $bundle_id, for the Mac App Store"
[ -n "$app_cert" ] && have "certificate to sign the app (${app_cert%%:*})" || need "an Apple Distribution certificate in the Keychain"
[ -n "$pkg_cert" ] && have "certificate to sign the installer package (${pkg_cert%%:*})" || need "a Mac Installer Distribution certificate in the Keychain"
team=""
if [ "$profile" = none ]; then say "  skipped  provisioning profile (rehearsal)"
elif [ -f "$profile" ]; then
  decoded=$(mktemp); security cms -D -i "$profile" > "$decoded" 2>/dev/null || stop "$profile is not a provisioning profile"
  team=$(plist "Print :TeamIdentifier:0" "$decoded")
  appid=$(plist "Print :Entitlements:com.apple.application-identifier" "$decoded" 2>/dev/null || true)
  expires=$(plist "Print :ExpirationDate" "$decoded"); devices=$(plist "Print :ProvisionedDevices" "$decoded" 2>/dev/null || true)
  rm -f "$decoded"
  [ "$appid" = "$team.$bundle_id" ] || stop "the profile is for '$appid', not $team.$bundle_id"
  [ -z "$devices" ] || stop "the profile lists test devices: it is a development profile, not a Mac App Store one"
  have "Mac App Store provisioning profile (expires $expires)"
else need "a Mac App Store provisioning profile: set RINSED_MAS_PROFILE to its path"; fi
if [ -n "${RINSED_ASC_KEY:-}" ] && [ -n "${RINSED_ASC_ISSUER:-}" ]; then have "App Store Connect API key: the package will be uploaded"
else say "  note     no App Store Connect API key given: the package will be built, not uploaded"; fi
[ "${1:-}" = --check ] && { [ $missing = 0 ] && say "Ready to build." || say "$missing thing(s) missing."; exit $((missing > 0)); }
[ $missing = 0 ] || stop "$missing thing(s) missing (see above)"

# The App Store variant leaves the updater out of the package, which rewrites the lock file: put it back after.
lock=$(mktemp); cp Package.resolved "$lock"
trap 'cp "$lock" Package.resolved; rm -f "$lock"' EXIT
RINSED_APPSTORE=1 RINSED_RELEASE=1 ./make_app.sh >/dev/null
src=build/appstore-release/Rinsed.app
out=build/dist/appstore; rm -rf "$out"; mkdir -p "$out"
app="$out/Rinsed.app"; ditto "$src" "$app"; xattr -cr "$app"

# What must never be in this build.
[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ] || stop "the updater is in the App Store build"
! otool -L "$app/Contents/MacOS/Rinsed" | grep -qi sparkle || stop "the App Store build links the updater"
! find "$app" \( -name '*.onnx' -o -name '*.safetensors' \) | grep -q . || stop "model files are inside the app"
! find "$app" -type l | grep -q . || stop "the app contains links"
! plist "Print :SUFeedURL" "$app/Contents/Info.plist" >/dev/null 2>&1 || stop "the App Store build has an update address"

# Entitlements: the sandbox and user-chosen files, plus the two identifiers the store expects with a profile.
ent=$(mktemp); cp scripts/appstore.entitlements "$ent"
if [ -n "$team" ]; then
  cp "$profile" "$app/Contents/embedded.provisionprofile"
  plist "Add :com.apple.application-identifier string $team.$bundle_id" "$ent"
  plist "Add :com.apple.developer.team-identifier string $team" "$ent"
fi
! grep -q "com.apple.security.network" "$ent" || stop "the entitlements ask for the network"
find "$app/Contents" -type f -name '*.dylib' -exec codesign --force --timestamp --options runtime --sign "$app_cert" {} \;
codesign --force --timestamp --options runtime --entitlements "$ent" --sign "$app_cert" "$app"
rm -f "$ent"
codesign --verify --deep --strict "$app" || stop "the signature does not verify"
signed=$(codesign -d --entitlements - --xml "$app" 2>/dev/null)
echo "$signed" | grep -q "com.apple.security.app-sandbox" || stop "the signed app is not sandboxed"
! echo "$signed" | grep -q "com.apple.security.network" || stop "the signed app may use the network"

pkg="$out/Rinsed-$version-appstore.pkg"
if [ "$pkg_cert" = none ]; then productbuild --component "$app" /Applications "$pkg" >/dev/null
else productbuild --component "$app" /Applications --sign "$pkg_cert" "$pkg" >/dev/null
  pkgutil --check-signature "$pkg" >/dev/null || stop "the installer package's signature does not verify"; fi
say "Built $pkg ($(du -h "$pkg" | cut -f1 | tr -d ' '))"

if [ -n "${RINSED_ASC_KEY:-}" ] && [ -n "${RINSED_ASC_ISSUER:-}" ]; then
  xcrun altool --validate-app -f "$pkg" -t macos --apiKey "$RINSED_ASC_KEY" --apiIssuer "$RINSED_ASC_ISSUER"
  xcrun altool --upload-app -f "$pkg" -t macos --apiKey "$RINSED_ASC_KEY" --apiIssuer "$RINSED_ASC_ISSUER"
  say "Uploaded. It appears under the app's builds in App Store Connect once Apple has processed it (some minutes)."
else say "To upload: scripts/appstore/upload-with-xcode.sh $out/Rinsed.app <the profile>, or drop the package on Apple's Transporter app."; fi
