#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
driver=$1
sdk=${IPRC1000_SDK_PATH:-/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xzf Vendor/Source/BlackHole-0.7.3.tar.gz -C "$work"
contents="$driver/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$work/BlackHole/BlackHole.icns" "$work/LICENSE" "$contents/Resources/"
sed -e 's/${EXECUTABLE_NAME}/IPRC1000Mic/g' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/local.iprc1000.mic/g' \
    -e 's/${PRODUCT_NAME}/IPRC1000Mic/g' -e 's/$(MARKETING_VERSION)/0.7.3/g' \
    -e 's/e395c745-4eea-4d94-bb92-46224221047c/892bbfc2-9d50-48b1-97c6-5422ec11b96c/g' \
    "$work/BlackHole/BlackHole.plist" > "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
clang -O2 -isysroot "$sdk" -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -bundle -fblocks \
    '-DkDriver_Name="IPRC1000Mic2ch"' '-DkDevice_Name="IPRC1000 Mic"' -DkHas_Driver_Name_Format=0 \
    '-DkPlugIn_BundleID="local.iprc1000.mic"' '-DkManufacturer_Name="IPRC1000"' \
    -framework CoreFoundation -framework CoreAudio -framework Accelerate \
    "$work/BlackHole/BlackHole.c" -o "$contents/MacOS/IPRC1000Mic"
strings "$contents/MacOS/IPRC1000Mic" | grep -Fx IPRC1000Mic2ch_UID
codesign --force --sign "${IPRC1000_CODE_SIGN_IDENTITY:?}" "$driver"
codesign --verify --strict "$driver"
