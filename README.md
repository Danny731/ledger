# Ledger

Ledger 是一个用 SwiftUI 和 SwiftData 开发的本地个人记账应用，支持账单导入、账户余额、预算、报表、报销、借款与信用卡分期。账本保存在设备上，可通过应用导出备份。

## 构建

使用 Xcode 27.2、iOS 27 SDK 与 XcodeGen。在仓库根目录运行：

```sh
xcodegen generate --spec App/project.yml
open App/Ledger.xcodeproj
```

在 Xcode 中选择 Ledger scheme 及 iOS 模拟器并运行。真机调试时，在 Signing & Capabilities 选择自己的开发团队并使用可用的 Bundle Identifier。

## 测试

```sh
./scripts/test.sh
./scripts/test-ui.sh
```

界面测试使用独立的测试应用和内存账本。项目结构、导入规则和备份格式见[开发文档](docs/DEVELOPMENT.md)。
