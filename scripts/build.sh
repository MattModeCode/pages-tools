#!/bin/zsh
# Builds build/Pages Tools.app for Intel and Apple Silicon. Add "installers" to make the disk image
# and the installer package too.
# Set SIGN_ID to a "Developer ID Application" certificate, and NOTARY_PROFILE to a notarytool
# profile, to make a disk image that opens on any Mac without a warning.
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
# Installers skip "Apple Development" certificates: they contain the developer's email address and don't help on other Macs.
kinds="Developer ID Application"; [[ "${1:-}" == installers ]] || kinds+="|Apple Development"
identity=${SIGN_ID:-$(security find-identity -v -p codesigning | sed -nE "s/.*\"(($kinds)[^\"]*)\".*/\1/p" | sort -r | head -1)}
codesign --force --options runtime --entitlements Resources/PagesTools.entitlements --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == installers ]]; then
    rm -rf build/disk "build/Pages Tools.dmg"; mkdir build/disk
    cp -R "$app" build/disk/; ln -s /Applications build/disk/Applications
    hdiutil create -quiet -volname "Pages Tools" -srcfolder build/disk -format UDZO "build/Pages Tools.dmg"
    codesign --sign "${identity:--}" "build/Pages Tools.dmg"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then xcrun notarytool submit "build/Pages Tools.dmg" --keychain-profile "$NOTARY_PROFILE" --wait; xcrun stapler staple "build/Pages Tools.dmg"; fi
    rm -rf build/disk
    # The package always installs to Applications, never over a copy it finds elsewhere.
    rm -rf build/root "build/Pages Tools.pkg"; mkdir build/root; cp -R "$app" build/root/
    pkgbuild --quiet --analyze --root build/root build/components.plist
    plutil -replace 0.BundleIsRelocatable -bool NO build/components.plist
    pkgbuild --quiet --root build/root --component-plist build/components.plist --install-location /Applications "build/Pages Tools.pkg"
    rm -rf build/root build/components.plist
fi
echo "Built $app"
