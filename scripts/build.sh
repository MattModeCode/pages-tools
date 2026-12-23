#!/bin/zsh
# Builds build/Pages Tools.app for Intel and Apple Silicon. Add "dmg" to make the installer too.
# Set SIGN_ID to a "Developer ID Application" certificate, and NOTARY_PROFILE to a notarytool
# profile, to make an installer that opens on any Mac without a warning.
set -euo pipefail
cd "${0:h}/.."
app="build/Pages Tools.app"
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/icon
for arch in arm64 x86_64; do swift build -c release --product PagesTools --triple $arch-apple-macosx26.0 --scratch-path .build/$arch; done
lipo -create .build/{arm64,x86_64}/release/PagesTools -output "$app/Contents/MacOS/PagesTools"
strip -x "$app/Contents/MacOS/PagesTools"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Help.html "$app/Contents/Resources/"
xcrun actool Resources/AppIcon.icon --compile build/icon --app-icon AppIcon --platform macosx --minimum-deployment-target 26.0 --output-partial-info-plist build/icon/partial.plist > /dev/null
cp build/icon/{Assets.car,AppIcon.icns} "$app/Contents/Resources/"
identity=${SIGN_ID:-$(security find-identity -v -p codesigning | sed -nE 's/.*"((Developer ID Application|Apple Development)[^"]*)".*/\1/p' | sort -r | head -1)}
codesign --force --options runtime --entitlements Resources/PagesTools.entitlements --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == dmg ]]; then
    rm -rf build/disk "build/Pages Tools.dmg"; mkdir build/disk
    cp -R "$app" build/disk/; ln -s /Applications build/disk/Applications
    hdiutil create -quiet -volname "Pages Tools" -srcfolder build/disk -format UDZO "build/Pages Tools.dmg"
    codesign --sign "${identity:--}" "build/Pages Tools.dmg"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then xcrun notarytool submit "build/Pages Tools.dmg" --keychain-profile "$NOTARY_PROFILE" --wait; xcrun stapler staple "build/Pages Tools.dmg"; fi
    rm -rf build/disk
fi
echo "Built $app"
