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

    /// 包含当期账单日全天。end 是账单日次日零点，使用 start..<end 判断归属。
    public static func billingPeriod(containing date: Date, dayOfMonth: Int, calendar: Calendar) -> DateInterval? {
        guard let (previous, current) = boundaries(containing: date, dayOfMonth: dayOfMonth, calendar: calendar)
        else { return nil }
        return DateInterval(start: previous.end, end: current.end)
    }

    /// 从未调整时的日期计算目标，重复操作仍指向原账单的下一期。
    public static func nextPeriodStart(for transaction: LedgerTransaction, dayOfMonth: Int, calendar: Calendar) -> Date? {
        guard transaction.kind == .expense || transaction.kind == .refund else { return nil }
        return billingPeriod(containing: max(transaction.date, transaction.effectiveDate),
                             dayOfMonth: dayOfMonth, calendar: calendar)?.end
    }

    private static func closingDay(in month: Date, day: Int, calendar: Calendar) -> DateInterval? {
        guard let days = calendar.range(of: .day, in: .month, for: month),
              let date = calendar.date(byAdding: .day, value: min(day, days.count) - 1, to: month)
        else { return nil }
        return calendar.dateInterval(of: .day, for: date)
    }

    private static func boundaries(containing date: Date, dayOfMonth: Int, calendar: Calendar)
        -> (DateInterval, DateInterval)? {
        guard (1...31).contains(dayOfMonth),
              let month = calendar.dateInterval(of: .month, for: date)?.start,
              let current = closingDay(in: month, day: dayOfMonth, calendar: calendar) else { return nil }
        let closed = current.end <= date
        guard let adjacent = calendar.date(byAdding: .month, value: closed ? 1 : -1, to: month),
              let other = closingDay(in: adjacent, day: dayOfMonth, calendar: calendar) else { return nil }
        return closed ? (current, other) : (other, current)
    }

    /// Estimates the latest completed statement from posted activity and known installment plans.
    public static func estimate(for account: String, dayOfMonth: Int, transactions: [LedgerTransaction],
                                asOf now: Date, calendar: Calendar) -> CreditCardStatement? {
        estimateBalances(for: account, dayOfMonth: dayOfMonth, transactions: transactions, asOf: now, calendar: calendar)?.statement
    }

    public static func estimateBalances(for account: String, dayOfMonth: Int, transactions: [LedgerTransaction],
                                        asOf now: Date, calendar: Calendar) -> Estimate? {
        guard let (cutoff, next) = boundaries(containing: now, dayOfMonth: dayOfMonth, calendar: calendar)
        else { return nil }

        var closedBalance: Cents = 0
        var openBalance: Cents = 0
        var repayments: Cents = 0
        let posted = transactions.filter { $0.date <= now && !$0.isInstallmentSchedule && !$0.isPending(asOf: now) }
        let postedIDs = Set(posted.map(\.id))
        for bill in posted {
            // 手动顺延的消费或退款已影响账户余额，但可能尚未进入当前周期。
            let postingDate = bill.cardPeriodDate
            guard postingDate < next.end else { continue }
            let isClosed = postingDate < cutoff.end
            for delta in bill.balanceDeltas where delta.account == account {
                if isClosed { closedBalance += delta.delta } else { openBalance += delta.delta }
            }
            if !isClosed && bill.isRepayment(into: account) { repayments += bill.amount }
        }

        // Replace the financed principal in the purchase with charges allocated to statement cycles.
        for plan in InstallmentLedger.plans(transactions) where plan.purchase.account == account && postedIDs.contains(plan.id) {
            guard plan.repayments.contains(where: { $0.toAccount == account }) else { continue }
            let purchaseDate = max(plan.purchase.date, plan.purchase.effectiveDate)
            guard let purchaseMonth = calendar.dateInterval(of: .month, for: purchaseDate)?.start,
                  let purchaseClosing = closingDay(in: purchaseMonth, day: dayOfMonth, calendar: calendar) else { continue }
            if purchaseDate < cutoff.end { closedBalance += plan.purchase.amount } else { openBalance += plan.purchase.amount }
            let firstMonthOffset = purchaseDate < purchaseClosing.end ? 0 : 1
            for (index, period) in plan.repayments.enumerated() where period.toAccount == account {
                guard let cycleMonth = calendar.date(byAdding: .month, value: firstMonthOffset + index, to: purchaseMonth),
                      let cycle = closingDay(in: cycleMonth, day: dayOfMonth, calendar: calendar) else { continue }
                if !period.isInstallmentSchedule {
                    if cycle.end <= cutoff.end {
                        closedBalance -= period.paidAmount
                    } else if cycle.end <= next.end, postedIDs.contains(period.id) {
                        openBalance -= period.paidAmount
                    }
                } else if let billedDate = period.installmentBilledDate {
                    let billedDay = calendar.startOfDay(for: billedDate)
                    if billedDay <= now {
                        if billedDay < cutoff.end {
                            closedBalance -= period.paidAmount
                        } else if billedDay < next.end {
                            openBalance -= period.paidAmount
                        }
                    }
                } else if period.installmentPaymentID.map(postedIDs.contains) == true {
                    // Legacy linked period without explicit billedDate: allocate by statement cycle.
                    if cycle.end <= cutoff.end {
                        closedBalance -= period.paidAmount
                    } else if cycle.end <= next.end {
                        openBalance -= period.paidAmount
                    }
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
