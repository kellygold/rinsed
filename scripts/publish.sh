#!/bin/bash
# Publishes a release that scripts/package-dmg.sh has already built, signed and had notarised.
# If the update feed has no entry for the disk image yet, it is signed first: macOS asks once for the login
# password, to use the update signing key in the Keychain. Then the disk image goes up and is checked; only then
# is main pushed, which publishes the website and the update feed that point at it. Nothing is rebuilt here.
#   scripts/publish.sh --check   run every check and change nothing
#   scripts/publish.sh           check, then publish
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\([^<]*\)<.*/\1/p' make_app.sh)
tag="v$version"; dmg="build/dist/Rinsed-$version-arm64.dmg"; notes="docs/releases/$version.md"
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
url="https://github.com/$repo/releases/download/$tag/Rinsed-$version-arm64.dmg"
say() { printf '%s\n' "$*"; }
stop() { say "NOT READY: $*" >&2; exit 1; }

say "Rinsed $version -> $repo ($tag)"
[ -z "$(git status --porcelain --untracked-files=no)" ] || stop "there are uncommitted changes"
[ "$(git rev-parse --abbrev-ref HEAD)" = main ] || stop "not on main"
[ -f "$dmg" ] && [ -f "$dmg.sha256" ] && [ -f "$notes" ] || stop "missing $dmg, its .sha256 or $notes (run scripts/package-dmg.sh)"
(cd build/dist && shasum -a 256 -c "$(basename "$dmg").sha256" >/dev/null) || stop "the disk image does not match its checksum"
xcrun stapler validate "$dmg" >/dev/null 2>&1 || stop "the disk image is not notarised and stapled"
spctl --assess --type open --context context:primary-signature "$dmg" 2>/dev/null || stop "Gatekeeper does not accept the disk image"
size=$(stat -f %z "$dmg")
entry="url=\"$url\" length=\"$size\""
if ! git show HEAD:site/appcast.xml | grep -q "$entry"; then
  if [ "${1:-}" = --check ]; then feed="the update feed is not signed yet: publishing signs it (one Keychain prompt)"
  else
    tools=${SPARKLE_BIN:-$(ls -d /private/tmp/rinsed-release-build/artifacts/sparkle/Sparkle/bin .build*/artifacts/sparkle/Sparkle/bin 2>/dev/null | head -1)}
    [ -x "$tools/generate_appcast" ] || stop "Sparkle's generate_appcast was not found (build the app once, or set SPARKLE_BIN)"
    say "Signing the update feed. macOS will ask for your login password to use the update key: choose Allow."
    work=$(mktemp -d); cp "$dmg" site/appcast.xml "$work/"
    "$tools/generate_appcast" --account rinsed --download-url-prefix "https://github.com/$repo/releases/download/$tag/" "$work" >/dev/null
    grep -q "$entry" "$work/appcast.xml" || { rm -rf "$work"; stop "the update feed was not signed"; }
    cp "$work/appcast.xml" site/appcast.xml; rm -rf "$work"
    git add site/appcast.xml && git commit -q -m "Release $version: update feed"
    say "Update feed signed and committed."
  fi
fi
grep -A8 "<title>$version</title>" site/appcast.xml | grep -q "minimumSystemVersion>$(sed -n 's/.*LSMinimumSystemVersion<\/key><string>\([^<]*\)<.*/\1/p' make_app.sh)<" || [ -n "${feed:-}" ] || stop "the update feed states a different minimum macOS from the app"
git show HEAD:site/index.html | grep -q "$url" || stop "the website's download button does not point at $url"
git fetch -q origin main
git merge-base --is-ancestor origin/main HEAD || stop "origin/main has commits this checkout does not"
! gh release view "$tag" --repo "$repo" >/dev/null 2>&1 || stop "release $tag already exists"
say "All checks passed: $(basename "$dmg"), $size bytes, $(git rev-list --count origin/main..HEAD) commits to push.${feed:+ Note: $feed.}"
[ "${1:-}" = --check ] && exit 0

# 1. the disk image, on a tag at this commit (a tag does not publish the website)
git tag -f "$tag" HEAD >/dev/null
git push -q origin "refs/tags/$tag"
gh release create "$tag" "$dmg" "$dmg.sha256" --repo "$repo" --verify-tag --title "Rinsed $version" --notes-file "$notes" >/dev/null
for _ in $(seq 1 20); do
  got=$(curl -fsSIL "$url" 2>/dev/null | awk 'tolower($1)=="content-length:"{n=$2} END{print n+0}' | tr -d '\r')
  [ "$got" = "$size" ] && break; sleep 3
done
[ "${got:-0}" = "$size" ] || stop "the uploaded disk image is not downloadable yet at $url; main was NOT pushed, so the website is unchanged. Run this again once it is."
say "Disk image is live: $url"

# 2. main: the website and the update feed
git push -q origin main
say "Pushed main. Waiting for the website to show ${version}."
for _ in $(seq 1 60); do
  curl -fsS "https://rinsed.app/appcast.xml?$(date +%s)" 2>/dev/null | grep -q "$url" && { say "Website and update feed are live: https://rinsed.app"; exit 0; }
  sleep 10
done
say "Pushed, but https://rinsed.app has not updated after ten minutes. Check the 'Publish website' run: https://github.com/$repo/actions"
exit 2
