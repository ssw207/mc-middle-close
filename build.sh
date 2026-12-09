#!/bin/bash
# MiddleClose.app을 build/ 아래에 만든다. Xcode 없이 Command Line Tools만으로도 된다.
#   ./build.sh          앱 번들
#   ./build.sh e2e      앱 번들 + 시험용 실행 파일(build/e2e/)
set -euo pipefail
cd "$(dirname "$0")"

BUILD=build
APP="$BUILD/MiddleClose.app"
FLAGS=(-O -swift-version 5 -target "$(uname -m)-apple-macos13.0")

# Command Line Tools에 낡은 module.modulemap이 남아 있으면 SwiftBridging 모듈이 두 번
# 정의되어 Foundation을 import하지 못한다. 그 파일을 빈 파일로 가려서 우회한다.
CLT_SWIFT=/Library/Developer/CommandLineTools/usr/include/swift
mkdir -p "$BUILD"
if [[ "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools \
      && -f "$CLT_SWIFT/module.modulemap" && -f "$CLT_SWIFT/bridging.modulemap" ]]; then
    : > "$BUILD/empty.modulemap"
    cat > "$BUILD/overlay.yaml" <<YAML
{ "version": 0, "case-sensitive": "false",
  "roots": [ { "name": "$CLT_SWIFT/module.modulemap", "type": "file",
               "external-contents": "$PWD/$BUILD/empty.modulemap" } ] }
YAML
    FLAGS+=(-vfsoverlay "$PWD/$BUILD/overlay.yaml")
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc "${FLAGS[@]}" Sources/Core/*.swift Sources/App/*.swift -o "$APP/Contents/MacOS/MiddleClose"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# 손쉬운 사용 권한은 코드 서명에 묶인다. 임시 서명(-)은 빌드할 때마다 서명이 달라져 권한을 다시
# 줘야 할 수 있다. 고정된 서명 인증서가 있으면 CODESIGN_IDENTITY="인증서 이름" ./build.sh 로 쓴다.
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP"
echo "built $APP"

if [[ "${1:-}" == "e2e" ]]; then
    # 더미 창 앱도 번들로 만든다(번들 ID가 있어야 썸네일 대조의 주 경로를 시험한다).
    TEST_APP="$BUILD/e2e/TestWindows.app"
    rm -rf "$TEST_APP"
    mkdir -p "$TEST_APP/Contents/MacOS"
    swiftc "${FLAGS[@]}" tools/e2e/TestWindows.swift -o "$TEST_APP/Contents/MacOS/TestWindows"
    TEST_PLIST="$TEST_APP/Contents/Info.plist"
    cp Resources/Info.plist "$TEST_PLIST"
    plutil -replace CFBundleIdentifier -string dev.local.MiddleCloseTestWindows "$TEST_PLIST"
    plutil -replace CFBundleExecutable -string TestWindows "$TEST_PLIST"
    plutil -replace CFBundleName -string TestWindows "$TEST_PLIST"
    plutil -replace CFBundleDisplayName -string TestWindows "$TEST_PLIST"
    plutil -remove LSUIElement "$TEST_PLIST"
    codesign --force --sign - "$TEST_APP"
    swiftc "${FLAGS[@]}" Sources/Core/*.swift tools/e2e/driver/main.swift -o "$BUILD/e2e/driver"
    echo "built $BUILD/e2e"
fi
