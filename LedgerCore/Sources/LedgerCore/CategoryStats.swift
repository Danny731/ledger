import Foundation

/// 分类维度的月度汇总，供饼图使用。口径与 MonthlySummary 的 expense 一致：
/// 支出按实付减已退款；退款流水不单独计入，转账/还款手续费不归属分类。
public struct CategoryBreakdown: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    /// 该分类（或子分类）的支出合计。
    public var amount: Cents
    public var count: Int
}

public enum CategoryStats {
    public static let uncategorizedName = "未分类"
    /// 按分类汇总某月的支出。exclude 统计口径与 LedgerStats 一致。
    public static func expenseByCategory(_ transactions: [LedgerTransaction], calendar: Calendar, year: Int, month: Int) -> [CategoryBreakdown] {
        breakdown(transactions, calendar: calendar, year: year, month: month, key: { $0.category ?? uncategorizedName })
    }

    /// 按子分类汇总某月的支出；无子分类的账单归入其分类名下。
    public static func expenseBySubcategory(_ transactions: [LedgerTransaction], calendar: Calendar, year: Int, month: Int) -> [CategoryBreakdown] {
        breakdown(transactions, calendar: calendar, year: year, month: month, key: { $0.subcategory ?? $0.category ?? uncategorizedName })
    }

    /// 与分类图/支出日历同口径的贡献账单。调用者传入已生效账单；退款行、
    /// 转账手续费和“不计收支”不在此列表中，退款额从原支出扣减。
    /// 子分类与现有汇总一致：同名子分类合并，无子分类时回退到主分类名。
    public static func expenseTransactions(
        _ transactions: [LedgerTransaction], calendar: Calendar, year: Int, month: Int,
        day: Int? = nil, category: String? = nil, bySubcategory: Bool = false
    ) -> [LedgerTransaction] {
        transactions.filter { transaction in
            guard transaction.kind == .expense, !transaction.excludedFromStats else { return false }
            let parts = calendar.dateComponents([.year, .month, .day], from: transaction.date)
            guard parts.year == year, parts.month == month else { return false }
            if let day, parts.day != day { return false }
            if let category {
                let key = bySubcategory ? (transaction.subcategory ?? transaction.category ?? uncategorizedName) : (transaction.category ?? uncategorizedName)
                guard key == category else { return false }
            }
            return true
        }.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
    }

    private static func breakdown(
        _ transactions: [LedgerTransaction], calendar: Calendar, year: Int, month: Int,
        key: (LedgerTransaction) -> String?
    ) -> [CategoryBreakdown] {
        var amounts: [String: Cents] = [:]
        var counts: [String: Int] = [:]
        for transaction in expenseTransactions(transactions, calendar: calendar, year: year, month: month) {
            guard let name = key(transaction) else { continue }
            amounts[name, default: 0] += transaction.netExpense
            counts[name, default: 0] += 1
        }
        return amounts
            .map { CategoryBreakdown(name: $0.key, amount: $0.value, count: counts[$0.key] ?? 0) }
            .sorted { ($0.amount, $1.name) > ($1.amount, $0.name) }
    }

    /// 某月每一天的支出合计，供日历视图着色。
    public static func expenseByDay(_ transactions: [LedgerTransaction], calendar: Calendar, year: Int, month: Int) -> [Int: Cents] {
        var byDay: [Int: Cents] = [:]
        for transaction in expenseTransactions(transactions, calendar: calendar, year: year, month: month) {
            byDay[calendar.component(.day, from: transaction.date), default: 0] += transaction.netExpense
        }
        return byDay
    }
}
