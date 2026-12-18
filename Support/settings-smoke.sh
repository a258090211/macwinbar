#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Support/material.sh
swiftc -parse-as-library "${material[@]}" Sources/WindowBar/{Layout,WindowLabels,Launcher,LaunchLibrary,WindowOrder,TaskbarView,BarButton,TaskbarPanel,Glass,GroupPanel,GroupThumbnails,SplitLayout,SplitPanels,Settings}.swift Support/{PanelCapture,SettingsSmoke}.swift -o .build/settings-smoke
.build/settings-smoke "$@"
