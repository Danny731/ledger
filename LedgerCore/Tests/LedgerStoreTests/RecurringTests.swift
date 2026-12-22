import Foundation
import LedgerCore
import SwiftData
import Testing

@testable import LedgerStore

private func makeContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    return try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
        configurations: configuration
    )
}

private var beijingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = XiaoqingImporter.exportTimeZone
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 9) -> Date {
    beijingCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

@Suite struct RecurrenceTests {
    @Test func monthlyOccurrencesSkipAlreadyGeneratedAndFuture() {
        // 3-15 开始每月 15 号；从 3-15（不含）到 5-20 应有 4-15、5-15 两笔。
        let occurrences = Recurrence(rawValue: "monthly:15")!
            .occurrences(from: date(2026, 3, 15), through: date(2026, 5, 20), calendar: beijingCalendar)
        #expect(occurrences.map { beijingCalendar.component(.day, from: $0) } == [15, 15])
        #expect(occurrences.map { beijingCalendar.component(.month, from: $0) } == [4, 5])
    }

    @Test func weeklyAndYearlyOccurrences() {
        // 2026-3-2 是周一。每周三：从 3-2 到 3-16 应有 3-4、3-11 两笔。
        let weekly = Recurrence(rawValue: "weekly:3")!
            .occurrences(from: date(2026, 3, 2), through: date(2026, 3, 16), calendar: beijingCalendar)
        #expect(weekly.map { beijingCalendar.component(.day, from: $0) } == [4, 11])

        let yearly = Recurrence(rawValue: "yearly:315")!
            .occurrences(from: date(2025, 1, 1), through: date(2027, 6, 1), calendar: beijingCalendar)
        #expect(yearly.count == 3)  // 2025/2026/2027 年的 3-15 都在窗口内
        #expect(yearly.allSatisfy { beijingCalendar.component(.month, from: $0) == 3 && beijingCalendar.component(.day, from: $0) == 15 })
    }

    @Test func rejectsMalformedRecurrence() {
        #expect(Recurrence(rawValue: "monthly:0") == nil)
        #expect(Recurrence(rawValue: "monthly:31") == nil)
        #expect(Recurrence(rawValue: "weekly:9") == nil)
        #expect(Recurrence(rawValue: "nonsense") == nil)
        #expect(Recurrence(rawValue: "monthly:15") != nil)
    }
}

@Suite struct RecurringServiceTests {
    @Test func catchUpGeneratesMissingOccurrencesOnce() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let account = Account(name: "储蓄卡")
        context.insert(account)

        // 房租：从 2026-3-15 起每月 15 号 2000 元。
        let rule = RecurringRule(
            kind: .expense, amount: 200_000, category: "居住", note: "房租",
            account: "储蓄卡", recurrence: Recurrence.monthly(day: 15).rawValue,
            startDate: date(2026, 3, 15)
        )
        context.insert(rule)

        // 「现在」是 5-20：应补 3-15、4-15、5-15 三笔。
        let generated = try RecurringService().catchUp(asOf: date(2026, 5, 20), into: context)
        #expect(generated == 3)

        let transactions = try LibraryService().loadTransactions(from: context)
        #expect(transactions.count == 3)
        #expect(transactions.allSatisfy { $0.kind == .expense && $0.amount == 200_000 && $0.note == "房租" })

        // 再跑一次不重复生成。
        let again = try RecurringService().catchUp(asOf: date(2026, 5, 21), into: context)
        #expect(again == 0)
        #expect(try LibraryService().loadTransactions(from: context).count == 3)
    }

    @Test func pausedRulesDoNotGenerate() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "储蓄卡"))
        let rule = RecurringRule(
            kind: .expense, amount: 1_000, account: "储蓄卡",
            recurrence: Recurrence.monthly(day: 1).rawValue, startDate: date(2026, 3, 1)
        )
        rule.isPaused = true
        context.insert(rule)

        #expect(try RecurringService().catchUp(asOf: date(2026, 6, 1), into: context) == 0)
        // 恢复后从 lastGeneratedDate（= startDate）一次补齐。
        rule.isPaused = false
        #expect(try RecurringService().catchUp(asOf: date(2026, 6, 1), into: context) == 4)
    }
}
