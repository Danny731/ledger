import Foundation
import LedgerCore
import LedgerStore
import SwiftData

// 用法：import-verify <小青账导出.csv> [--exclude-from-net-worth 账户名]...
// 走完整导入链路：解析 → 写入内存 SwiftData 库 → 回读 → 重放余额。
// 与 xiaoqing-check 的区别：xiaoqing-check 只测解析和纯逻辑重放，这个还测存储层往返。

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
guard arguments.count == 1 else { fail("用法：import-verify <小青账导出.csv> [--exclude-from-net-worth 账户名]...") }

let path = arguments[0]
guard let data = FileManager.default.contents(atPath: path) else { fail("读不到文件：\(path)") }
guard let text = String(data: data, encoding: .utf8) else { fail("文件不是 UTF-8 编码：\(path)") }

let result: ImportResult
do {
    result = try XiaoqingImporter(accountsExcludedFromNetWorth: excludedAccounts).importCSV(text)
} catch {
    fail("解析失败：\(error)")
}

let container: ModelContainer
do {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    container = try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: configuration
    )
    try LibraryService().importResult(result, confirmations: [], into: container)
} catch {
    fail("写入失败：\(error)")
}

let context = ModelContext(container)
let transactions = (try? LibraryService().loadTransactions(from: context)) ?? []
let states = (try? LibraryService().loadAccountStates(from: context)) ?? []
let excluded = Set(states.filter(\.excludedFromNetWorth).map(\.name))
let report = LedgerReplay.run(transactions: transactions, checkpoints: result.checkpoints, excludedFromNetWorth: excluded)

let storedCount = (try? context.fetchCount(FetchDescriptor<Transaction>())) ?? -1
print("文件行数 \(result.rowCount)，库里账单 \(storedCount)，账户 \(states.count)")
print("净资产 \(Money.format(report.netWorth))（未计入 \(Money.format(report.excludedBalance))）")
print("余额快照 \(report.checkpoints.filter(\.passed).count)/\(report.checkpoints.count) 通过")
for state in states {
    let balance = report.balances[state.name] ?? 0
    print("  \(state.name)\(state.isLiability ? " 负债" : "")\(state.excludedFromNetWorth ? " 不计入" : "") \(Money.format(balance))")
}

if storedCount != result.rowCount || !report.allCheckpointsPassed {
    exit(1)
}
