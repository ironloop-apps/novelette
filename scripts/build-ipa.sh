#!/usr/bin/env bash
# Build an unsigned Release IPA for sideload to sign.
set -euo pipefail
N=${1:-1}
xcodebuild build \
  -project Novelette.xcodeproj -scheme Novelette -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CURRENT_PROJECT_VERSION="$N" | tail -n 30
APP=build/dd/Build/Products/Release-iphoneos/Novelette.app
test -d "$APP"
rm -rf build/ipa && mkdir -p build/ipa/Payload
cp -R "$APP" build/ipa/Payload/
(cd build/ipa && zip -qry ../Novelette.ipa Payload)
ls -la build/Novelette.ipa
