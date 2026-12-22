import CryptoKit
import Foundation

public struct ImportIssue: Sendable, Equatable {
    public enum Severity: String, Sendable {
        /// 该行无法导入，已跳过。
        case error
        /// 已导入，但有内容是按推断处理的，需要人工确认。
        case warning
        /// 仅提示。
        case info
    }

    public var severity: Severity
    /// CSV 中的行号（表头为第 1 行）。
    public var line: Int
    public var message: String
}

/// 「资产余额修改 A>>B」备注里记录的余额快照，用来校验导入后的余额推算是否正确。
public struct BalanceCheckpoint: Sendable, Equatable {
    public var sequence: Int
    public var line: Int
    public var account: String
    public var expectedBefore: Cents
    public var expectedAfter: Cents
}

public struct ImportResult: Sendable {
    /// 按时间从早到晚。
    public var transactions: [LedgerTransaction]
    /// 按首次出现的时间排序。
    public var accounts: [ImportedAccount]
    /// 按使用次数从多到少。
    public var categories: [ImportedCategory]
    public var checkpoints: [BalanceCheckpoint]
    public var issues: [ImportIssue]
    /// 文件中的数据行数（不含表头）。
    public var rowCount: Int
}

public enum XiaoqingImportError: Error, Equatable {
    case empty
    case missingColumns([String])
    /// 指定为「不计入净资产」的账户在文件里不存在（多半是名称写错）。
    case unknownAccounts([String])
}

/// 小青账「账单导出」CSV 的导入器。
///
/// 导出格式的语义由真实导出文件推断，没有官方格式文档：
/// - `账单类型` 为 普通收支 / 转账 / 退款 / 借款，`收支类型` 为 支出 / 收入 / 其他。
/// - 转账行：`账户名称` 为转出方，`转入账户名称` 为转入方；只有一方时是初始余额、余额调整或单边转账。
/// - 收款方收到 `金额` 原值：已用文件内的余额快照验证。
/// - `手续费` 带符号，负数按优惠处理，付款方实付 `金额 + 手续费`：这一条余额快照区分不出来，
///   依据是这样算出的账户余额更合理，需要和小青账资产页的余额核对。
/// - 文件按时间倒序排列，时间只精确到分钟，同一分钟内的先后只能靠行序。
/// - 时间不带时区，一律按北京时间解释，与设备所在时区无关。
public struct XiaoqingImporter: Sendable {
    /// 导出文件里的时间不带时区，一律按北京时间解释。
    public static let exportTimeZone = TimeZone(identifier: "Asia/Shanghai")!

    /// 不计入净资产的账户名称。这是小青账里的账户设置，导出文件不包含，只能在导入时指定。
    public var accountsExcludedFromNetWorth: Set<String>

    public init(accountsExcludedFromNetWorth: Set<String> = []) {
        self.accountsExcludedFromNetWorth = accountsExcludedFromNetWorth
    }

    enum Column: String, CaseIterable {
        case flow = "收支类型"
        case billType = "账单类型"
        case amount = "金额"
        case fee = "手续费"
        case excludedFromStats = "不计收支"
        case excludedFromBudget = "不计预算"
        case category = "分类"
        case subcategory = "子分类"
        case date = "记账日期"
        case note = "备注信息"
        case tags = "标签"
        case reimbursement = "报销状态"
        case refundStatus = "退款状态"
        case refundAmount = "退款金额"
        case book = "账本名称"
        case account = "账户名称"
        case toAccount = "转入账户名称"
        case loanAccount = "借款账户名称"

        static let required: [Column] = [.flow, .billType, .amount, .date, .account]
    }

    public func importCSV(_ text: String) throws -> ImportResult {
        let table = CSV.parse(text)
        guard let header = table.first else { throw XiaoqingImportError.empty }

        var columnIndex: [String: Int] = [:]
        for (index, name) in header.enumerated() {
            columnIndex[name.trimmingCharacters(in: .whitespaces)] = index
        }
        let missing = Column.required.filter { columnIndex[$0.rawValue] == nil }.map(\.rawValue)
        guard missing.isEmpty else { throw XiaoqingImportError.missingColumns(missing) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.exportTimeZone

        var issues: [ImportIssue] = []
        var transactions: [LedgerTransaction] = []
        var checkpoints: [BalanceCheckpoint] = []
        var fingerprintCounts: [String: Int] = [:]
        var openingBalances: [String: Cents] = [:]
        var accountOrder: [String] = []
        var accountUsage: [String: Int] = [:]
        var repaymentTargets: Set<String> = []
        var categoryUsage: [CategoryKey: Int] = [:]
        var subcategoryUsage: [CategoryKey: [String: Int]] = [:]

        func touch(_ account: String?) {
            guard let account else { return }
            if accountUsage[account] == nil { accountOrder.append(account) }
            accountUsage[account, default: 0] += 1
        }

        // 文件是时间倒序的，反过来处理，让 sequence 0 对应最早的一笔。
        let dataRows = Array(table.dropFirst().enumerated()).reversed()
        for (offset, row) in dataRows {
            let line = offset + 2

            func value(_ column: Column) -> String {
                guard let index = columnIndex[column.rawValue], index < row.count else { return "" }
                return row[index].trimmingCharacters(in: .whitespaces)
            }
            func optional(_ column: Column) -> String? {
                let text = value(column)
                return text.isEmpty ? nil : text
            }
            func flag(_ column: Column) -> Bool {
                switch value(column) {
                case "是": return true
                case "否", "": return false
                default:
                    issues.append(.init(severity: .warning, line: line, message: "「\(column.rawValue)」的值「\(value(column))」无法识别，按「否」处理"))
                    return false
                }
            }
            func fail(_ message: String) {
                issues.append(.init(severity: .error, line: line, message: message))
            }

            let flow = value(.flow)
            let billType = value(.billType)
            let category = optional(.category)
            let note = value(.note)

            let kind: TransactionKind
            switch (billType, flow) {
            case ("普通收支", "支出"): kind = .expense
            case ("普通收支", "收入"): kind = .income
            case ("转账", _):
                if note.hasPrefix(Self.openingBalanceMarker) {
                    kind = .openingBalance
                } else if note.contains(Self.adjustmentMarker) {
                    kind = .adjustment
                } else if category == "还款" {
                    kind = .repayment
                } else {
                    kind = .transfer
                }
            case ("退款", "收入"): kind = .refund
            case ("借款", "支出"): kind = .lend
            case ("借款", "收入"): kind = .borrow
            default:
                fail("无法识别的账单类型组合：收支类型「\(flow)」+ 账单类型「\(billType)」")
                continue
            }

            guard let amount = Money.parse(value(.amount)) else {
                fail("金额「\(value(.amount))」无法解析")
                continue
            }
            guard amount >= 0 else {
                fail("金额为负数（\(value(.amount))），含义不明确")
                continue
            }
            guard let date = Self.parseDate(value(.date), calendar: calendar) else {
                fail("记账日期「\(value(.date))」无法解析")
                continue
            }

            var fee = 0
            if let feeText = optional(.fee) {
                if let parsed = Money.parse(feeText) {
                    fee = parsed
                } else {
                    issues.append(.init(severity: .warning, line: line, message: "手续费「\(feeText)」无法解析，按 0 处理"))
                }
            }

            var refundedAmount: Cents?
            if flag(.refundStatus) {
                refundedAmount = optional(.refundAmount).flatMap(Money.parse)
                if kind == .expense, refundedAmount == nil {
                    issues.append(.init(severity: .warning, line: line, message: "已标记退款但没有退款金额"))
                }
            }

            let account = optional(.account)
            let toAccount = optional(.toAccount)
            let sequence = transactions.count

            if kind.isTransferLike {
                if account == nil, toAccount == nil {
                    issues.append(.init(severity: .warning, line: line, message: "转账的转出和转入账户都为空，不影响任何余额"))
                } else if kind == .transfer || kind == .repayment, account == nil || toAccount == nil {
                    issues.append(.init(severity: .info, line: line, message: "单边转账：只有\(account == nil ? "转入" : "转出")账户，对方账户未记录"))
                }
            } else {
                if account == nil {
                    issues.append(.init(severity: .warning, line: line, message: "没有账户，不影响任何余额"))
                }
                if !kind.isOutflow, fee != 0 {
                    issues.append(.init(severity: .warning, line: line, message: "收入类账单带手续费 \(Money.format(fee))，未计入余额（导出样本中没有出现过这种情况）"))
                }
                if toAccount != nil {
                    issues.append(.init(severity: .warning, line: line, message: "非转账账单带有转入账户「\(toAccount!)」，已忽略"))
                }
            }
            if let loanAccount = optional(.loanAccount) {
                issues.append(.init(severity: .warning, line: line, message: "借款账户「\(loanAccount)」未导入（导出样本中该列始终为空，语义未知）"))
            }
            if kind == .borrow {
                issues.append(.init(severity: .warning, line: line, message: "借入账单按资金流入处理（导出样本中没有出现过这种情况）"))
            }

            switch kind {
            case .openingBalance:
                // 负债账户的初始余额记成「从该账户转出」。
                if let owner = toAccount ?? account {
                    let signed = toAccount != nil ? amount : -amount
                    if openingBalances[owner] != nil {
                        issues.append(.init(severity: .warning, line: line, message: "账户「\(owner)」有多条初始余额记录"))
                    }
                    openingBalances[owner, default: 0] += signed
                    let recorded = Money.parse(String(note.dropFirst(Self.openingBalanceMarker.count)).replacingOccurrences(of: "初期余额", with: ""))
                    if let recorded, recorded != signed {
                        issues.append(.init(severity: .warning, line: line, message: "初始余额备注为 \(Money.format(recorded))，但按账户方向推算为 \(Money.format(signed))"))
                    }
                }
            case .adjustment:
                if let owner = toAccount ?? account, let (before, after) = Self.parseAdjustment(note) {
                    checkpoints.append(.init(sequence: sequence, line: line, account: owner, expectedBefore: before, expectedAfter: after))
                } else {
                    issues.append(.init(severity: .warning, line: line, message: "余额调整的备注无法解析，不能用于校验"))
                }
            case .repayment:
                if let toAccount { repaymentTargets.insert(toAccount) }
            case .expense, .income:
                if let category {
                    let key = CategoryKey(flow: kind == .expense ? .expense : .income, name: category)
                    categoryUsage[key, default: 0] += 1
                    if let subcategory = optional(.subcategory) {
                        subcategoryUsage[key, default: [:]][subcategory, default: 0] += 1
                    }
                }
            case .transfer, .refund, .lend, .borrow, .reimbursement, .loanRecovery, .advanceRecovery:
                break
            }

            touch(account)
            touch(toAccount)

            let rawRow = row.joined(separator: "\u{1F}")
            let occurrence = fingerprintCounts[rawRow, default: 0]
            fingerprintCounts[rawRow] = occurrence + 1

            transactions.append(
                LedgerTransaction(
                    id: Self.fingerprint(rawRow, occurrence: occurrence),
                    kind: kind, amount: amount, fee: fee, date: date, sequence: sequence,
                    category: category, subcategory: optional(.subcategory), note: note,
                    tags: Self.splitTags(value(.tags)),
                    account: account, toAccount: toAccount,
                    excludedFromStats: flag(.excludedFromStats),
                    excludedFromBudget: flag(.excludedFromBudget),
                    reimbursable: flag(.reimbursement),
                    refundedAmount: refundedAmount, book: optional(.book)
                )
            )
        }

        // 名称写错时宁可失败，也不要悄悄把该账户算进净资产。
        let unknown = accountsExcludedFromNetWorth.subtracting(accountOrder).sorted()
        guard unknown.isEmpty else { throw XiaoqingImportError.unknownAccounts(unknown) }

        let accounts = accountOrder.map { name in
            let opening = openingBalances[name]
            return ImportedAccount(
                name: name, openingBalance: opening,
                isLiability: (opening ?? 0) < 0 || repaymentTargets.contains(name),
                excludedFromNetWorth: accountsExcludedFromNetWorth.contains(name),
                transactionCount: accountUsage[name] ?? 0
            )
        }
        let categories = categoryUsage
            .map { key, count in
                let children = (subcategoryUsage[key] ?? [:]).sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
                return ImportedCategory(flow: key.flow, name: key.name, subcategories: children, usageCount: count)
            }
            .sorted { ($0.flow.rawValue, $1.usageCount, $0.name) < ($1.flow.rawValue, $0.usageCount, $1.name) }

        return ImportResult(
            transactions: transactions, accounts: accounts, categories: categories, checkpoints: checkpoints,
            issues: issues.sorted { $0.line < $1.line }, rowCount: table.count - 1
        )
    }

    // MARK: - 解析细节

    static let openingBalanceMarker = "【资产初始化】"
    static let adjustmentMarker = "资产余额修改"

    private struct CategoryKey: Hashable {
        var flow: CategoryFlow
        var name: String
    }

    /// 解析 "2026-3-5 9:5" 这种不补零、精确到分钟的时间；也接受带秒的写法。
    static func parseDate(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let day = parts[0].split(separator: "-").map { Int($0) }
        let time = parts[1].split(separator: ":").map { Int($0) }
        guard day.count == 3, time.count == 2 || time.count == 3 else { return nil }
        guard let year = day[0], let month = day[1], let dayOfMonth = day[2], let hour = time[0], let minute = time[1] else { return nil }
        var second = 0
        if time.count == 3 {
            guard let parsed = time[2] else { return nil }
            second = parsed
        }

        let components = DateComponents(year: year, month: month, day: dayOfMonth, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components) else { return nil }
        // Calendar 会把 13 月、32 日这类越界值进位，这里拒绝它们。
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard check.year == year, check.month == month, check.day == dayOfMonth, check.hour == hour, check.minute == minute, check.second == second else { return nil }
        return date
    }

    /// 解析 "【转入】资产余额修改 -560.00>>-550.00" → (-56000, -55000)。
    static func parseAdjustment(_ note: String) -> (before: Cents, after: Cents)? {
        guard let marker = note.range(of: adjustmentMarker) else { return nil }
        let parts = note[marker.upperBound...].components(separatedBy: ">>")
        guard parts.count == 2, let before = Money.parse(parts[0]), let after = Money.parse(parts[1]) else { return nil }
        return (before, after)
    }

    public static func splitTags(_ text: String) -> [String] {
        text.split(whereSeparator: { ",，;；|、 ".contains($0) }).map(String.init)
    }

    static func fingerprint(_ rawRow: String, occurrence: Int) -> String {
        let digest = SHA256.hash(data: Data("\(rawRow)\u{1E}\(occurrence)".utf8))
        return "xq-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
