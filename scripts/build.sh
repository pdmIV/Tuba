#!/bin/bash
set -euo pipefail
mkdir -p build dist Generated
version="$(python3 scripts/build_version.py)"
echo "Building Tuba $version (build ${GITHUB_RUN_NUMBER:-1})"
xcodegen generate
mkdir -p Tuba.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp Package.resolved Tuba.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
xcodebuild -project Tuba.xcodeproj -scheme Tuba -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" \
  build 2>&1 | tee build/device.log | grep -E 'error:|warning:|BUILD |[Ff]ailed|resolved' || {
    tail -60 build/device.log
    exit 1
  }
mkdir -p build/pack/Payload
ditto build/Build/Products/Release-iphoneos/Tuba.app build/pack/Payload/Tuba.app
python3 scripts/validate.py
(cd dist && shasum -a 256 *.ipa > SHA256.txt)
