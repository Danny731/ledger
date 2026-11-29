#!/bin/sh
# 运行 LedgerCore 单元测试。
# 只装了 Command Line Tools（没有 Xcode）时，Swift Testing 的宏插件不在默认搜索路径里，需要手动指定。
set -e
cd "$(dirname "$0")/../LedgerCore"
PLUGINS="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [ -d "$PLUGINS" ]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
else
  exec swift test "$@"
fi
