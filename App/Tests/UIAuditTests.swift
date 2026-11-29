import XCTest
import LedgerCore
import LedgerStore

final class UIAuditTests: XCTestCase {
    private var day: Date { LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))! }
    private func bill(_ id: String, month: Int = 11, kind: TransactionKind = .expense, account: String? = "现金", to: String? = nil) -> LedgerTransaction {
        .init(id: id, kind: kind, amount: 1000,
              date: LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: month, day: 12))!,
              sequence: 0, account: account, toAccount: to)
    }

    func testInitialMonthIgnoresFutureInstallmentMonths() {
        XCTAssertEqual(LedgerMonthSelection.initialKey([202610, 202611, 202701], asOf: day), 202611)
        XCTAssertEqual(LedgerMonthSelection.initialKey([202610, 202612, 202701], asOf: day), 202610)
        XCTAssertEqual(LedgerMonthSelection.initialKey([202612, 202701], asOf: day), 202612)
        XCTAssertNil(LedgerMonthSelection.initialKey([], asOf: day))
    }

    func testHistoricalInactiveAccountsRemainSelectableOnlyForTheirOwnRecord() {
        let states = [AccountState(name: "现金", isLiability: false, excludedFromNetWorth: false),
                      AccountState(name: "旧卡", isLiability: true, excludedFromNetWorth: false, isInactive: true),
                      AccountState(name: "其他旧卡", isLiability: true, excludedFromNetWorth: false, isInactive: true)]
        XCTAssertEqual(TransactionEntryPolicy.accountNames(states, original: nil), ["现金"])
        XCTAssertEqual(TransactionEntryPolicy.accountNames(states, original: bill("old", kind: .repayment, to: "旧卡")), ["现金", "旧卡"])
    }

    func testSingleSidedImportedMovementsCanBeEditedWithoutInventingAnotherAccount() {
        for kind in [TransactionKind.openingBalance, .adjustment, .transfer, .repayment] {
            let original = bill("single", kind: kind, account: nil, to: "现金")
            XCTAssertNil(TransactionEntryPolicy.accountHint(kind: kind, account: nil, toAccount: "现金", original: original))
            XCTAssertNotNil(TransactionEntryPolicy.accountHint(kind: kind, account: nil, toAccount: nil, original: original))
        }
        XCTAssertNotNil(TransactionEntryPolicy.accountHint(kind: .transfer, account: "现金", toAccount: nil, original: nil))
        XCTAssertNotNil(TransactionEntryPolicy.accountHint(kind: .transfer, account: "现金", toAccount: "现金", original: nil))
        XCTAssertNil(TransactionEntryPolicy.accountHint(kind: .refund, account: "现金", toAccount: nil, original: bill("refund", kind: .refund)))
    }

    func testRefundPickerExcludesFuturePendingFullyRefundedAndUnassignedExpenses() {
        var future = bill("future", month: 12)
        future.effectiveDate = future.date
        var pending = bill("pending")
        pending.effectiveDate = day.addingTimeInterval(3600)
        var full = bill("full")
        full.refundedAmount = full.amount
        let values = [bill("valid"), future, pending, full, bill("unassigned", account: nil), bill("income", kind: .income)]
        let states = [AccountState(name: "现金", isLiability: false, excludedFromNetWorth: false, isInactive: true)]
        XCTAssertEqual(TransactionEntryPolicy.eligibleRefunds(values, accounts: states, asOf: day).map(\.id), ["valid"])
    }

    func testPieOnlyRespondsToRealPositiveSectors() {
        var positive = bill("positive")
        positive.category = "正支出"
        var negative = bill("negative")
        negative.category = "冲减"
        negative.refundedAmount = 1500
        let data = CategoryStats.expenseByCategory([positive, negative], calendar: LedgerFormat.calendar, year: 2026, month: 11)
        let size = CGSize(width: 200, height: 200)
        XCTAssertNil(ReportSelection.category(at: CGPoint(x: 100, y: 100), plotSize: size, in: data))
        XCTAssertNil(ReportSelection.category(at: CGPoint(x: 0, y: 0), plotSize: size, in: data))
        XCTAssertNil(ReportSelection.category(at: CGPoint(x: 100, y: 220), plotSize: size, in: data))
        XCTAssertEqual(ReportSelection.category(at: CGPoint(x: 180, y: 100), plotSize: size, in: data), "正支出")
        XCTAssertNil(ReportSelection.category(at: CGPoint(x: 180, y: 100), plotSize: size, in: data.filter { $0.amount < 0 }))
        var second = positive
        second.id = "second"; second.category = "另一分类"
        let halves = CategoryStats.expenseByCategory([positive, second], calendar: LedgerFormat.calendar, year: 2026, month: 11)
        XCTAssertEqual(ReportSelection.category(at: CGPoint(x: 180, y: 100), plotSize: size, in: halves), halves[0].name)
        XCTAssertEqual(ReportSelection.category(at: CGPoint(x: 20, y: 100), plotSize: size, in: halves), halves[1].name)
    }
    func testDiscountCreditDoesNotGetADoubleMinusInBillRows() {
        XCTAssertEqual(LedgerFormat.outflow(1234), "−12.34")
        XCTAssertEqual(LedgerFormat.outflow(-50), "+0.50")
        XCTAssertEqual(LedgerFormat.outflow(0), "−0.00")
        XCTAssertEqual(LedgerFormat.outflow(Int.min), "+92,233,720,368,547,758.08")
    }

}
