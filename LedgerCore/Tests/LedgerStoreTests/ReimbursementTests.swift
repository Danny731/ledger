import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct ReimbursementTests {
    private let account = "报销测试账户"
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private func day(_ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
    }

    private func database() throws -> ModelContainer {
        try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self,
                           RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func expense(_ amount: Cents, on date: Date, in context: ModelContext, fee: Cents = 0) throws -> String {
        try EditingService().addTransaction(.init(kind: .expense, amount: amount, fee: fee, date: date,
                                                   category: "出差", account: account, reimbursable: true), into: context).id
    }

    @Test func installmentReceiptsOffsetOriginalMonthsAndManualClosingOnlyRecordsSelfPayment() throws {
        let context = ModelContext(try database())
        try EditingService().addAccount(name: account, isLiability: false, into: context)
        let october = try expense(40_000, on: day(10, 29), in: context, fee: 500)
        let november = try expense(80_000, on: day(11, 1), in: context)
        let service = ReimbursementService()
        let library = LibraryService()
        let id = try service.create(title: "测试出差", expenseIDs: [october, november], asOf: day(11, 4), in: context)

        try service.recordReceipt(claimID: id, amount: 30_000, account: account, date: day(12, 1), asOf: day(12, 1), in: context)
        try service.recordReceipt(claimID: id, amount: 50_000, account: account, date: day(12, 2), asOf: day(12, 2), in: context)
        try service.close(id, asOf: day(12, 2), in: context)

        let bills = try library.loadTransactions(from: context)
        let statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.receipts.count == 2 && statement.received == 80_000)
        #expect(statement.isClosed && statement.pending == 0 && statement.selfPaid == 40_500)
        let original = LedgerTransaction.effectiveOnly(bills, asOf: try day(11, 4))
        #expect(LedgerStats.monthly(original, calendar: calendar).map(\.expense) == [40_500, 80_000])
        let partiallyPaid = LedgerTransaction.effectiveOnly(bills, asOf: try day(12, 1))
        #expect(LedgerStats.monthly(partiallyPaid, calendar: calendar).map(\.expense) == [10_500, 80_000, 0])
        let settled = LedgerTransaction.effectiveOnly(bills, asOf: try day(12, 2))
        #expect(LedgerStats.monthly(settled, calendar: calendar).map(\.expense) == [0, 40_500, 0])
        #expect(LedgerStats.monthly(settled, calendar: calendar).map(\.income) == [0, 0, 0])
        #expect(CategoryStats.expenseByCategory(settled, calendar: calendar, year: 2026, month: 11).first?.amount == 40_500)
        #expect(LedgerReplay.run(transactions: settled).balances[account] == -40_500)
        let budget = BudgetService()
        try budget.setBudget(amount: 100_000, into: context)
        try budget.setBudget(category: "出差", amount: 100_000, into: context)
        let statuses = try budget.statuses(for: 2026, month: 11, transactions: bills, calendar: calendar,
                                          asOf: day(12, 2), into: context)
        #expect(statuses.map(\.spent) == [40_500, 40_500])

        let backups = BackupService()
        let document = try BackupCodec.decode(BackupCodec.encode(backups.exportDocument(from: context)))
        let restored = ModelContext(try database())
        try backups.restore(document, into: restored)
        #expect(try library.loadTransactions(from: restored) == bills)
        #expect(try backups.exportDocument(from: restored).reimbursementClaims == document.reimbursementClaims)
        var broken = document
        broken.reimbursementClaims = []
        #expect(throws: BackupService.BackupError.invalidBackup("报销单或关联账单无效")) {
            try backups.replaceLibrary(with: broken, in: restored)
        }
        #expect(try library.loadTransactions(from: restored) == bills)
        try backups.wipeLibrary(in: restored)
        #expect(try restored.fetchCount(FetchDescriptor<ReimbursementClaim>()) == 0)
    }

    @Test func duplicateSelectionOverpaymentAndFailedWritesLeaveConsistentRecords() throws {
        enum Failure: Error { case save }
        let context = ModelContext(try database())
        let editing = EditingService()
        try editing.addAccount(name: account, isLiability: false, into: context)
        let date = try day(11, 3)
        let expenseID = try expense(10_000, on: date, in: context)
        let failing = ReimbursementService(saveChanges: { _ in throw Failure.save })
        #expect(throws: Failure.save) { try failing.create(title: "差旅", expenseIDs: [expenseID], asOf: date, in: context) }
        let service = ReimbursementService()
        let id = try service.create(title: "差旅", expenseIDs: [expenseID], asOf: date, in: context)
        #expect(throws: ReimbursementService.Problem.invalidExpenses) {
            try service.create(title: "重复", expenseIDs: [expenseID], asOf: date, in: context)
        }
        #expect(throws: Failure.save) {
            try failing.recordReceipt(claimID: id, amount: 1000, account: account, date: date, asOf: date, in: context)
        }
        #expect(throws: ReimbursementService.Problem.invalidReceipt) {
            try service.recordReceipt(claimID: id, amount: 10_001, account: account, date: date, asOf: date, in: context)
        }
        let receipt = try service.recordReceipt(claimID: id, amount: 10_000, account: account, date: date, asOf: date, in: context)
        #expect(throws: ReimbursementService.Problem.closed) {
            try service.recordReceipt(claimID: id, amount: 1, account: account, date: date, asOf: date, in: context)
        }
        #expect(throws: ReimbursementService.Problem.linkedBill) { try editing.deleteTransaction(receipt, into: context) }
        try service.removeReceipt(receipt, from: id, in: context)
        try service.removeUnpaidClaim(id, in: context)
        let bills = try LibraryService().loadTransactions(from: context)
        #expect(bills.map(\.id) == [expenseID])
        #expect(bills.first?.reimbursementClaimID == nil)
    }

    @Test func merchantRefundAndCompanyReceiptShareTheOriginalExpenseLimit() throws {
        let context = ModelContext(try database())
        let editing = EditingService()
        try editing.addAccount(name: account, isLiability: false, into: context)
        let date = try day(11, 12)
        let expenseID = try expense(10_000, on: date, in: context)
        let service = ReimbursementService()
        let id = try service.create(title: "差旅", expenseIDs: [expenseID], asOf: date, in: context)
        try service.recordReceipt(claimID: id, amount: 8000, account: account, date: date, asOf: date, in: context)
        #expect(throws: ReimbursementService.Problem.belowReceived) {
            try editing.addTransaction(.init(kind: .refund, amount: 3000, date: date, account: account,
                                              refundTargetID: expenseID), into: context)
        }
        _ = try editing.addTransaction(.init(kind: .refund, amount: 2000, date: date, account: account,
                                            refundTargetID: expenseID), into: context)
        let effective = LedgerTransaction.effectiveOnly(try LibraryService().loadTransactions(from: context), asOf: date)
        #expect(effective.first?.netExpense == 0)
        #expect(LedgerReplay.run(transactions: effective).balances[account] == 0)
    }
}
