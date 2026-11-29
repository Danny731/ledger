import Foundation
import LedgerCore

// 用法：xiaoqing-check <小青账导出.csv> [--exclude-from-net-worth 账户名]...
// 只读校验：解析导出文件、重放余额、与文件内的余额快照对账。不写入任何数据。
// 时间一律按北京时间解释，与设备所在时区无关。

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
guard arguments.count == 1 else {
    fail("用法：xiaoqing-check <小青账导出.csv> [--exclude-from-net-worth 账户名]...")
}

let path = arguments[0]
guard let data = FileManager.default.contents(atPath: path) else { fail("读不到文件：\(path)") }
guard let text = String(data: data, encoding: .utf8) else { fail("文件不是 UTF-8 编码：\(path)") }

let timeZone = XiaoqingImporter.exportTimeZone
let result: ImportResult
do {
    result = try XiaoqingImporter(accountsExcludedFromNetWorth: excludedAccounts).importCSV(text)
} catch XiaoqingImportError.unknownAccounts(let names) {
    fail("文件里没有这些账户：\(names.joined(separator: "、"))")
} catch XiaoqingImportError.empty {
    fail("文件是空的")
} catch XiaoqingImportError.missingColumns(let columns) {
    fail("缺少必需的列：\(columns.joined(separator: "、"))")
} catch {
    fail("导入失败：\(error)")
}

func pad(_ text: String, _ width: Int) -> String {
    // 中文字符占两个显示宽度
    let displayWidth = text.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) }
    return text + String(repeating: " ", count: max(0, width - displayWidth))
}
func right(_ text: String, _ width: Int) -> String {
    String(repeating: " ", count: max(0, width - text.count)) + text
}

let excludedNames = result.accounts.filter(\.excludedFromNetWorth).map(\.name)
let report = LedgerReplay.run(
    transactions: result.transactions, checkpoints: result.checkpoints, excludedFromNetWorth: Set(excludedNames)
)
let errors = result.issues.filter { $0.severity == .error }
let warnings = result.issues.filter { $0.severity == .warning }
let infos = result.issues.filter { $0.severity == .info }

print("文件行数 \(result.rowCount)，成功导入 \(result.transactions.count)，跳过 \(errors.count)，时区 \(timeZone.identifier)")
if let first = result.transactions.first, let last = result.transactions.last {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    print("时间范围 \(formatter.string(from: first.date)) → \(formatter.string(from: last.date))")
}

print("\n账单类型")
let labels: [(TransactionKind, String)] = [
    (.expense, "支出"), (.income, "收入"), (.transfer, "转账"), (.repayment, "还款"), (.refund, "退款"),
    (.lend, "借出"), (.borrow, "借入"), (.openingBalance, "初始余额"), (.adjustment, "余额调整"),
]
for (kind, label) in labels {
    let count = result.transactions.filter { $0.kind == kind }.count
    if count > 0 { print("  \(pad(label, 10))\(right(String(count), 5))") }
}

print("\n账户（\(result.accounts.count) 个）")
print("  \(pad("名称", 18))\(pad("类型", 6))\(right("初始余额", 10))\(right("当前余额", 14))\(right("笔数", 6))")
for account in result.accounts {
    let opening = account.openingBalance.map(Money.format) ?? "—"
    let balance = Money.format(report.balances[account.name] ?? 0)
    print("  \(pad(account.name, 18))\(pad(account.isLiability ? "负债" : "资产", 6))\(right(opening, 14))\(right(balance, 16))\(right(String(account.transactionCount), 8))\(account.excludedFromNetWorth ? "  不计入净资产" : "")")
}
print("  净资产 \(Money.format(report.netWorth))")
if !excludedNames.isEmpty {
    print("  未计入：\(excludedNames.joined(separator: "、"))，余额合计 \(Money.format(report.excludedBalance))")
}

print("\n余额快照对账（\(report.checkpoints.filter(\.passed).count)/\(report.checkpoints.count) 通过）")
for check in report.checkpoints {
    let mark = check.passed ? "✓" : "✗"
    var line = "  \(mark) 第 \(check.checkpoint.line) 行 \(pad(check.checkpoint.account, 10)) 记录 \(Money.format(check.checkpoint.expectedBefore)) → \(Money.format(check.checkpoint.expectedAfter))"
    if !check.passed { line += "，推算 \(Money.format(check.actualBefore)) → \(Money.format(check.actualAfter))" }
    print(line)
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = timeZone
print("\n月度汇总")
print("  \(pad("月份", 9))\(right("支出", 14))\(right("收入", 14))\(right("借出", 12))\(right("笔数", 7))")
for month in LedgerStats.monthly(result.transactions, calendar: calendar) {
    let name = "\(month.year)-\(month.month < 10 ? "0" : "")\(month.month)"
    print("  \(pad(name, 9))\(right(Money.format(month.expense), 16))\(right(Money.format(month.income), 16))\(right(Money.format(month.lent), 12))\(right(String(month.count), 7))")
}

print("\n分类")
for category in result.categories {
    let children = category.subcategories.isEmpty ? "" : "：" + category.subcategories.joined(separator: "、")
    print("  [\(category.flow == .expense ? "支出" : "收入")] \(category.name)（\(category.usageCount)）\(children)")
}

for (title, group) in [("错误（已跳过）", errors), ("警告（已导入，需确认）", warnings), ("提示", infos)] where !group.isEmpty {
    print("\n\(title) \(group.count) 条")
    for issue in group { print("  第 \(issue.line) 行：\(issue.message)") }
}

exit(errors.isEmpty && report.allCheckpointsPassed ? 0 : 1)
