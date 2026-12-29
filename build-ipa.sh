#!/bin/bash
# Build an unsigned ELIAS TV IPA on a Mac (AltStore signs it with
# Muhammad's own Apple ID on install). Run from this folder.
set -e
cd "$(dirname "$0")"
pod install
xcodebuild \
  -workspace EliasTV.xcworkspace \
  -scheme EliasTV \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build
APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name "*.app" | head -1)
rm -rf Payload EliasTV.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -r EliasTV.ipa Payload
echo "Done: EliasTV.ipa"
