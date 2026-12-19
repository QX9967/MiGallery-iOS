#!/bin/zsh
set -euo pipefail
root="${0:A:h:h}"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p "$root/.build"
xcrun swiftc -O -module-cache-path "$root/.build/FitStyleModules" "$root/Sources/Sorting.swift" "$root/Sources/StyleAnalysis.swift" \
    "$root/Sources/MediaExport.swift" "$root/Sources/MovieProject.swift" \
    "$root/Tools/FitStyle.swift" -o "$root/.build/FitStyle"
exec "$root/.build/FitStyle" "$@"
