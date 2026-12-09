#!/bin/bash
# MultiOut 一键构建脚本：swiftc 编译 + 组装 .app bundle + 图标 + 签名
#
# 环境变量：
#   ARCHES                    目标架构，默认 "arm64"；发布用 "arm64 x86_64" 出通用二进制
#   MACOSX_DEPLOYMENT_TARGET  最低系统版本，默认 13.0
#   VERSION                   CFBundleShortVersionString，默认取 Info.plist（CI 里由 tag 注入）
#   BUILD_NUMBER              CFBundleVersion，默认 1（CI 里取 run number）
#   SIGN_IDENTITY             签名标识，默认 "-"（ad-hoc）；有开发者证书时传证书名
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="MultiOut"
BUILD_DIR="build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
ARCHES="${ARCHES:-arm64}"
DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> 编译 Swift 源码（架构: ${ARCHES}，部署目标: ${DEPLOYMENT_TARGET}，版本: ${VERSION} (${BUILD_NUMBER})）..."
BINARIES=()
for arch in $ARCHES; do
    out="$BUILD_DIR/.$APP_NAME-$arch"
    swiftc -O -swift-version 5 \
        -target "$arch-apple-macos$DEPLOYMENT_TARGET" \
        -module-name "$APP_NAME" \
        -o "$out" \
        Sources/*.swift
    BINARIES+=("$out")
done

if [ "${#BINARIES[@]}" -gt 1 ]; then
    echo "==> lipo 合并通用二进制..."
    lipo -create "${BINARIES[@]}" -output "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
    rm -f "${BINARIES[@]}"
else
    mv "${BINARIES[0]}" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
fi

echo "==> 组装 App Bundle..."
cp Info.plist "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "==> 缺少图标，先生成..."
    ./tools/make-icon.sh
fi
cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> 签名（${SIGN_IDENTITY}）..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP_BUNDLE" >/dev/null 2>&1
codesign --verify --strict "$APP_BUNDLE"

echo "==> 完成: $PWD/$APP_BUNDLE"
echo "    运行:      open $APP_BUNDLE"
echo "    自检模式:  $APP_BUNDLE/Contents/MacOS/$APP_NAME --selftest"
