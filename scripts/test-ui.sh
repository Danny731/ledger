#!/bin/sh
# 独立测试宿主 + 内存数据，不触碰模拟器中正式应用的账簿。
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --spec App/project.yml
exec xcodebuild -project App/Ledger.xcodeproj -scheme Ledger \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath App/DerivedData -parallel-testing-enabled NO test "$@"
