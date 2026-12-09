#!/bin/bash
# 生成 AppIcon.icns（需要 swift + iconutil，均为 macOS 自带）
set -euo pipefail
cd "$(dirname "$0")/.."

ICONSET="Resources/AppIcon.iconset"

rm -rf "$ICONSET"
swift tools/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
rm -rf "$ICONSET"
echo "✓ Resources/AppIcon.icns"
