#!/bin/bash
# Run this on the actual device bundle, before signing and again before install.
set -euo pipefail
info="${1:?Pass the built YAMMobile.app}/Info.plist"
sdk=$(plutil -extract DTSDKName raw "$info")
echo "Device SDK $sdk"
if ! [[ $sdk =~ ^iphoneos([0-9]+)\.([0-9]+) ]] ||
    ! (( BASH_REMATCH[1] > 27 || (BASH_REMATCH[1] == 27 && BASH_REMATCH[2] >= 1) )); then
    echo 'Duo requires the iOS 27.1 SDK or newer. Use the unsigned YAMMobile CI artifact.' >&2
    exit 1
fi
[[ $(plutil -extract CFBundleIdentifier raw "$info") == dev.yam.mobile ]]
[[ $(plutil -extract UIDeviceFamily.0 raw "$info") == 1 ]]
[[ $(plutil -extract UIDeviceFamily.1 raw "$info") == 2 ]]
for direction in Left Right; do
    plutil -extract UISupportedInterfaceOrientations json -o - "$info" | grep -q "UIInterfaceOrientationLandscape$direction"
done
