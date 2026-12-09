#!/bin/bash
# 실제 미션 컨트롤에서 동작 시험. 화면 잠금이 풀려 있어야 하고, 이 터미널에 손쉬운 사용 권한이 있어야 한다.
# 15초쯤 걸리고 그동안 미션 컨트롤이 몇 번 열리며 마우스 커서가 움직인다. 더미 창만 닫는다.
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh e2e
exec ./build/e2e/driver "$PWD/build/MiddleClose.app/Contents/MacOS/MiddleClose" \
    "$PWD/build/e2e/TestWindows.app/Contents/MacOS/TestWindows" "$PWD/build"
