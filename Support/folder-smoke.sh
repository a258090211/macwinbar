#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Support/material.sh
swiftc -parse-as-library "${material[@]}" Sources/WindowBar/{Layout,WindowLabels,Launcher,LaunchLibrary,WindowOrder,TaskbarView,BarButton,TaskbarPanel,Glass,FolderContents,FolderPanel}.swift Support/{PanelCapture,FolderSmoke}.swift -o .build/folder-smoke
.build/folder-smoke "$@"
