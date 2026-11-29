import Foundation

public struct LoanStatement: Identifiable, Sendable {
    public let loan: LedgerTransaction
    public let recoveries: [LedgerTransaction]
    public var id: String { loan.id }
    public var recovered: Cents { recoveries.reduce(0) { $0 + $1.amount } }
    public var outstanding: Cents { loan.amount - recovered }
}

public enum LoanLedger {
    public static func statements(_ bills: [LedgerTransaction], asOf now: Date) -> [LoanStatement] {
        let effective = bills.filter { $0.date <= now && !$0.isPending(asOf: now) }
        let recoveries = Dictionary(grouping: effective.filter { $0.kind == .loanRecovery }, by: \.loanSourceID)
        return effective.filter { $0.kind == .lend && $0.amount > 0 }.sorted(by: newestFirst).map { loan in
            LoanStatement(loan: loan, recoveries: recoveries[loan.id, default: []].sorted(by: newestFirst))
        }
    }

    public static func eligibleIncome(_ bills: [LedgerTransaction], for statement: LoanStatement, asOf now: Date) -> [LedgerTransaction] {
        bills.filter {
            $0.kind == .income && $0.loanSourceID == nil && $0.reimbursementClaimID == nil
                && $0.amount > 0 && $0.amount <= statement.outstanding && $0.account != nil && $0.toAccount == nil
                && $0.date >= statement.loan.date && $0.date <= now && !$0.isPending(asOf: now)
                && $0.effectiveDate >= statement.loan.effectiveDate
        }.sorted(by: newestFirst)
    }

    private static func newestFirst(_ lhs: LedgerTransaction, _ rhs: LedgerTransaction) -> Bool {
        (lhs.date, lhs.sequence, lhs.id) > (rhs.date, rhs.sequence, rhs.id)
    }
}
