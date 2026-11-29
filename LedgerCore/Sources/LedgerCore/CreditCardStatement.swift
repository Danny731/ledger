import Foundation

/// A card's amount due at the close of a statement day.
public struct CreditCardStatement: Codable, Equatable, Sendable {
    public let date: Date
    public let amount: Cents

    public init(date: Date, amount: Cents) {
        self.date = date
        self.amount = amount
    }

    public struct Estimate: Sendable {
        public let statement: CreditCardStatement
        public let nextStatementDate: Date
        fileprivate let unbilledBalance: Cents
        fileprivate let repayments: Cents
        fileprivate let openingCredit: Cents

        public func unbilledAmount(using confirmedStatement: CreditCardStatement? = nil) -> Cents {
            let confirmed = confirmedStatement.flatMap { $0.date == statement.date ? $0.amount : nil }
            let billedRepayments = min(repayments, confirmed ?? statement.amount)
            let balance = unbilledBalance + openingCredit - billedRepayments
            return balance < 0 ? Int(clamping: balance.magnitude) : 0
        }
    }

    /// Estimates the latest completed statement from posted activity and known installment plans.
    public static func estimate(for account: String, dayOfMonth: Int, transactions: [LedgerTransaction],
                                asOf now: Date, calendar: Calendar) -> CreditCardStatement? {
        estimateBalances(for: account, dayOfMonth: dayOfMonth, transactions: transactions, asOf: now, calendar: calendar)?.statement
    }

    public static func estimateBalances(for account: String, dayOfMonth: Int, transactions: [LedgerTransaction],
                                        asOf now: Date, calendar: Calendar) -> Estimate? {
        guard (1...31).contains(dayOfMonth),
              let month = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        func closingDay(in month: Date) -> DateInterval? {
            guard let days = calendar.range(of: .day, in: .month, for: month),
                  let date = calendar.date(byAdding: .day, value: min(dayOfMonth, days.count) - 1, to: month)
            else { return nil }
            return calendar.dateInterval(of: .day, for: date)
        }
        guard let current = closingDay(in: month) else { return nil }
        let cutoff: DateInterval
        let next: DateInterval
        if current.end <= now {
            cutoff = current
            guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: month),
                  let upcoming = closingDay(in: nextMonth) else { return nil }
            next = upcoming
        } else {
            guard let previousMonth = calendar.date(byAdding: .month, value: -1, to: month),
                  let previous = closingDay(in: previousMonth) else { return nil }
            cutoff = previous
            next = current
        }

        var closedBalance: Cents = 0
        var openBalance: Cents = 0
        var repayments: Cents = 0
        let posted = transactions.filter { $0.date <= now && !$0.isInstallmentSchedule && !$0.isPending(asOf: now) }
        let postedIDs = Set(posted.map(\.id))
        for bill in posted {
            let isClosed = max(bill.date, bill.effectiveDate) < cutoff.end
            for delta in bill.balanceDeltas where delta.account == account {
                if isClosed { closedBalance += delta.delta } else { openBalance += delta.delta }
            }
            if !isClosed && bill.isRepayment(into: account) { repayments += bill.amount }
        }

        // Replace the financed principal in the purchase with charges allocated to statement cycles.
        for plan in InstallmentLedger.plans(transactions) where plan.purchase.account == account && postedIDs.contains(plan.id) {
            let purchaseDate = max(plan.purchase.date, plan.purchase.effectiveDate)
            guard let purchaseMonth = calendar.dateInterval(of: .month, for: purchaseDate)?.start,
                  let purchaseClosing = closingDay(in: purchaseMonth) else { continue }
            let firstMonthOffset = purchaseDate < purchaseClosing.end ? 0 : 1
            for (index, period) in plan.repayments.enumerated() where period.toAccount == account {
                guard let cycleMonth = calendar.date(byAdding: .month, value: firstMonthOffset + index, to: purchaseMonth),
                      let cycle = closingDay(in: cycleMonth) else { continue }
                if purchaseDate < cutoff.end { closedBalance += period.amount } else { openBalance += period.amount }
                if cycle.end <= cutoff.end {
                    closedBalance -= period.paidAmount
                } else if cycle.end <= next.end,
                          index == 0 || period.effectiveDate <= now || period.installmentPaymentID.map(postedIDs.contains) == true {
                    // Before close, later installments enter the estimate when due or when a payment is posted.
                    openBalance -= period.paidAmount
                }
            }
        }

        let statement = CreditCardStatement(date: cutoff.start, amount: closedBalance < 0 ? Int(clamping: closedBalance.magnitude) : 0)
        return Estimate(statement: statement, nextStatementDate: next.start, unbilledBalance: openBalance,
                        repayments: repayments, openingCredit: max(0, closedBalance))
    }

    public func remainingDue(for account: String, transactions: [LedgerTransaction],
                             asOf now: Date, calendar: Calendar) -> Cents {
        guard let closingDay = calendar.dateInterval(of: .day, for: date) else { return amount }
        var remaining = amount
        for bill in transactions where remaining > 0 {
            guard bill.isRepayment(into: account), !bill.isInstallmentSchedule, !bill.isPending(asOf: now),
                  max(bill.date, bill.effectiveDate) >= closingDay.end, bill.date <= now else { continue }
            remaining -= min(remaining, bill.amount)
        }
        return remaining
    }
}

private extension LedgerTransaction {
    func isRepayment(into account: String) -> Bool {
        kind == .repayment && toAccount == account && self.account != account && amount > 0
    }
}
