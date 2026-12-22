import Foundation

/// 金额均以分为单位。平均分摊时每位朋友承担相同的整分，余数归付款人。
public enum AdvanceSplit: Equatable, Sendable {
    case full
    case equal(people: Int)
    case custom(Cents)

    public func receivable(total: Cents) -> Cents? {
        guard total > 0 else { return nil }
        switch self {
        case .full: return total
        case .equal(let people):
            guard people >= 2, people <= total else { return nil }
            return (total / people) * (people - 1)
        case .custom(let amount): return amount > 0 && amount <= total ? amount : nil
        }
    }
}

public struct AdvanceStatement: Identifiable, Sendable {
    public let expense: LedgerTransaction
    public let recoveries: [LedgerTransaction]
    public var id: String { expense.id }
    public var original: Cents { expense.advanceAmount ?? 0 }
    public var waived: Cents { expense.advanceWaived ?? 0 }
    public var recovered: Cents { recoveries.reduce(0) { $0 + $1.amount } }
    public var outstanding: Cents { original - waived - recovered }
}

public enum AdvanceLedger {
    public static func statements(_ bills: [LedgerTransaction], asOf now: Date) -> [AdvanceStatement] {
        let active = bills.filter { $0.date <= now && !$0.isPending(asOf: now) }
        let receipts = Dictionary(grouping: active.filter { $0.kind == .advanceRecovery }, by: \.advanceSourceID)
        return active.filter { $0.kind == .expense && $0.advanceAmount != nil }.sorted(by: newest).map {
            AdvanceStatement(expense: $0, recoveries: receipts[$0.id, default: []].sorted(by: newest))
        }
    }

    public static func canMark(_ bill: LedgerTransaction, asOf now: Date) -> Bool {
        bill.kind == .expense && bill.advanceAmount == nil && bill.account != nil
            && !bill.reimbursable && bill.reimbursementClaimID == nil
            && bill.date <= now && !bill.isPending(asOf: now) && bill.netExpense > 0
    }

    /// 记账只选日期。同一自然日的收回可能排在原支出之前。
    public static func validDay(_ receipt: Date, from date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return receipt >= calendar.startOfDay(for: date)
    }

    public static func canLink(_ income: LedgerTransaction, to statement: AdvanceStatement, asOf now: Date) -> Bool {
        income.kind == .income && income.account != nil && income.toAccount == nil
            && income.advanceSourceID == nil && income.loanSourceID == nil && income.reimbursementClaimID == nil
            && income.amount > 0 && income.amount <= statement.outstanding
            && income.date <= now && !income.isPending(asOf: now)
            && validDay(income.date, from: statement.expense.date)
            && validDay(income.effectiveDate, from: statement.expense.effectiveDate)
    }

    private static func newest(_ a: LedgerTransaction, _ b: LedgerTransaction) -> Bool {
        (a.date, a.sequence, a.id) > (b.date, b.sequence, b.id)
    }
}
