import Foundation
import LedgerCore
import LedgerStore
import SwiftData

// 用法：backup-verify <小青账导出.csv> [--exclude-from-net-worth 账户名]...
// 完整链路：导入 → 备份导出 → JSON 编解码 → 原子替换恢复 → 回读比对。
// 比对内容包括：每笔账单的全部字段、账户清单、分类树、重放结果（余额、净资产）。

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var excludedAccounts: Set<String> = []
while let flag = arguments.firstIndex(of: "--exclude-from-net-worth") {
    guard flag + 1 < arguments.count else { fail("--exclude-from-net-worth 需要一个账户名称") }
    excludedAccounts.insert(arguments[flag + 1])
    arguments.removeSubrange(flag...(flag + 1))
}
guard arguments.count == 1 else { fail("用法：backup-verify <小青账导出.csv> [--exclude-from-net-worth 账户名]...") }

let path = arguments[0]
guard let data = FileManager.default.contents(atPath: path) else { fail("读不到文件：\(path)") }
guard let text = String(data: data, encoding: .utf8) else { fail("文件不是 UTF-8 编码：\(path)") }

let container: ModelContainer
do {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    container = try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: configuration
    )
    let imported = try XiaoqingImporter(accountsExcludedFromNetWorth: excludedAccounts).importCSV(text)
    try LibraryService().importResult(imported, confirmations: [], into: container)
} catch {
    fail("导入失败：\(error)")
}

let service = BackupService()
let reader = LibraryService()

func snapshot() throws -> (transactions: [LedgerTransaction], accounts: [AccountState], replay: ReplayReport) {
    let context = ModelContext(container)
    let transactions = try reader.loadTransactions(from: context)
    let accounts = try reader.loadAccountStates(from: context)
    let excluded = Set(accounts.filter(\.excludedFromNetWorth).map(\.name))
    return (transactions, accounts, LedgerReplay.run(transactions: transactions, excludedFromNetWorth: excluded))
}

do {
    let before = try snapshot()

    let context = ModelContext(container)
    let document = try service.exportDocument(from: context)
    let encoded = try BackupCodec.encode(document)
    let decoded = try BackupCodec.decode(encoded)

    try service.replaceLibrary(with: decoded, in: context)

    let after = try snapshot()

    let transactionsMatch = before.transactions == after.transactions
    let accountsMatch = before.accounts == after.accounts
    let replayMatch = before.replay == after.replay
    let restored = try service.exportDocument(from: ModelContext(container))
    let otherDataMatch = document.categories == restored.categories
        && document.budgets == restored.budgets
        && document.recurringRules == restored.recurringRules
        && document.shoppingItems == restored.shoppingItems
        && document.reimbursementClaims == restored.reimbursementClaims
    print("备份文件 \(encoded.count) 字节，含 \(decoded.transactions.count) 笔账单、\(decoded.accounts.count) 个账户")
    print("账单 \(after.transactions.count)/\(before.transactions.count) 一致：\(transactionsMatch)")
    print("账户 \(after.accounts.count)/\(before.accounts.count) 一致：\(accountsMatch)")
    print("重放（余额+净资产 \(Money.format(after.replay.netWorth))）一致：\(replayMatch)")

    print("分类、预算、定时规则、购物清单、报销单一致：\(otherDataMatch)")
    if transactionsMatch && accountsMatch && replayMatch && otherDataMatch {
        print("✅ 备份→原子替换恢复 完全一致")
        exit(0)
    } else {
        print("❌ 数据不一致")
        exit(1)
    }
} catch {
    fail("备份验证失败：\(error)")
}
