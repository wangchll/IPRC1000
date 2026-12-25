#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
identity=${IPRC1000_CODE_SIGN_IDENTITY:?Set the local signing identity}
[[ "$identity" != - ]] || exit 64
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)
out="$PWD/dist/$version"
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export IPRC1000_OUTPUT_DIR="$work"
export IPRC1000_PACKAGE_VARIANT=GitHub-AdHoc IPRC1000_CODE_SIGN_IDENTITY=-
scripts/package-app.sh
scripts/package-app-intel.sh
app="$work/app/Applications/IPRC1000 Adapter.app"
driver="$work/mic/Library/Audio/Plug-Ins/HAL/IPRC1000Mic.driver"
mkdir -p "$work/app/Applications"
ditto "$work/IPRC1000 Adapter GitHub-AdHoc.app" "$app"
executables=(Contents/MacOS/IPRC1000Adapter Contents/Resources/WeChatInputHelper.app/Contents/MacOS/vibe_stick_wechat_input)
for exe in "${executables[@]}"; do
    lipo -create "$work/IPRC1000 Adapter GitHub-AdHoc.app/$exe" "$work/IPRC1000 Adapter Intel GitHub-AdHoc.app/$exe" -output "$app/$exe"
    architectures=$(lipo -archs "$app/$exe")
    [[ "$architectures" == *arm64* && "$architectures" == *x86_64* ]] || exit 1
done
clang -isysroot "${IPRC1000_SDK_PATH:-/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk}" \
    Tools/MicrophoneSelfTest/main.c -framework CoreAudio -framework CoreFoundation -o "$work/testmic"
update_key=${IPRC1000_UPDATE_KEY:-}
if [[ -n "$update_key" ]]; then
    [[ "$update_key" == /* && -f "$update_key" && "${update_key:A}" != "$PWD/"* ]] || exit 64
    swiftc -sdk "${IPRC1000_SDK_PATH:-/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk}" \
        -module-cache-path /private/tmp/iprc1000-module-cache Tools/SignUpdate/main.swift \
        Sources/IPRC1000Adapter/UpdateSignature.swift -o "$work/sign-update"
    "$work/sign-update" public "$update_key" "$app/Contents/Resources/Update.pub"
fi
pkgbuild --nopayload --identifier local.iprc1000.finish.pkg --version "$version" --scripts scripts/finish-install "$work/finish.pkg"
pkgbuild --nopayload --identifier local.iprc1000.uninstall --version "$version" --scripts scripts/uninstall "$out/IPRC1000-Uninstaller.pkg"
cp "$out/IPRC1000-Uninstaller.pkg" "$app/Contents/Resources/"
# Build Intel last because it replaces the two universal executables in the staging area.
for variant in GitHub-AdHoc Local Intel-GitHub-AdHoc; do
    distribution=scripts/installer.xml
    signing=GitHub-AdHoc
    export IPRC1000_CODE_SIGN_IDENTITY=-
    if [[ $variant == Local ]]; then
        signing=Local
        export IPRC1000_CODE_SIGN_IDENTITY="$identity"
    elif [[ $variant == Intel-GitHub-AdHoc ]]; then
        distribution="$work/intel.xml"
        sed 's/hostArchitectures="arm64,x86_64"/hostArchitectures="x86_64"/' scripts/installer.xml > "$distribution"
        for exe in "${executables[@]}"; do
            cp "$work/IPRC1000 Adapter Intel GitHub-AdHoc.app/$exe" "$app/$exe"
            [[ $(lipo -archs "$app/$exe") == x86_64 ]] || exit 1
        done
    fi
    mkdir -p "$work/app-install"
    cp scripts/app-install/preinstall "$work/app-install/"
    echo "$signing" > "$work/app-install/SigningVariant"
    cp "$work/app-install/SigningVariant" "$app/Contents/Resources/"
    scripts/build-mic.sh "$driver"
    "$work/testmic" "$driver/Contents/MacOS/IPRC1000Mic"
    pkgbuild --root "$work/mic" --identifier local.iprc1000.mic.pkg --version "$version" --ownership recommended --scripts scripts/mic-install "$work/mic.pkg"
    productbuild --distribution scripts/mic-installer.xml --resources scripts/installer-resources \
        --package-path "$work" "$app/Contents/Resources/IPRC1000-Mic.pkg"
    cp Vendor/Source/BlackHole-0.7.3.tar.gz scripts/build-mic.sh "$app/Contents/Resources/"
    codesign --force --sign "$IPRC1000_CODE_SIGN_IDENTITY" "$app/Contents/Resources/WeChatInputHelper.app"
    codesign --force --options runtime --sign "$IPRC1000_CODE_SIGN_IDENTITY" "$app"
    plutil -lint "$app/Contents/Library/LaunchDaemons/local.iprc1000.capture.plist"
    codesign --verify --all-architectures --deep --strict "$app"
    if [[ $variant != Intel-GitHub-AdHoc ]] || arch -x86_64 /usr/bin/true 2>/dev/null; then
        "$app/Contents/MacOS/IPRC1000Adapter" --self-test
    fi
    pkgbuild --analyze --root "$work/app" "$work/app.plist"
    plutil -replace 0.BundleIsRelocatable -bool NO "$work/app.plist"
    pkgbuild --root "$work/app" --scripts "$work/app-install" --component-plist "$work/app.plist" --identifier local.iprc1000.app.pkg --version "$version" --ownership recommended "$work/app.pkg"
    pkg="$out/IPRC1000-$variant.pkg"
    productbuild --distribution "$distribution" --resources scripts/installer-resources --package-path "$work" "$pkg"
    if [[ $variant == GitHub-AdHoc ]]; then
        if [[ -n "$update_key" ]]; then
            "$work/sign-update" sign "$update_key" "$version" "$pkg"
        elif [[ -e "$pkg.sig" ]]; then
            mv "$pkg.sig" "$work/stale.sig"
        fi
    fi
    pkgutil --expand-full "$pkg" "$work/$variant"
    installed="$work/$variant/app.pkg/Payload/Applications/IPRC1000 Adapter.app"
    pkgutil --expand-full "$installed/Contents/Resources/IPRC1000-Mic.pkg" "$work/$variant-mic"
    cmp "$work/$variant-mic/mic.pkg/Payload/Library/Audio/Plug-Ins/HAL/IPRC1000Mic.driver/Contents/MacOS/IPRC1000Mic" "$driver/Contents/MacOS/IPRC1000Mic"
    cmp "$out/IPRC1000-Uninstaller.pkg" "$installed/Contents/Resources/IPRC1000-Uninstaller.pkg"
    for bundle in "$installed" "$installed/Contents/Resources/WeChatInputHelper.app" "$work/$variant/mic.pkg/Payload/Library/Audio/Plug-Ins/HAL/IPRC1000Mic.driver"; do
        codesign --verify --all-architectures --deep --strict "$bundle"
        if [[ $variant == Local ]]; then
            codesign -dvv "$bundle" 2>&1 | grep '^Authority='
        else
            codesign -dvv "$bundle" 2>&1 | grep '^Signature=adhoc'
        fi
    done
done
(cd "$out" && shasum -a 256 IPRC1000-*.pkg > SHA256SUMS)
