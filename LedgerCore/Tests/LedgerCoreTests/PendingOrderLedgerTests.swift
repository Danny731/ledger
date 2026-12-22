import Foundation
import Testing
@testable import LedgerCore

@Suite struct PendingOrderLedgerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private func day(_ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
    }

    @Test func statementsCalculatePartialOverpaymentManualCloseCancelAndSortOrder() throws {
        let now = try day(11, 20)
        let o1 = PendingOrderRecord(id: "o1", title: "Airbnb 民宿", totalAmount: 200_000,
                                    expectedDate: try day(12, 10), createdAt: try day(11, 1))
        let o2 = PendingOrderRecord(id: "o2", title: "酒店尾款", totalAmount: 100_000,
                                    expectedDate: nil, createdAt: try day(11, 5))
        let o3 = PendingOrderRecord(id: "o3", title: "更早预计", totalAmount: 50_000,
                                    expectedDate: try day(12, 1), createdAt: try day(11, 2))
        let o4 = PendingOrderRecord(id: "o4", title: "已按已付结清", totalAmount: 80_000,
                                    expectedDate: nil, createdAt: try day(10, 1), closedAt: try day(11, 10))
        let o5 = PendingOrderRecord(id: "o5", title: "已取消订单", totalAmount: 60_000,
                                    expectedDate: nil, createdAt: try day(10, 2), cancelledAt: try day(11, 12))

        let t1 = LedgerTransaction(id: "p1", kind: .expense, amount: 50_000, date: try day(11, 3), sequence: 1,
                                   account: "储蓄卡", pendingOrderID: "o1")
        let t2 = LedgerTransaction(id: "p2", kind: .expense, amount: 55_000, fee: 500, date: try day(11, 6), sequence: 2,
                                   account: "储蓄卡", pendingOrderID: "o3")
        let t3 = LedgerTransaction(id: "p3", kind: .expense, amount: 70_000, date: try day(11, 9), sequence: 3,
                                   account: "储蓄卡", pendingOrderID: "o4")

        let statements = PendingOrderLedger.statements(orders: [o1, o2, o3, o4, o5], transactions: [t1, t2, t3])
        // o3 因实付 (55,500 >= 50,000) 自动结清；未付待付按 expectedDate 优先 (o1 有预计日排在 o2 前)。
        #expect(statements.map(\.id) == ["o1", "o2", "o4", "o3", "o5"])
        #expect(statements[0].status == .pending && statements[0].paid == 50_000 && statements[0].remaining == 150_000)
        #expect(statements[0].isPartiallyPaid)
        #expect(statements[1].remaining == 100_000 && !statements[1].isPartiallyPaid)
        #expect(statements[2].status == .settled && statements[2].remaining == 0 && statements[2].isManuallyClosed)
        #expect(statements[3].status == .settled && statements[3].remaining == 0 && !statements[3].isManuallyClosed)
        #expect(statements[4].status == .cancelled && statements[4].remaining == 0)
        #expect(PendingOrderLedger.totalPending(statements) == 250_000)

        // LedgerReplay 只受真实 Transaction 影响，不扣减尚未付款的 o1/o2 金额。
        let replay = LedgerReplay.run(transactions: LedgerTransaction.effectiveOnly([t1, t2, t3], asOf: now), asOf: now)
        #expect(replay.balances["储蓄卡"] == -(50_000 + 55_500 + 70_000))
    }

    @Test func eligibleExpensesExcludesPendingFutureAlreadyLinkedAndZeroNet() throws {
        let now = try day(11, 15)
        let valid = LedgerTransaction(id: "ok", kind: .expense, amount: 20_000, date: try day(11, 10), sequence: 1, account: "现金")
        let future = LedgerTransaction(id: "future", kind: .expense, amount: 20_000, date: try day(11, 20), sequence: 2, account: "现金")
        let pending = LedgerTransaction(id: "pending", kind: .expense, amount: 20_000, date: try day(11, 10), sequence: 3,
                                        effectiveDate: try day(11, 20), account: "现金")
        let linked = LedgerTransaction(id: "linked", kind: .expense, amount: 20_000, date: try day(11, 10), sequence: 4,
                                       account: "现金", pendingOrderID: "o1")
        let refundedFull = LedgerTransaction(id: "refunded", kind: .expense, amount: 20_000, date: try day(11, 10), sequence: 5,
                                             account: "现金", refundedAmount: 20_000)
        let income = LedgerTransaction(id: "inc", kind: .income, amount: 20_000, date: try day(11, 10), sequence: 6, account: "现金")

        let eligible = PendingOrderLedger.eligibleExpenses([valid, future, pending, linked, refundedFull, income], asOf: now)
        #expect(eligible.map(\.id) == ["ok"])
    }
}
