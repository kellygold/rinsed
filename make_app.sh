#!/bin/zsh
# Builds Rinsed.app from the Swift package. No Xcode project needed.
set -e
cd "$(dirname "$0")"
# the command-line tools alone cannot build this; use full Xcode unless the caller chose a toolchain
[ -n "${DEVELOPER_DIR:-}" ] || { [ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; }
B=${BUILD_PATH:-.build}
# RINSED_APPSTORE=1 builds the Mac App Store variant (see Package.swift and scripts/appstore.entitlements):
# sandboxed, no updater, no network permission. It has its own build folder, since it links different things.
MAS=${RINSED_APPSTORE:+1}
[ -n "$MAS" ] && B=${BUILD_PATH:-.build-appstore}
[ -f vendor/mlx.metallib ] && [ -f vendor/mlx-macos14.metallib ] && [ -d vendor/onnxruntime-spm/onnxruntime.xcframework/macos-arm64 ] || ./scripts/fetch-deps.sh
# Test launch options (-doc, -profile, -ask …) are compiled in for local builds only, never for a release.
# A release also keeps this machine's folder names out of the binary (source paths end up in error messages otherwise).
if [ -n "${RINSED_RELEASE:-}" ]; then B=${BUILD_PATH:-/private/tmp/rinsed-release-build${MAS:+-appstore}}   # outside the home folder, so no user name lands in the binary
  swift build -c release --build-path "$B" -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcc "-ffile-prefix-map=$PWD=." -Xcxx "-ffile-prefix-map=$PWD=."
else swift build -c release --build-path "$B" -Xswiftc -DRINSED_TESTHOOKS; fi
# a release build goes to its own folder, so it never replaces the local build that has the test options and model links
if [ -n "${RINSED_RELEASE:-}" ]; then APP=build/release/Rinsed.app; else APP=build/Rinsed.app; fi
[ -n "$MAS" ] && APP=build/appstore${RINSED_RELEASE:+-release}/Rinsed.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$B/release/RedactApp" "$APP/Contents/MacOS/Rinsed"
# the model runtime (ONNX Runtime, MIT) sits beside the executable, where its @loader_path search finds it
cp vendor/onnxruntime-spm/onnxruntime.xcframework/macos-arm64/libonnxruntime.1.24.2.dylib "$APP/Contents/MacOS/"
# the updater (Sparkle, MIT) goes in Frameworks, and the executable is told to look there
if [ -z "$MAS" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  ditto "$B/release/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
  install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Rinsed" 2>/dev/null || true
fi
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Rinsed</string>
  <key>CFBundleIdentifier</key><string>tools.burner.rinsed</string>
  <key>CFBundleExecutable</key><string>Rinsed</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.9</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>SUFeedURL</key><string>https://rinsed.app/appcast.xml</string>
  <key>SUPublicEDKey</key><string>VQM/Q2XD3T///XLhMBFU2GTcLBbsQy602D/51uzsPh8=</string>
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUAutomaticallyUpdate</key><false/>
  <key>SUEnableSystemProfiling</key><false/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>PDF document</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
  </dict></array>
</dict></plist>
PLIST
if [ -n "$MAS" ]; then   # no updater settings; the category and export answer the App Store asks for
  for k in SUFeedURL SUPublicEDKey SUEnableAutomaticChecks SUAutomaticallyUpdate SUEnableSystemProfiling; do /usr/libexec/PlistBuddy -c "Delete :$k" "$APP/Contents/Info.plist"; done
  /usr/libexec/PlistBuddy -c 'Add :LSApplicationCategoryType string public.app-category.productivity' -c 'Add :ITSAppUsesNonExemptEncryption bool false' "$APP/Contents/Info.plist"
fi
# Model: linked, not copied (613 MB), while this is a local prototype. A release bundles or downloads it.
mkdir -p "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # drawn by scripts/make-icon.swift from the site's mark
# MLX's Metal shaders, prebuilt (214 MB). Without this the prompt bar fails on first use.
mkdir -p "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources"
cp -c vendor/mlx.metallib "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
# macOS 14 cannot load those shaders, and needs the build made for 14. The two are almost the same file, so the app
# carries only the difference (about 4 MB, not 153) and puts the macOS 14 build together on a Mac that needs it
# (see Sources/LocalLLM/Shaders.swift). Making the patch also proves that applying it gives the file back exactly.
P=vendor/mlx-macos14.patch
if [ ! -f "$P" ] || [ vendor/mlx.metallib -nt "$P" ] || [ vendor/mlx-macos14.metallib -nt "$P" ]; then
  "$B/release/redact" shader-patch vendor/mlx.metallib vendor/mlx-macos14.metallib "$P"
fi
cp "$P" "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/macos14.patch"
# Local development only: link the model folders in. A release (RINSED_RELEASE=1) ships none; they are added at set-up.
if [ -z "${RINSED_RELEASE:-}" ] && [ -z "$MAS" ]; then   # (a sandboxed app cannot follow a link out of itself)
  [ -e models/assistant ] && ln -s "$(cd models/assistant && pwd -P)" "$APP/Contents/Resources/assistant"
  [ -d models/gliner2-pii ] && ln -s "$PWD/models/gliner2-pii" "$APP/Contents/Resources/gliner2-pii"
fi
# Licence texts for everything shipped inside the app (see THIRD-PARTY.md).
N="$APP/Contents/Resources/Notices"; mkdir -p "$N"
cp THIRD-PARTY.md "$N/"
find "$B/checkouts" -maxdepth 2 -type f \( -iname 'LICENSE*' -o -iname 'NOTICE*' \) | while read -r f; do
  cp "$f" "$N/$(basename "$(dirname "$f")")-$(basename "$f" | sed 's/\.[a-z]*$//').txt"
done
cp vendor/onnxruntime-spm/LICENSE "$N/onnxruntime-objc-LICENSE.txt"
cp vendor/notices/*.txt "$N/" 2>/dev/null || true
# Sign local builds with the same Developer ID as releases when this Mac has one. An unsigned-identity ("ad hoc")
# build looks like a different app to the Keychain every time it is rebuilt, so macOS asks for the login password
# before the Touch ID prompt. With a stable identity the only prompt is Touch ID.
ID=${RINSED_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}
if [ -n "$MAS" ]; then
  # Signed with the sandbox entitlements. "-" (no identity) is enough to run it sandboxed on this Mac; a build for
  # the App Store is signed again with the App Store certificate when it is packaged.
  find "$APP/Contents" -type f -name '*.dylib' -exec codesign --force --sign "${ID:--}" {} \; 2>/dev/null
  codesign --force --options runtime --entitlements scripts/appstore.entitlements --sign "${ID:--}" "$APP"
elif [ -n "$ID" ]; then
  find "$APP/Contents" -type f -name '*.dylib' -exec codesign --force --sign "$ID" {} \; 2>/dev/null
  SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for part in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do codesign --force --options runtime --sign "$ID" "$SP/$part" 2>/dev/null; done
  codesign --force --options runtime --sign "$ID" "$APP/Contents/Frameworks/Sparkle.framework" 2>/dev/null
  codesign --force --sign "$ID" "$APP" 2>/dev/null
else codesign --force --deep --sign - "$APP" 2>/dev/null; fi
echo "$APP"
