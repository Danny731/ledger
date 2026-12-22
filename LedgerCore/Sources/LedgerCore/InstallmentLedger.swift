import Foundation

public struct InstallmentPlan: Identifiable, Sendable {
    public let purchase: LedgerTransaction
    public let repayments: [LedgerTransaction]
    public var id: String { purchase.id }

    public func pending(asOf now: Date) -> [LedgerTransaction] {
        repayments.filter { $0.isPending(asOf: now) }
    }
}

public enum InstallmentLedger {
    public static func plans(_ bills: [LedgerTransaction]) -> [InstallmentPlan] {
        let installments = bills.filter { $0.kind == .repayment && $0.installmentPurchaseID != nil }
        let byPurchase = Dictionary(grouping: installments, by: \.installmentPurchaseID)
        return bills.compactMap { bill in
            guard bill.kind == .expense, let periods = byPurchase[bill.id] else { return nil }
            let ordered = periods.sorted { ($0.sequence, $0.id) < ($1.sequence, $1.id) }
            return InstallmentPlan(purchase: bill, repayments: ordered)
        }.sorted { ($0.purchase.date, $0.purchase.sequence) > ($1.purchase.date, $1.purchase.sequence) }
    }

    public static func paymentCandidates(for period: LedgerTransaction, in bills: [LedgerTransaction],
                                         asOf now: Date) -> [LedgerTransaction] {
        guard period.kind == .repayment, period.installmentPaymentID == nil, period.isPending(asOf: now),
              let purchaseID = period.installmentPurchaseID,
              let purchase = bills.first(where: { $0.id == purchaseID && $0.kind == .expense }),
              let card = purchase.account, period.toAccount == card, period.paidAmount >= 0 else { return [] }
        let linked = Dictionary(grouping: bills.filter { $0.installmentPaymentID != nil }, by: \.installmentPaymentID)
        return bills.filter { payment in
            guard payment.kind == .repayment, payment.installmentPurchaseID == nil, payment.toAccount == card,
                  let payer = payment.account, payer != card, !payment.isPending(asOf: now),
                  payment.date >= purchase.date, payment.date <= now else { return false }
            let assigned = linked[payment.id]?.reduce(0) { $0 + $1.paidAmount } ?? 0
            return assigned <= payment.amount && period.paidAmount <= payment.amount - assigned
        }.sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) }
    }

    /// 早期排期没有原支出 ID。只识别生成器留下的完整备注，保留为单独的还款账单。
    public static func legacyRepayments(_ bills: [LedgerTransaction]) -> [LedgerTransaction] {
        bills.filter { bill in
            guard bill.kind == .repayment, bill.installmentPurchaseID == nil,
                  bill.note.hasPrefix("第"), bill.note.hasSuffix("期") else { return false }
            let parts = bill.note.dropFirst().dropLast().split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let period = Int(parts[0]), let count = Int(parts[1]),
                  period > 0, period <= count else { return false }
            return bill.note == "第\(period)/\(count)期"
        }.sorted { ($0.effectiveDate, $0.sequence) < ($1.effectiveDate, $1.sequence) }
    }

    public struct UnbilledInstallmentCandidate: Identifiable, Sendable {
        public let plan: InstallmentPlan
        public let period: LedgerTransaction
        public var id: String { period.id }
    }

    /// Returns each plan's earliest unbilled, unlinked installment schedule for `account`.
    public static func nextUnbilledPeriods(for account: String, in bills: [LedgerTransaction]) -> [UnbilledInstallmentCandidate] {
        plans(bills).compactMap { plan in
            guard plan.purchase.account == account,
                  let period = plan.repayments.first(where: {
                      $0.isInstallmentSchedule && $0.installmentBilledDate == nil && $0.installmentPaymentID == nil
                  }) else { return nil }
            return UnbilledInstallmentCandidate(plan: plan, period: period)
        }.sorted {
            ($0.period.effectiveDate, $0.period.sequence, $0.period.id)
                < ($1.period.effectiveDate, $1.period.sequence, $1.period.id)
        }
    }
}
