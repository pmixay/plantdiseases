#!/bin/bash
# Builds the app for a real iPhone without code signing and packs it as an .ipa.
# The file is not installable as is: sign it with your own Apple ID when you sideload it.
set -euo pipefail
cd "$(dirname "$0")"
./generate.sh
xcodebuild build -project PlantDiseases.xcodeproj -scheme PlantDiseases \
  -configuration Release -destination "generic/platform=iOS" -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
app=DerivedData/Build/Products/Release-iphoneos/PlantDiseases.app
test -d "$app"
# Check the actual bundle. A missing resource or unmerged purpose string must fail CI.
for resource in PrivacyInfo.xcprivacy en.lproj/InfoPlist.strings ru.lproj/InfoPlist.strings; do
  plutil -lint "$app/$resource"
done
for plist in Info.plist en.lproj/InfoPlist.strings ru.lproj/InfoPlist.strings; do
  for key in NSCameraUsageDescription NSLocationWhenInUseUsageDescription; do
    test -n "$(plutil -extract "$key" raw -o - "$app/$plist")"
  done
done
test "$(plutil -extract ITSAppUsesNonExemptEncryption raw -o - "$app/Info.plist")" = false
test "$(plutil -extract UISupportedInterfaceOrientations.0 raw -o - "$app/Info.plist")" = UIInterfaceOrientationPortrait
test "$(plutil -extract UILaunchScreen.UIColorName raw -o - "$app/Info.plist")" = color_background
rm -rf artifacts/Payload artifacts/PlantDiseases-unsigned.ipa
mkdir -p artifacts/Payload
cp -R "$app" artifacts/Payload/
(cd artifacts && zip -qry PlantDiseases-unsigned.ipa Payload && rm -rf Payload)
ls -l artifacts/PlantDiseases-unsigned.ipa
