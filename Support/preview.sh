#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tool=".build/Preview.app/Contents"
mkdir -p "$tool/MacOS" build
cp Support/Info.plist "$tool/Info.plist"
plutil -replace CFBundleIdentifier -string local.windowbar.preview "$tool/Info.plist"
preview="$tool/MacOS/WindowBar"
source Support/material.sh
swiftc -parse-as-library "${material[@]}" Sources/WindowBar/{Layout,WindowLabels,Launcher,LaunchLibrary,LaunchpadViews,Launchpad,WindowOrder,TaskbarView,BarButton,TaskbarPanel,Glass,Drawer,SplitLayout,SplitPanels}.swift Support/Preview.swift -o "$preview"
"$preview" 980 light build/light.png all
"$preview" 980 dark build/dark.png hover all join
"$preview" 710 light build/small.png small all hover
"$preview" 730 light build/launchpad.png launchpad small
"$preview" 730 dark build/launchpad-dark.png launchpad small
"$preview" 730 light build/launchpad-search.png launchpad search small
"$preview" 910 light build/drawer.png drawer
"$preview" 880 light build/smart.png initials all
