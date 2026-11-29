import Foundation
import Testing
@testable import LedgerCore

@Suite struct BillFilterTests {
    @Test func combinesConditionsAcrossBeijingMonthBoundary() throws {
        let formatter = ISO8601DateFormatter()
        let start = try #require(formatter.date(from: "2026-10-30T16:00:00Z"))
        let end = try #require(formatter.date(from: "2026-10-31T16:00:00Z"))
        let nextDay = try #require(formatter.date(from: "2026-11-01T16:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let first = LedgerTransaction(id: "first", kind: .expense, amount: 500, date: start, sequence: 0,
                                      category: "餐饮", subcategory: "午餐", tags: ["出差"], account: "现金")
        let last = LedgerTransaction(id: "last", kind: .expense, amount: 800, date: nextDay.addingTimeInterval(-1),
                                     sequence: 1, category: "餐饮", tags: ["出差", "餐费"], account: "现金")
        let snack = LedgerTransaction(id: "snack", kind: .expense, amount: 150, date: end, sequence: 2,
                                      category: "餐饮", subcategory: "零食", tags: ["出差"], account: "现金")
        var before = first
        before.date = start.addingTimeInterval(-1)
        var after = snack
        after.date = nextDay
        var otherKind = first
        otherKind.kind = .income
        var otherCategory = first
        otherCategory.category = "交通"
        var otherAccount = first
        otherAccount.account = "银行卡"
        var otherTag = snack
        otherTag.tags = ["出差报销"]
        let bills = [before, first, otherKind, otherCategory, otherAccount, otherTag, snack, last, after]
        var filter = BillFilter(days: start...end, account: "现金", category: .named("餐饮"), kind: .expense, tag: "出差")
        #expect(filter.matching(bills, calendar: calendar) == [first, snack, last])
        filter.subcategories = ["午餐"]
        #expect(filter.matching(bills, calendar: calendar) == [first])
        filter.subcategories.insert("零食")
        #expect(filter.matching(bills, calendar: calendar) == [first, snack])
        filter.subcategories.remove("午餐")
        #expect(filter.matching(bills, calendar: calendar) == [snack])
        filter.subcategories.removeAll()
        #expect(filter.matching(bills, calendar: calendar) == [first, snack, last])
        #expect(BillFilter().matching(bills, calendar: calendar) == bills)
    }

    @Test func accountMatchesEitherTransferSideAndUncategorizedIncludesEmptyNames() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let incoming = LedgerTransaction(id: "in", kind: .transfer, amount: 500, date: date, sequence: 0,
                                         category: "", account: "卡", toAccount: "现金")
        let outgoing = LedgerTransaction(id: "out", kind: .transfer, amount: 700, date: date, sequence: 1,
                                         account: "现金", toAccount: "卡")
        let categorized = LedgerTransaction(id: "other", kind: .transfer, amount: 1500, date: date, sequence: 2,
                                            category: "无分类", account: "现金", toAccount: "卡")
        let filter = BillFilter(account: "现金", category: .uncategorized)
        #expect(filter.matching([incoming, outgoing, categorized], calendar: .current) == [incoming, outgoing])
    }
}
