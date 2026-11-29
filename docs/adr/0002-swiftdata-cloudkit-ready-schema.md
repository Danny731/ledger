---
status: accepted
---

# 用 SwiftData 存储，数据结构从第一天就按 iCloud 同步的限制设计

应用最终要在 iPhone 和 Mac 之间通过 iCloud 同步，但同步功能排在最后才做，而且切换到新应用之前没有付费开发者账号。我们决定用 SwiftData，并且从建第一张表起就遵守 CloudKit 同步对数据结构的限制，这样以后打开同步时不需要迁移数据。

已于 2026-11-14 核实（Apple 官方文档「Syncing model data across a person's devices」）：SwiftData 的 CloudKit 同步可行，但 schema 必须遵守以下限制，从第一张表起就照做：

- 不用 `@Attribute(.unique)`。CloudKit 并发同步无法保证唯一性；账单已有的行指纹 ID 靠查询去重，不靠唯一约束。
- 关系全部可选、带反向关系，删除规则不用 `.deny`。
- 所有属性有默认值或为可选（CloudKit 不保证旧记录带有新版本 schema 的字段）。
- CloudKit schema 只增不减：上线后不能删模型类型、不能改已有字段的含义，只能加新的。
- 只支持同步到用户的私有数据库；公共/共享数据库要直接用 NSPersistentCloudKitContainer，本项目用不到。
- 开启同步需要 iCloud + Background Modes（远程通知）两个 capability 和开发者账号；这些到 M9 再加。

## Considered Options

- **先随意建表，做同步时再迁移**：前期省事，但切换之后库里是每天在用的真实账目，迁移出错的代价高。
- **SQLite（GRDB）加自建同步**：对数据结构控制力最强，但同步要自己实现，对一个自用应用来说投入过大。
