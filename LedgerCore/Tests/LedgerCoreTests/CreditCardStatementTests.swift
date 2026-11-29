import Foundation
import Testing
import LedgerCore

struct CreditCardStatementTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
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
                  toAccount: "卡", installmentPurchaseID: "new-plan"),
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
}
