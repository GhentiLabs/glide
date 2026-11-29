#!/bin/zsh
# Builds Glide-<version>.dmg signed with Developer ID, notarizes and staples it, writes the Sparkle appcast, and
# uploads both to a draft GitHub release. Nothing is public until the draft is published:
#   gh release edit v<version> --draft=false --latest
# Publishing is what the website's download button and every installed Glide's update check pick up.
#
# Needs: the Developer ID Application certificate, Xcode signed in to the team (it makes the profiles), a notarytool keychain
# profile (NOTARY_PROFILE, default "glide"), and the Sparkle signing key in OpenBao at apps/glide-release
# (SPARKLE_ED_KEY). Reading it takes a short-lived OpenBao root token: one Touch ID tap, revoked when the script ends.
# DRAFT=0 skips the GitHub upload and leaves the DMG and appcast in build/release.
set -euo pipefail
cd "${0:A:h}/.."
notary=${NOTARY_PROFILE:-glide}
infra=${INFRA:-$PWD/../../platform/infra}

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "Commit first: the release must match a commit." >&2; exit 1; }
! grep -q SPARKLE_PUBLIC_KEY project.yml || { echo "Run scripts/sparkle-key.sh and put the public key in project.yml." >&2; exit 1; }

xcodegen generate --quiet
rm -rf build/Glide.xcarchive build/export build/release
# Sparkle orders updates by build number, so it has to grow with every release.
build=$(git rev-list --count HEAD)
xcodebuild -project Glide.xcodeproj -scheme Glide -configuration Release -derivedDataPath build/dd \
  -packageAuthorizationProvider netrc -allowProvisioningUpdates -archivePath build/Glide.xcarchive CURRENT_PROJECT_VERSION="$build" ARCHS=arm64 archive -quiet
xcodebuild -exportArchive -archivePath build/Glide.xcarchive -exportOptionsPlist scripts/ExportOptions.plist \
  -exportPath build/export -allowProvisioningUpdates -quiet

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" build/export/Glide.app/Contents/Info.plist)
mkdir -p build/release
dmg="build/release/Glide-$version.dmg"
create-dmg --volname Glide --window-size 540 360 --icon-size 128 --icon Glide.app 140 170 \
  --app-drop-link 400 170 --no-internet-enable "$dmg" build/export/Glide.app
codesign --sign "Developer ID Application" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$notary" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"

"$infra/scripts/bao-root-token.sh"
trap '"$infra/scripts/bao-root-token.sh" --revoke' EXIT
"$infra/scripts/trust-bao" kv get -mount=apps -field=SPARKLE_ED_KEY glide-release |
  build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
    --download-url-prefix "https://github.com/GhentiLabs/glide/releases/download/v$version/" build/release

if [[ "${DRAFT:-1}" == 1 ]]; then
  git push origin HEAD
  gh release create "v$version" --draft --target "$(git rev-parse HEAD)" --title "Glide $version" --generate-notes \
    "$dmg" build/release/appcast.xml
fi
echo "$dmg"
