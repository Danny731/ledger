import Foundation
import Testing
import LedgerCore

struct CreditCardStatementTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    @Test func periodClosesAtNextMidnightAndMatchesEstimateAcrossYearBoundary() throws {
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day))!
        }
        let start = date(2026, 12, 8)
        let end = date(2027, 1, 8)
        for day in [start, date(2027, 1, 1), end.addingTimeInterval(-1)] {
            let interval = try #require(CreditCardStatement.billingPeriod(containing: day, dayOfMonth: 7, calendar: calendar))
            #expect(interval.start == start && interval.end == end)
            let estimate = try #require(CreditCardStatement.estimateBalances(for: "卡", dayOfMonth: 7, transactions: [],
                                                                          asOf: day, calendar: calendar))
            #expect(estimate.statement.date == date(2026, 12, 7))
            #expect(estimate.nextStatementDate == date(2027, 1, 7))
        }
        #expect(CreditCardStatement.billingPeriod(containing: end, dayOfMonth: 7, calendar: calendar)?.start == end)
        #expect(CreditCardStatement.billingPeriod(containing: end, dayOfMonth: 0, calendar: calendar) == nil)
    }

    @Test func shortMonthsClampWithoutShiftingTheFollowingCycle() throws {
        for year in [2026, 2028] {
            let march = calendar.date(from: DateComponents(year: year, month: 3, day: 1))!
            for day in [29, 30, 31] {
                let february = try #require(CreditCardStatement.billingPeriod(containing: march.addingTimeInterval(-1),
                                                                            dayOfMonth: day, calendar: calendar))
                let next = try #require(CreditCardStatement.billingPeriod(containing: march, dayOfMonth: day, calendar: calendar))
                #expect(february.end == march && next.start == march)
                #expect(next.end == calendar.date(byAdding: .day, value: day, to: march))
            }
        }
    }

    @Test func deferredExpensesAndRefundKeepMonthlyStatsAndAccountBalances() throws {
        let lastDay = try #require(calendar.date(from: DateComponents(year: 2028, month: 12, day: 31, hour: 23)))
        let newYear = try #require(calendar.date(from: DateComponents(year: 2029, month: 1, day: 1)))
        let now = newYear.addingTimeInterval(3600)
        let bills: [LedgerTransaction] = [
            .init(id: "prior", kind: .expense, amount: 10_000, date: lastDay, sequence: 1, account: "卡"),
            .init(id: "a", kind: .expense, amount: 2_500, date: lastDay, sequence: 2, account: "卡", refundedAmount: 50),
            .init(id: "b", kind: .expense, amount: 4_000, fee: -200, date: lastDay, sequence: 3, account: "卡"),
            .init(id: "refund", kind: .refund, amount: 50, date: lastDay, sequence: 4, account: "卡"),
            .init(id: "payment", kind: .repayment, amount: 10_000, fee: -100, date: newYear, sequence: 5,
                  account: "现金", toAccount: "卡"),
            .init(id: "new", kind: .expense, amount: 900, date: newYear, sequence: 6, account: "卡")
        ]
        var moved = bills
        for index in 1...3 {
            moved[index].cardPostingDate = CreditCardStatement.nextPeriodStart(for: bills[index], dayOfMonth: 31, calendar: calendar)
            #expect(moved[index].cardPeriodDate == newYear)
            #expect(CreditCardStatement.nextPeriodStart(for: moved[index], dayOfMonth: 31, calendar: calendar) == newYear)
        }
        let old = try #require(CreditCardStatement.estimateBalances(for: "卡", dayOfMonth: 31, transactions: bills,
                                                                   asOf: now, calendar: calendar))
        let adjusted = try #require(CreditCardStatement.estimateBalances(for: "卡", dayOfMonth: 31, transactions: moved,
                                                                        asOf: now, calendar: calendar))
        #expect(old.statement.amount == 16_250 && old.unbilledAmount() == 900)
        #expect(adjusted.statement.amount == 10_000 && adjusted.unbilledAmount() == 7_150)
        #expect(adjusted.statement.remainingDue(for: "卡", transactions: moved, asOf: now, calendar: calendar) == 0)
        #expect(moved.map(\.date) == bills.map(\.date))
        #expect(moved.map(\.effectiveDate) == bills.map(\.effectiveDate))
        #expect(LedgerStats.monthly(moved, calendar: calendar) == LedgerStats.monthly(bills, calendar: calendar))
        for timestamp in [lastDay, now] {
            let before = LedgerReplay.run(transactions: bills, asOf: timestamp)
            let after = LedgerReplay.run(transactions: moved, asOf: timestamp)
            #expect(after.balances == before.balances && after.netWorth == before.netWorth)
        }
    }

    @Test func deferredPurchaseSkipsCurrentEstimateUntilNextCycleAndCanBeReset() throws {
        let leapDay = try #require(calendar.date(from: DateComponents(year: 2028, month: 2, day: 29, hour: 12)))
        let march = try #require(calendar.date(from: DateComponents(year: 2028, month: 3, day: 1)))
        let april = try #require(calendar.date(from: DateComponents(year: 2028, month: 4, day: 1)))
        var bill = LedgerTransaction(id: "charge", kind: .expense, amount: 740, date: leapDay, sequence: 0, account: "卡")
        bill.cardPostingDate = CreditCardStatement.nextPeriodStart(for: bill, dayOfMonth: 31, calendar: calendar)
        #expect(bill.cardPostingDate == march)
        #expect(!bill.isPending(asOf: leapDay))
        func estimate(at date: Date) throws -> CreditCardStatement.Estimate {
            try #require(CreditCardStatement.estimateBalances(for: "卡", dayOfMonth: 31, transactions: [bill],
                                                             asOf: date, calendar: calendar))
        }
        let current = try estimate(at: leapDay)
        #expect(current.statement.amount == 0 && current.unbilledAmount() == 0)
        let following = try estimate(at: march)
        #expect(following.statement.amount == 0 && following.unbilledAmount() == 740)
        let closed = try estimate(at: april)
        #expect(closed.statement.amount == 740 && closed.unbilledAmount() == 0)
        bill.cardPostingDate = nil
        #expect(bill.cardPeriodDate == leapDay)
        #expect(try estimate(at: march).statement.amount == 740)
    }

    @Test func nextPostingUsesOriginalEffectiveDayAndLeavesRepaymentsAlone() throws {
        let cutoff = try #require(calendar.date(from: DateComponents(year: 2028, month: 6, day: 15)))
        let effective = try #require(calendar.date(byAdding: .day, value: 1, to: cutoff))
        let following = try #require(calendar.date(byAdding: .month, value: 1, to: effective))
        var bill = LedgerTransaction(id: "test", kind: .expense, amount: 500, date: cutoff, sequence: 0,
                                     effectiveDate: effective, account: "卡")
        #expect(bill.cardPeriodDate == effective)
        #expect(CreditCardStatement.nextPeriodStart(for: bill, dayOfMonth: 15, calendar: calendar) == following)
        bill.kind = .repayment
        bill.cardPostingDate = following
        #expect(bill.cardPeriodDate == effective)
        #expect(CreditCardStatement.nextPeriodStart(for: bill, dayOfMonth: 15, calendar: calendar) == nil)
    }

    @Test func closingDayClampsToShortMonthAndChangesAfterMidnight() throws {
        let february = calendar.date(from: DateComponents(year: 2026, month: 2, day: 28, hour: 12))!
        let march = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let onClosingDay = try #require(CreditCardStatement.estimate(
            for: "卡", dayOfMonth: 31, transactions: [], asOf: february, calendar: calendar
        ))
        #expect(onClosingDay.date == calendar.date(from: DateComponents(year: 2026, month: 1, day: 31)))
        let afterClosingDay = try #require(CreditCardStatement.estimate(
            for: "卡", dayOfMonth: 31, transactions: [], asOf: march, calendar: calendar
        ))
        #expect(afterClosingDay.date == calendar.startOfDay(for: february))
    }

    @Test func estimateUsesPostedActivityThroughCutoffAndOnlyDueInstallments() throws {
        func date(_ day: Int, month: Int = 11) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        let bills: [LedgerTransaction] = [
            .init(id: "installment", kind: .expense, amount: 20_000, date: date(7),
                  sequence: 0, account: "卡"),
            .init(id: "first-period", kind: .repayment, amount: 10_000, fee: 800, date: date(15),
                  sequence: 1, toAccount: "卡", installmentPurchaseID: "installment", installmentPaymentID: "payment"),
            .init(id: "second-period", kind: .repayment, amount: 10_000, fee: 800, date: date(7, month: 12),
                  sequence: 2, toAccount: "卡", installmentPurchaseID: "installment"),
            .init(id: "closing-day", kind: .expense, amount: 6000, date: date(12), sequence: 3, account: "卡"),
            .init(id: "payment", kind: .repayment, amount: 10_800, fee: 500, date: date(15),
                  sequence: 4, account: "现金", toAccount: "卡"),
            .init(id: "new-purchase", kind: .expense, amount: 8000, date: date(16), sequence: 5, account: "卡"),
            .init(id: "unposted", kind: .expense, amount: 4000, date: date(11), sequence: 6,
                  effectiveDate: date(15), account: "卡")
        ]
        let now = date(17)
        let statement = try #require(CreditCardStatement.estimate(
            for: "卡", dayOfMonth: 12, transactions: bills, asOf: now, calendar: calendar
        ))
        #expect(statement.date == calendar.startOfDay(for: date(12)))
        #expect(statement.amount == 16_800)
        #expect(statement.remainingDue(for: "卡", transactions: bills, asOf: now, calendar: calendar) == 6000)
    }

    @Test func unbilledShowsNewPlanFirstPeriodAndAllocatesPaymentsToBilledBalanceFirst() throws {
        func date(_ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 12))!
        }
        let december = try #require(calendar.date(byAdding: .month, value: 1, to: date(21)))
        let january = try #require(calendar.date(byAdding: .month, value: 2, to: date(21)))
        let bills: [LedgerTransaction] = [
            .init(id: "closed-charge", kind: .expense, amount: 5000, date: date(19), sequence: 0, account: "卡"),
            .init(id: "payment", kind: .repayment, amount: 7000, fee: 300, date: date(20), sequence: 1,
                  account: "现金", toAccount: "卡"),
            .init(id: "new-plan", kind: .expense, amount: 20_000, date: date(21), sequence: 2, account: "卡"),
            .init(id: "first-period", kind: .repayment, amount: 10_000, fee: 100, date: december, sequence: 3,
                  toAccount: "卡", installmentPurchaseID: "new-plan", installmentBilledDate: date(21)),
            .init(id: "second-period", kind: .repayment, amount: 10_000, date: january, sequence: 4,
                  toAccount: "卡", installmentPurchaseID: "new-plan"),
            .init(id: "refund", kind: .refund, amount: 100, date: date(22), sequence: 5, account: "卡"),
        ]
        let estimate = try #require(CreditCardStatement.estimateBalances(
            for: "卡", dayOfMonth: 19, transactions: bills, asOf: date(29), calendar: calendar
        ))
        #expect(estimate.statement.amount == 5000)
        #expect(estimate.unbilledAmount() == 8000)
        let confirmed = CreditCardStatement(date: estimate.statement.date, amount: 7000)
        #expect(estimate.unbilledAmount(using: confirmed) == 10_000)
    }

    @Test func countsOnlyPostedRepaymentPrincipalAfterClosingDay() {
        func date(_ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 12))!
        }
        let now = date(17)
        let statement = CreditCardStatement(date: date(12), amount: 25_000)
        let payments: [LedgerTransaction] = [
            .init(id: "same-day", kind: .repayment, amount: 4000, date: date(12), sequence: 0, account: "现金", toAccount: "卡"),
            .init(id: "paid", kind: .repayment, amount: 5000, fee: 300, date: date(13), sequence: 1, account: "现金", toAccount: "卡"),
            .init(id: "posted-today", kind: .repayment, amount: 1000, date: now, sequence: 2, account: "现金", toAccount: "卡"),
            .init(id: "future", kind: .repayment, amount: 9000, date: date(18), sequence: 3, account: "现金", toAccount: "卡"),
            .init(id: "schedule", kind: .repayment, amount: 6000, date: date(13), sequence: 4,
                  toAccount: "卡", installmentPurchaseID: "purchase", installmentPaymentID: "paid"),
            .init(id: "other-card", kind: .repayment, amount: 5000, date: date(14), sequence: 5,
                  account: "现金", toAccount: "另一张卡"),
            .init(id: "new-purchase", kind: .expense, amount: 7000, date: date(14), sequence: 6, account: "卡")
        ]
        #expect(statement.remainingDue(for: "卡", transactions: payments, asOf: now, calendar: calendar) == 19_000)
        let excess = LedgerTransaction(id: "excess", kind: .repayment, amount: 30_000, date: now,
                                       sequence: 7, account: "现金", toAccount: "卡")
        #expect(statement.remainingDue(for: "卡", transactions: payments + [excess], asOf: now, calendar: calendar) == 0)
    }

    @Test func unbilledIgnoresUnbilledInstallmentPeriodsUntilManuallyBilled() throws {
        func date(_ day: Int, month: Int = 11) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        let now = date(20)
        var secondPeriod = LedgerTransaction(
            id: "period-2", kind: .repayment, amount: 36_150, fee: 0,
            date: date(20, month: 12), sequence: 2, toAccount: "卡", installmentPurchaseID: "purchase"
        )
        let baseBills: [LedgerTransaction] = [
            .init(id: "purchase", kind: .expense, amount: 72_300, date: date(20, month: 10), sequence: 0, account: "卡"),
            .init(id: "period-1", kind: .repayment, amount: 36_150, fee: 0,
                  date: date(20, month: 10), sequence: 1, toAccount: "卡",
                  installmentPurchaseID: "purchase", installmentBilledDate: date(20, month: 10)),
            secondPeriod
        ]
        // Before billing period 2, neither closed statement (cutoff 11-08) nor unbilled includes period 2.
        let before = try #require(CreditCardStatement.estimateBalances(
            for: "卡", dayOfMonth: 8, transactions: baseBills, asOf: now, calendar: calendar
        ))
        #expect(before.statement.amount == 36_150)
        #expect(before.unbilledAmount() == 0)

        // Billing period 2 on 11-09 immediately puts it into unbilled estimate even though effectiveDate is 12-20.
        secondPeriod.installmentBilledDate = date(9, month: 11)
        let afterBilledOpen = try #require(CreditCardStatement.estimateBalances(
            for: "卡", dayOfMonth: 8, transactions: Array(baseBills.dropLast()) + [secondPeriod], asOf: now, calendar: calendar
        ))
        #expect(afterBilledOpen.statement.amount == 36_150)
        #expect(afterBilledOpen.unbilledAmount() == 36_150)

        // Billing period 2 on or before closing day (11-08) puts it into the closed statement.
        secondPeriod.installmentBilledDate = date(8, month: 11)
        let afterBilledClosed = try #require(CreditCardStatement.estimateBalances(
            for: "卡", dayOfMonth: 8, transactions: Array(baseBills.dropLast()) + [secondPeriod], asOf: now, calendar: calendar
        ))
        #expect(afterBilledClosed.statement.amount == 72_300)
        #expect(afterBilledClosed.unbilledAmount() == 0)
    }

    @Test func editedInstallmentPeriodAmountUsesExactPeriodChargeAndOffsetsOriginalPurchasePrincipal() throws {
        func date(_ day: Int, month: Int = 11) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        let now = date(20)
        let bills: [LedgerTransaction] = [
            .init(id: "purchase", kind: .expense, amount: 60_000, date: date(20, month: 10), sequence: 0, account: "卡"),
            // Edited amounts do not sum to 60_000 (28_000 + 31_000 = 59_000), plus fees.
            .init(id: "period-1", kind: .repayment, amount: 28_000, fee: 200,
                  date: date(20, month: 10), sequence: 1, toAccount: "卡",
                  installmentPurchaseID: "purchase", installmentBilledDate: date(20, month: 10)),
            .init(id: "period-2", kind: .repayment, amount: 31_000, fee: 300,
                  date: date(20, month: 11), sequence: 2, toAccount: "卡",
                  installmentPurchaseID: "purchase", installmentBilledDate: date(9, month: 11))
        ]

        let result = try #require(CreditCardStatement.estimateBalances(
            for: "卡", dayOfMonth: 8, transactions: bills, asOf: now, calendar: calendar
        ))
        #expect(result.statement.amount == 28_200)
        #expect(result.unbilledAmount() == 31_300)
    }
}
