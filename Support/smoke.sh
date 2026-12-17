#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -parse-as-library -O Sources/WindowBar/{Layout,Accessibility,WindowServer,WindowActions,WindowIndex,WindowIdentity,WeChatWindows}.swift \
    Support/Smoke.swift -o .build/windowbar-smoke
.build/windowbar-smoke
.build/windowbar-smoke --fixed
.build/windowbar-smoke --regular
swiftc -parse-as-library -O Sources/WindowBar/{Layout,Accessibility,WindowServer,WindowIndex,WindowIdentity,WeChatWindows}.swift \
    Support/TabSmoke.swift -o .build/tab-smoke
.build/tab-smoke
swiftc -parse-as-library -O Sources/WindowBar/{Layout,Accessibility,WindowServer,WindowActions}.swift \
    Support/GroupSmoke.swift -o .build/group-smoke
.build/group-smoke
.build/group-smoke --regular
.build/group-smoke --split
if [[ "${1:-}" == "--panel" || "${1:-}" == "--live" ]]; then
    test -x build/WindowBar.app/Contents/MacOS/WindowBar
    swiftc -parse-as-library Sources/WindowBar/{Accessibility,WindowServer}.swift Support/PanelSmoke.swift -o .build/panel-smoke
    .build/panel-smoke "$1"
fi
