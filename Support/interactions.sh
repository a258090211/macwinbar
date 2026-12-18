#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source Support/material.sh
swiftc -parse-as-library "${material[@]}" Sources/WindowBar/{Layout,WindowLabels,Launcher,LaunchLibrary,LaunchpadViews,Launchpad,WindowOrder,TaskbarView,BarButton,TaskbarPanel,Glass,Drawer,GroupPanel,GroupThumbnails}.swift Support/{PanelCapture,InteractionSmoke}.swift -o .build/interaction-smoke
.build/interaction-smoke "$@"
