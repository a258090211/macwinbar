#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source Support/material.sh
core=(Sources/WindowBar/{Layout,Accessibility,WindowServer,SplitLayout,WindowOrder,WindowActions,WindowIndex,WindowIdentity,WeChatWindows}.swift)
swiftc -parse-as-library -O "${core[@]}" Support/Smoke.swift -o .build/windowbar-smoke
swiftc -parse-as-library "${material[@]}" "${core[@]}" \
  Sources/WindowBar/{WindowLabels,Launcher,LaunchLibrary,TaskbarView,BarButton,TaskbarPanel,Glass,GroupPanel,GroupThumbnails,SplitController,SplitPanels}.swift \
  Support/SplitSmoke.swift -o .build/split-smoke
.build/split-smoke
