import Foundation
import LedgerCore
import SwiftData

/// 定时记账规则：到周期自动生成普通账单。暂停后不再生成，已生成的不回退。
@Model
public final class RecurringRule {
    /// "" 或 UUID；生成的账单 note 前缀用它关联规则，避免重复补记。
    public var id: String = UUID().uuidString
    /// TransactionKind.rawValue；定时记账主要用 expense / income / transfer。
    public var kind: String = TransactionKind.expense.rawValue
    public var amount: Cents = 0
    public var fee: Cents = 0
    public var category: String = ""
    public var subcategory: String = ""
    public var note: String = ""
    public var account: String = ""
    public var toAccount: String = ""
    /// "monthly:15"（每月 15 号）、"weekly:5"（每周五）、"yearly:315"（每年 3 月 15 日，月*100+日）。
    public var recurrence: String = "monthly:1"
    /// 从这天（含）开始生成。
    public var startDate: Date = Date.now
    /// 最后生成到哪天；nil 表示无限期。改规则不回退它。
    public var lastGeneratedDate: Date = Date(timeIntervalSince1970: 0)
    public var isPaused: Bool = false
    public var createdAt: Date = Date.now

    public init(
        kind: TransactionKind, amount: Cents, fee: Cents = 0,
        category: String? = nil, subcategory: String? = nil, note: String = "",
        account: String, toAccount: String? = nil,
        recurrence: String, startDate: Date
    ) {
        self.id = UUID().uuidString
        self.kind = kind.rawValue
        self.amount = amount
        self.fee = fee
        self.category = category ?? ""
        self.subcategory = subcategory ?? ""
        self.note = note
        self.account = account
        self.toAccount = toAccount ?? ""
        self.recurrence = recurrence
        self.startDate = startDate
        // 开始日期按北京时间的自然日理解，包含当天 09:00 的首期。
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        self.lastGeneratedDate = calendar.startOfDay(for: startDate) - 1
        self.createdAt = Date.now
    }

    public var ruleKind: TransactionKind {
        get { TransactionKind(rawValue: kind) ?? .expense }
        set { kind = newValue.rawValue }
    }
}

/// 周期描述。
public enum Recurrence: Sendable, Equatable {
    case monthly(day: Int)          // 1...28，月末统一用 28 避免越界
    case weekly(weekday: Int)       // 1=周一 ... 7=周日
    case yearly(monthDay: Int)      // 月*100+日，如 315 = 3月15日

    /// 文本形式，存进 RecurringRule.recurrence。
    public var rawValue: String {
        switch self {
        case .monthly(let day): return "monthly:\(day)"
        case .weekly(let weekday): return "weekly:\(weekday)"
        case .yearly(let monthDay): return "yearly:\(monthDay)"
        }
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":")
        guard parts.count == 2, let value = Int(parts[1]) else { return nil }
        switch parts[0] {
        case "monthly" where (1...28).contains(value): self = .monthly(day: value)
        case "weekly" where (1...7).contains(value): self = .weekly(weekday: value)
        case "yearly" where (100...1231).contains(value): self = .yearly(monthDay: value)
        default: return nil
        }
    }

    /// 从 from（不含）到 to（含）之间的全部发生日，按时间升序。北京时间。
    public func occurrences(from: Date, through to: Date, calendar: Calendar) -> [Date] {
        guard from < to else { return [] }
        var dates: [Date] = []
        switch self {
        case .monthly(let day):
            // 直接按组件构造目标日，避开 bySetting 的「就近搜索」语义和时区偏移坑。
            let fromComponents = calendar.dateComponents([.year, .month], from: from)
            var year = fromComponents.year!, month = fromComponents.month!
            while true {
                if let occurrence = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 9)) {
                    if occurrence > to { break }
                    if occurrence > from { dates.append(occurrence) }
                }
                month += 1
                if month > 12 { month = 1; year += 1 }
                // 终止：目标日已越过 to 所在月。
                if let probe = calendar.date(from: DateComponents(year: year, month: month, day: 1)), probe > to { break }
            }
        case .weekly(let weekday):
            // Calendar weekday: 1=周日…7=周六；转周一=1。
            var cursor = calendar.startOfDay(for: from)
            while cursor <= to {
                let swiftWeekday = calendar.component(.weekday, from: cursor)
                let mondayFirst = swiftWeekday == 1 ? 7 : swiftWeekday - 1
                if mondayFirst == weekday,
                   let occurrence = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: cursor),
                   occurrence > from, occurrence <= to {
                    dates.append(occurrence)
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        case .yearly(let monthDay):
            let month = monthDay / 100, day = monthDay % 100
            for year in calendar.component(.year, from: from)...calendar.component(.year, from: to) + 1 {
                if let occurrence = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 9)),
                   occurrence > from, occurrence <= to {
                    dates.append(occurrence)
                }
            }
        }
        return dates
    }
}

/// 定时记账：App 启动/切前台时补记漏掉的周期。
public struct RecurringService: Sendable {
    public init() {}

    /// 补记全部规则从 lastGeneratedDate 到今天（含）的发生日。返回生成的笔数。
    @discardableResult
    public func catchUp(asOf now: Date = .now, into context: ModelContext) throws -> Int {
        let rules = try context.fetch(FetchDescriptor<RecurringRule>()).filter { !$0.isPaused }
        guard !rules.isEmpty else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let accounts = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Account>()).map { ($0.name, $0) })

        var generated = 0
        for rule in rules {
            guard let recurrence = Recurrence(rawValue: rule.recurrence) else { continue }
            let due = recurrence.occurrences(from: rule.lastGeneratedDate, through: now, calendar: calendar)
            guard !due.isEmpty else { continue }
            for date in due {
                let transaction = Transaction(
                    id: UUID().uuidString,
                    kind: rule.ruleKind,
                    amount: rule.amount,
                    fee: rule.fee,
                    date: date,
                    sequence: (try context.fetch(FetchDescriptor<Transaction>()).map(\.sequence).max() ?? -1) + 1,
                    category: rule.category.isEmpty ? nil : rule.category,
                    subcategory: rule.subcategory.isEmpty ? nil : rule.subcategory,
                    note: rule.note,
                    account: accounts[rule.account],
                    toAccount: accounts[rule.toAccount]
                )
                context.insert(transaction)
                generated += 1
            }
            rule.lastGeneratedDate = now
        }
        if generated > 0 { try context.save() }
        return generated
    }
}
