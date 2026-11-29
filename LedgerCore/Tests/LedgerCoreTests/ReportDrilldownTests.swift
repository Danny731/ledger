import Foundation
import Testing
@testable import LedgerCore

@Suite struct ReportDrilldownTests {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }
    private func date(_ year: Int = 2026, _ month: Int = 11, _ day: Int = 12, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    private func bill(_ id: String, _ kind: TransactionKind = .expense, category: String? = "餐饮",
                      subcategory: String? = nil, day: Int = 12, month: Int = 11, fee: Cents = 0,
                      refund: Cents? = nil, excluded: Bool = false, budgetExcluded: Bool = false,
                      sequence: Int = 0) -> LedgerTransaction {
        LedgerTransaction(id: id, kind: kind, amount: 1000, fee: fee, date: date(2026, month, day), sequence: sequence,
                          category: category, subcategory: subcategory, excludedFromStats: excluded,
                          excludedFromBudget: budgetExcluded, refundedAmount: refund)
    }
    private func sum(_ bills: [LedgerTransaction]) -> Cents {
        bills.reduce(0) { $0 + $1.paidAmount - ($1.refundedAmount ?? 0) }
    }

    @Test func categoryAndDayDrilldownsExactlyMatchAggregates() {
        let values = [bill("fee", fee: 50, refund: 200), bill("discount", subcategory: "午餐", fee: -30),
                      bill("fullRefund", refund: 1000), bill("excludedBudget", budgetExcluded: true),
                      bill("uncategorized", category: nil), bill("excluded", excluded: true),
                      bill("income", .income), bill("refund", .refund), bill("transfer", .transfer, fee: 10),
                      bill("repayment", .repayment, fee: 20), bill("differentMonth", month: 10), bill("nextDay", day: 13)]
        for entry in CategoryStats.expenseByCategory(values, calendar: calendar, year: 2026, month: 11) {
            let rows = CategoryStats.expenseTransactions(values, calendar: calendar, year: 2026, month: 11, category: entry.name)
            #expect(rows.count == entry.count)
            #expect(sum(rows) == entry.amount)
        }
        for (day, amount) in CategoryStats.expenseByDay(values, calendar: calendar, year: 2026, month: 11) {
            #expect(sum(CategoryStats.expenseTransactions(values, calendar: calendar, year: 2026, month: 11, day: day)) == amount)
        }
        let day = CategoryStats.expenseTransactions(values, calendar: calendar, year: 2026, month: 11, day: 12)
        #expect(Set(day.map(\.id)) == ["fee", "discount", "fullRefund", "excludedBudget", "uncategorized"])
    }

    @Test func subcategoryMergesNamesAndFallsBackExactlyLikeChart() {
        let values = [bill("a", subcategory: "其他"), bill("b", category: "交通", subcategory: "其他"),
                      bill("fallback", category: "其他"), bill("notThisKey", category: "其他", subcategory: "午餐")]
        let rows = CategoryStats.expenseTransactions(values, calendar: calendar, year: 2026, month: 11,
                                                     category: "其他", bySubcategory: true)
        #expect(Set(rows.map(\.id)) == ["a", "b", "fallback"])
        let aggregate = CategoryStats.expenseBySubcategory(values, calendar: calendar, year: 2026, month: 11).first { $0.name == "其他" }
        #expect(aggregate?.amount == sum(rows))
        #expect(aggregate?.count == rows.count)
    }

    @Test func dayFilterUsesBeijingMidnightAndMonthYearBoundaries() {
        var before = bill("before")
        before.date = date(2026, 11, 12, 0).addingTimeInterval(-1)
        var after = before
        after.id = "after"
        after.date = after.date.addingTimeInterval(1)
        var oldYear = bill("oldYear")
        oldYear.date = date(2025, 11, 12)
        #expect(CategoryStats.expenseTransactions([before, after, oldYear], calendar: calendar,
                                                  year: 2026, month: 11, day: 12).map(\.id) == ["after"])
    }

    @Test func effectiveInputExcludesPendingAndSortsNewestFirstWithSequence() {
        var pending = bill("pending")
        pending.effectiveDate = date(2026, 12, 1)
        let effective = LedgerTransaction.effectiveOnly([pending, bill("early", day: 11), bill("a", sequence: 1), bill("b", sequence: 2)],
                                                        asOf: date(2026, 11, 16))
        #expect(CategoryStats.expenseTransactions(effective, calendar: calendar, year: 2026, month: 11).map(\.id) == ["b", "a", "early"])
    }

    @Test func emptyAndZeroNetExpenseRemainDistinct() {
        let zero = bill("fullyRefunded", refund: 1000)
        #expect(CategoryStats.expenseTransactions([zero], calendar: calendar, year: 2026, month: 11, day: 1).isEmpty)
        let rows = CategoryStats.expenseTransactions([zero], calendar: calendar, year: 2026, month: 11, day: 12)
        #expect(rows.count == 1)
        #expect(sum(rows) == 0)
    }
}
