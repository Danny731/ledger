import Foundation

public struct MonthlySummary: Sendable, Equatable {
    public var year: Int
    public var month: Int
    /// 月支出：各笔支出的实付减去已退款部分，加上转账和还款的手续费。
    public var expense: Cents = 0
    /// 月收入：各笔收入的金额合计，不含退款。
    public var income: Cents = 0
    /// 借出合计，不计入收支。
    public var lent: Cents = 0
    public var count: Int = 0
}

public enum LedgerStats {
    /// 单笔账单对收支汇总的贡献。nil 表示不属于该口径。
    public static func contribution(_ transaction: LedgerTransaction, to flow: CategoryFlow) -> Cents? {
        guard !transaction.excludedFromStats else { return nil }
        switch (flow, transaction.kind) {
        case (.expense, .expense): return transaction.netExpense
        case (.expense, .transfer), (.expense, .repayment):
            return transaction.fee == 0 ? nil : transaction.fee
        case (.income, .income): return transaction.amount
        default: return nil
        }
    }

    /// 按自然月汇总。标记为「不计收支」的账单不计入 expense / income。
    ///
    /// 退款不单独计入任何月份：已退金额从原支出自己的月份里减掉。
    public static func monthly(_ transactions: [LedgerTransaction], calendar: Calendar) -> [MonthlySummary] {
        var byMonth: [Int: MonthlySummary] = [:]
        for transaction in transactions {
            let parts = calendar.dateComponents([.year, .month], from: transaction.date)
            guard let year = parts.year, let month = parts.month else { continue }
            var summary = byMonth[year * 100 + month] ?? MonthlySummary(year: year, month: month)
            summary.count += 1
            summary.expense += contribution(transaction, to: .expense) ?? 0
            summary.income += contribution(transaction, to: .income) ?? 0
            if transaction.kind == .lend { summary.lent += transaction.paidAmount }
            byMonth[year * 100 + month] = summary
        }
        return byMonth.sorted { $0.key < $1.key }.map(\.value)
    }
}
