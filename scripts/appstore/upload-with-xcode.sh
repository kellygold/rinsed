#!/bin/bash
# Uploads the store-signed app to App Store Connect through the account that is signed in to Xcode, so no API key
# or app-specific password is needed. The app is wrapped as an Xcode archive (which is only a folder) and Xcode's
# own exporter signs the installer package, has Apple validate it and uploads it.
#   usage: scripts/appstore/upload-with-xcode.sh <store-signed Rinsed.app> <its provisioning profile>
set -euo pipefail
app=${1:?the store-signed app}; profile=${2:?the provisioning profile}
[ -n "${DEVELOPER_DIR:-}" ] || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
decoded=$(mktemp); security cms -D -i "$profile" > "$decoded" 2>/dev/null
uuid=$(plist "Print :UUID" "$decoded"); name=$(plist "Print :Name" "$decoded"); team=$(plist "Print :TeamIdentifier:0" "$decoded"); rm -f "$decoded"
mkdir -p "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"      # where Xcode looks profiles up by name
cp "$profile" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/$uuid.provisionprofile"
info="$app/Contents/Info.plist"
pkg_cert=$(security find-identity -v | grep -o -E '"(3rd Party Mac Developer Installer|Mac Installer Distribution): [^"]*"' | head -1 | tr -d '"')
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
archive="$work/Rinsed.xcarchive"; mkdir -p "$archive/Products/Applications"; ditto "$app" "$archive/Products/Applications/Rinsed.app"
cat > "$archive/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>ApplicationProperties</key><dict>
<key>ApplicationPath</key><string>Applications/Rinsed.app</string>
<key>Architectures</key><array><string>arm64</string></array>
<key>CFBundleIdentifier</key><string>$(plist "Print :CFBundleIdentifier" "$info")</string>
<key>CFBundleShortVersionString</key><string>$(plist "Print :CFBundleShortVersionString" "$info")</string>
<key>CFBundleVersion</key><string>$(plist "Print :CFBundleVersion" "$info")</string>
<key>SigningIdentity</key><string>Apple Distribution</string>
<key>Team</key><string>$team</string>
</dict>
<key>ArchiveVersion</key><integer>2</integer>
<key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
<key>Name</key><string>Rinsed</string>
<key>SchemeName</key><string>Rinsed</string>
</dict></plist>
PLIST
cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>installerSigningCertificate</key><string>$pkg_cert</string>
<key>provisioningProfiles</key><dict><key>$(plist "Print :CFBundleIdentifier" "$info")</key><string>$name</string></dict>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/export.plist" -exportPath "$work/out" 2>&1 \
  | grep -E "error:|warning:|description =|EXPORT|Upload succeeded|Progress [0-9]+%: (Upload|Analy)" | grep -v "dSYM" || true
