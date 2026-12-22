import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct AccountReconciliationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let cash = "测试现金"
    private let card = "测试信用卡"

    private func database() throws -> ModelContainer {
        try ModelContainer(for: Account.self, LedgerStore.Category.self, Subcategory.self, Transaction.self, Budget.self,
                           RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func adjustmentsUpdateEachBalanceAndSurviveBackupKeepingStatisticsIntact() throws {
        let database = try database()
        let context = ModelContext(database)
        let editing = EditingService()
        try editing.addAccount(name: cash, isLiability: false, into: context)
        try editing.addAccount(name: card, isLiability: true, into: context)
        try editing.setAccount(card, excludedFromNetWorth: true, into: context)
        let earlier = now.addingTimeInterval(-60)
        _ = try editing.addTransaction(.init(kind: .income, amount: 20_000, date: earlier, account: cash), into: context)
        _ = try editing.addTransaction(.init(kind: .expense, amount: 8_000, date: earlier, account: card), into: context)
        let scheduled = try editing.addTransaction(.init(kind: .repayment, amount: 4_000, date: earlier,
                                                         account: cash, toAccount: card), into: context)
        scheduled.effectiveDate = now.addingTimeInterval(3600)
        try context.save()

        let library = LibraryService()
        let before = LedgerTransaction.effectiveOnly(try library.loadTransactions(from: context), asOf: now)
        let increased = try #require(AccountReconciliation(bookBalance: 20_000, actualBalance: 21_250))
        let decreased = try #require(AccountReconciliation(bookBalance: -8_000, actualBalance: -9_075))
        let service = AccountReconciliationService()
        let increaseID = try #require(try service.apply(increased, to: cash, asOf: now, in: context))
        let decreaseID = try #require(try service.apply(decreased, to: card, asOf: now, in: context))

        let transactions = try library.loadTransactions(from: database)
        let increase = try #require(transactions.first { $0.id == increaseID })
        let decrease = try #require(transactions.first { $0.id == decreaseID })
        #expect(increase.kind == .adjustment && increase.account == nil && increase.toAccount == cash && increase.amount == 1250)
        #expect(decrease.kind == .adjustment && decrease.account == card && decrease.toAccount == nil && decrease.amount == 1075)
        #expect(decrease.date == now && decrease.effectiveDate == now)
        #expect(decrease.note == "余额校准 -80.00 → -90.75")

        let after = LedgerTransaction.effectiveOnly(transactions, asOf: now)
        let replay = LedgerReplay.run(transactions: after, excludedFromNetWorth: [card])
        #expect(replay.balances == [cash: 21_250, card: -9_075])
        #expect(replay.netWorth == 21_250)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let originalTotals = try #require(LedgerStats.monthly(before, calendar: calendar).first)
        let adjustedTotals = try #require(LedgerStats.monthly(after, calendar: calendar).first)
        #expect(adjustedTotals.income == originalTotals.income && adjustedTotals.expense == originalTotals.expense)
        let budget = BudgetService()
        try budget.setBudget(amount: 10_000, into: context)
        let statuses = try budget.statuses(for: adjustedTotals.year, month: adjustedTotals.month, transactions: transactions,
                                          calendar: calendar, asOf: now, into: context)
        #expect(statuses.first?.spent == 8000)

        let backups = BackupService()
        let encoded = try JSONEncoder().encode(backups.exportDocument(from: context))
        let restored = ModelContext(try self.database())
        try backups.restore(JSONDecoder().decode(BackupDocument.self, from: encoded), into: restored)
        #expect(try library.loadTransactions(from: restored) == transactions)
    }

    @Test func aChangedOrAlreadyAppliedPreviewRequiresReviewAndZeroCreatesNoBill() throws {
        let context = ModelContext(try database())
        let editing = EditingService()
        let service = AccountReconciliationService()
        try editing.addAccount(name: cash, isLiability: false, into: context)
        let equal = try #require(AccountReconciliation(bookBalance: 0, actualBalance: 0))
        #expect(try service.apply(equal, to: cash, asOf: now, in: context) == nil)
        #expect(throws: AccountReconciliationService.CalibrationError.accountUnavailable) {
            try service.apply(equal, to: "不存在", asOf: now, in: context)
        }
        let stale = try #require(AccountReconciliation(bookBalance: 0, actualBalance: 2000))
        _ = try editing.addTransaction(.init(kind: .income, amount: 100, date: now, account: cash), into: context)
        #expect(throws: AccountReconciliationService.CalibrationError.balanceChanged) {
            try service.apply(stale, to: cash, asOf: now, in: context)
        }
        let updated = try #require(AccountReconciliation(bookBalance: 100, actualBalance: 2000))
        try service.apply(updated, to: cash, asOf: now, in: context)
        #expect(throws: AccountReconciliationService.CalibrationError.balanceChanged) {
            try service.apply(updated, to: cash, asOf: now, in: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 2)
    }

    @Test func failedSaveLeavesNoAdjustmentAndCanBeRetried() throws {
        enum Failure: Error { case save }
        let database = try database()
        let context = ModelContext(database)
        try EditingService().addAccount(name: cash, isLiability: false, into: context)
        let preview = try #require(AccountReconciliation(bookBalance: 0, actualBalance: 200))
        let failing = AccountReconciliationService(saveChanges: { _ in throw Failure.save })
        let autosave = context.autosaveEnabled
        #expect(throws: Failure.save) { try failing.apply(preview, to: cash, asOf: now, in: context) }
        #expect(context.autosaveEnabled == autosave)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try ModelContext(database).fetchCount(FetchDescriptor<Transaction>()) == 0)
        try AccountReconciliationService().apply(preview, to: cash, asOf: now, in: context)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)
    }

    @Test func invalidDifferenceCannotOverflowANonnegativeBill() {
        #expect(AccountReconciliation(bookBalance: Cents.max, actualBalance: Cents.min) == nil)
        #expect(AccountReconciliation(bookBalance: 0, actualBalance: Cents.min) == nil)
        #expect(AccountReconciliation(bookBalance: Cents.min, actualBalance: -1)?.difference == Cents.max)
    }

    @Test func recurringBillDueWhileReviewingInvalidatesThePreview() throws {
        let context = ModelContext(try database())
        try EditingService().addAccount(name: cash, isLiability: false, into: context)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let due = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 9)))
        context.insert(RecurringRule(kind: .expense, amount: 100, account: cash, recurrence: "monthly:10", startDate: due))
        try context.save()

        let service = AccountReconciliationService()
        let beforeDue = try #require(AccountReconciliation(bookBalance: 0, actualBalance: 250))
        #expect(throws: AccountReconciliationService.CalibrationError.balanceChanged) {
            try service.apply(beforeDue, to: cash, asOf: due, in: context)
        }
        let afterDue = try #require(AccountReconciliation(bookBalance: -100, actualBalance: 250))
        try service.apply(afterDue, to: cash, asOf: due, in: context)
        let bills = try LibraryService().loadTransactions(from: context)
        #expect(bills.map(\.kind) == [.expense, .adjustment])
        #expect(LedgerReplay.run(transactions: bills).balances[cash] == 250)
    }
}
