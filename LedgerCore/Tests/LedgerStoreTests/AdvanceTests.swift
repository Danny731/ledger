import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct AdvanceTests {
    private let start = Date(timeIntervalSince1970: 1_797_000_000)
    private var now: Date { start.addingTimeInterval(40 * 86400) }
    private let edit = EditingService()
    private let service = AdvanceService()

    private func context(empty: Bool = false) throws -> ModelContext {
        let db = try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self,
                                    RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(db)
        if !empty {
            try edit.addAccount(name: "卡", isLiability: true, into: context)
            try edit.addAccount(name: "钱包", isLiability: false, into: context)
        }
        return context
    }

    private func read(_ context: ModelContext) throws -> [LedgerTransaction] {
        try LibraryService().loadTransactions(from: context)
    }

    @Test func splitRemainderAndLimits() {
        #expect(AdvanceSplit.full.receivable(total: 10_001) == 10_001)
        #expect(AdvanceSplit.equal(people: 4).receivable(total: 40_000) == 30_000)
        #expect(AdvanceSplit.equal(people: 3).receivable(total: 10_000) == 6_666)
        #expect(AdvanceSplit.equal(people: 1).receivable(total: 10_000) == nil)
        #expect(AdvanceSplit.equal(people: 5).receivable(total: 4) == nil)
        #expect(AdvanceSplit.custom(300).receivable(total: 500) == 300)
        #expect(AdvanceSplit.custom(501).receivable(total: 500) == nil)
        #expect(AdvanceSplit.custom(0).receivable(total: 500) == nil)
    }

    @Test func partialPaymentsMoveReceivableIntoCashWithoutNewIncome() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 40_000, date: start, category: "聚餐",
                                                   account: "卡", advanceAmount: 30_000), into: db)
        _ = try edit.addTransaction(.init(kind: .lend, amount: 6_000, date: start, account: "钱包"), into: db)
        let first = LedgerReplay.run(transactions: try read(db), asOf: now)
        #expect(first.balances["卡"] == -40_000)
        #expect(first.receivable == 36_000 && first.netWorth == -10_000)
        try service.record(expense.id, amount: 18_000, account: "钱包", date: now, asOf: now, in: db)
        let partial = LedgerReplay.run(transactions: try read(db), asOf: now)
        #expect(partial.balances["钱包"] == 12_000)
        #expect(partial.advanceReceivable == 12_000 && partial.netWorth == first.netWorth)
        let receipt = try service.record(expense.id, amount: 12_000, account: "卡", date: now, asOf: now, in: db)
        let bills = try read(db)
        let report = LedgerReplay.run(transactions: bills, asOf: now)
        #expect(report.receivable == 6_000 && report.netWorth == first.netWorth)
        let calendar = Calendar(identifier: .gregorian)
        let months = LedgerStats.monthly(bills, calendar: calendar)
        #expect(months.map(\.expense) == [10_000, 0])
        #expect(months.allSatisfy { $0.income == 0 })
        let budget = BudgetService()
        try budget.setBudget(amount: 50_000, into: db)
        try budget.setBudget(category: "聚餐", amount: 12_000, into: db)
        let usage = try budget.statuses(for: months[0].year, month: months[0].month, transactions: bills,
                                        calendar: calendar, asOf: now, into: db)
        #expect(usage.map(\.spent) == [10_000, 10_000])
        try service.removeRecovery(receipt, from: expense.id, in: db)
        #expect(try LedgerReplay.run(transactions: read(db), asOf: now) == partial)
    }

    @Test func historicalLinkRetainsCashAndMetadataAcrossBackupAndUndo() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 4_000, fee: -50, date: start, account: "卡"), into: db)
        let income = try edit.addTransaction(.init(kind: .income, amount: 2_000, date: now, category: "其他",
                                                  note: "旧转回", tags: ["样本"], account: "钱包"), into: db)
        let before = try read(db)
        try service.mark(expense.id, amount: 3_950, asOf: now, in: db)
        try service.linkIncome(income.id, to: expense.id, asOf: now, in: db)
        let after = try read(db)
        #expect(before.count == after.count)
        #expect(LedgerReplay.run(transactions: before).balances == LedgerReplay.run(transactions: after).balances)
        #expect(LedgerReplay.run(transactions: after, asOf: now).netWorth == 0)
        #expect(LedgerStats.monthly(after, calendar: .current).allSatisfy { $0.expense == 0 && $0.income == 0 })
        try service.waiveRemainder(expense.id, asOf: now, in: db)
        let document = try BackupService().exportDocument(from: db)
        let restored = try context(empty: true)
        try BackupService().restore(BackupCodec.decode(BackupCodec.encode(document)), into: restored)
        let loaded = try read(restored)
        let statement = try #require(AdvanceLedger.statements(loaded, asOf: now).first)
        #expect(statement.waived == 1_950 && statement.outstanding == 0)
        #expect(statement.expense.netExpense == 1_950)
        #expect(LedgerReplay.run(transactions: loaded, asOf: now).netWorth == -1_950)
        #expect(LedgerStats.monthly(loaded, calendar: .current).map(\.expense) == [1_950,0])
        try service.undoWaiver(expense.id, in: restored)
        try service.removeRecovery(income.id, from: expense.id, in: restored)
        try service.cancel(expense.id, in: restored)
        #expect(try read(restored) == before)
    }

    @Test func rejectsInvalidLinksOverpaymentAndConflictingEdits() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 4_000, date: start, account: "卡"), into: db)
        let income = try edit.addTransaction(.init(kind: .income, amount: 2_000, date: now, account: "钱包"), into: db)
        let early = try edit.addTransaction(.init(kind: .income, amount: 100, date: start.addingTimeInterval(-86400), account: "卡"), into: db)
        try service.mark(expense.id, amount: 3_000, asOf: now, in: db)
        #expect(throws: AdvanceService.Problem.self) { try service.mark(expense.id, amount: 100, asOf: now, in: db) }
        #expect(throws: AdvanceService.Problem.self) { try service.linkIncome(early.id, to: expense.id, asOf: now, in: db) }
        try service.linkIncome(income.id, to: expense.id, asOf: now, in: db)
        let saved = try read(db)
        #expect(throws: AdvanceService.Problem.self) { try service.linkIncome(income.id, to: expense.id, asOf: now, in: db) }
        #expect(throws: AdvanceService.Problem.self) { try service.cancel(expense.id, in: db) }
        #expect(throws: AdvanceService.Problem.self) { try edit.deleteTransaction(income.id, into: db) }
        #expect(throws: AdvanceService.Problem.self) { try edit.deleteTransaction(expense.id, into: db) }
        #expect(throws: AdvanceService.Problem.self) {
            try service.record(expense.id, amount: 1_001, account: "钱包", date: now, asOf: now, in: db)
        }
        #expect(throws: AdvanceService.Problem.self) {
            try service.record(expense.id, amount: 1, account: "钱包", date: now.addingTimeInterval(1), asOf: now, in: db)
        }
        #expect(throws: AdvanceService.Problem.self) {
            try edit.addTransaction(.init(kind: .refund, amount: 1_001, date: now, account: "卡", refundTargetID: expense.id), into: db)
        }
        #expect(throws: AdvanceService.Problem.self) {
            try edit.updateTransaction(expense.id, with: .init(kind: .expense, amount: 4_000, date: start,
                                                              account: "卡", reimbursable: true), into: db)
        }
        #expect(try read(db) == saved)
    }

    @Test func correctedExpenseAllowsSameDayLinkAndRespectsRefundLimit() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 1_000, date: start, account: "卡"), into: db)
        let income = try edit.addTransaction(.init(kind: .income, amount: 300, date: start.addingTimeInterval(-1),
                                                  account: "钱包"), into: db)
        _ = try edit.addTransaction(.init(kind: .refund, amount: 100, date: start, account: "卡",
                                          refundTargetID: expense.id), into: db)
        let invalid = TransactionDraft(kind: .expense, amount: 1_000, date: start, account: "卡", advanceAmount: 901)
        #expect(throws: AdvanceService.Problem.self) { try edit.updateTransaction(expense.id, with: invalid, asOf: now, into: db) }
        var valid = invalid
        valid.advanceAmount = 800
        try edit.updateTransaction(expense.id, with: valid, asOf: now, into: db)
        try service.linkIncome(income.id, to: expense.id, asOf: now, in: db)
        try service.waiveRemainder(expense.id, asOf: now, in: db)
        #expect(expense.toValue().netExpense == 600)
        #expect(expense.toValue().refundableAmount == 100)
        #expect(throws: AdvanceService.Problem.self) {
            try edit.addTransaction(.init(kind: .refund, amount: 101, date: now, account: "卡", refundTargetID: expense.id), into: db)
        }
        try service.undoWaiver(expense.id, in: db)
        #expect(expense.toValue().netExpense == 100)
    }

    @Test func pendingBillsAndFutureReceiptsRespectSnapshotTime() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 1_000, date: start, account: "卡", advanceAmount: 600), into: db)
        try service.record(expense.id, amount: 250, account: "钱包", date: now, asOf: now, in: db)
        let bills = try read(db)
        let before = LedgerReplay.run(transactions: bills, asOf: start.addingTimeInterval(-1))
        #expect(before.netWorth == 0 && before.receivable == 0 && before.balances.isEmpty)
        let partial = LedgerReplay.run(transactions: bills, asOf: start)
        #expect(partial.netWorth == -400 && partial.advanceReceivable == 600)
        let final = LedgerReplay.run(transactions: bills, asOf: now)
        #expect(final.netWorth == -400 && final.advanceReceivable == 350)
    }

    @Test func claimsAndAdvancesCannotDoubleCountOrConsumeTheSameIncome() throws {
        let db = try context()
        let claim = try edit.addTransaction(.init(kind: .expense, amount: 700, date: start,
                                                  account: "卡", reimbursable: true), into: db)
        #expect(throws: AdvanceService.Problem.self) { try service.mark(claim.id, amount: 600, asOf: now, in: db) }
        #expect(throws: AdvanceService.Problem.self) {
            try edit.addTransaction(.init(kind: .expense, amount: 700, date: start, account: "卡",
                                          reimbursable: true, advanceAmount: 600), into: db)
        }
        let loan = try edit.addTransaction(.init(kind: .lend, amount: 700, date: start, account: "钱包"), into: db)
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 700, date: start,
                                                    account: "卡", advanceAmount: 600), into: db)
        let income = try edit.addTransaction(.init(kind: .income, amount: 600, date: now, account: "钱包"), into: db)
        try service.linkIncome(income.id, to: expense.id, asOf: now, in: db)
        #expect(throws: LoanService.Problem.ineligibleIncome) {
            try LoanService().linkIncome(income.id, to: loan.id, asOf: now, in: db)
        }
        let report = LedgerReplay.run(transactions: try read(db), asOf: now)
        #expect(report.loanReceivable == 700 && report.advanceReceivable == 0)
        #expect(try read(db).count == 4)
    }

    @Test func legacyBackupDoesNotInferAdvancesFromNotes() throws {
        let db = try context()
        _ = try edit.addTransaction(.init(kind: .expense, amount: 800, date: start, note: "朋友聚餐 AA", account: "卡"), into: db)
        _ = try edit.addTransaction(.init(kind: .income, amount: 400, date: now, note: "收回", account: "钱包"), into: db)
        var old = try BackupService().exportDocument(from: db)
        old.version = 13
        let restored = try context(empty: true)
        try BackupService().restore(BackupCodec.decode(BackupCodec.encode(old)), into: restored)
        let bills = try read(restored)
        #expect(AdvanceLedger.statements(bills, asOf: now).isEmpty)
        #expect(bills.map(\.kind) == [.expense, .income])
        #expect(try read(db) == bills)
    }

    @Test func failureRollsBackAndInvalidBackupCannotReplaceLedger() throws {
        let db = try context()
        let expense = try edit.addTransaction(.init(kind: .expense, amount: 500, date: start, account: "卡", advanceAmount: 500), into: db)
        enum Failure: Error { case injected }
        let failing = AdvanceService(saveChanges: { _ in throw Failure.injected })
        #expect(throws: Failure.self) {
            try failing.record(expense.id, amount: 250, account: "钱包", date: now, asOf: now, in: db)
        }
        #expect(try read(db).count == 1)
        try service.record(expense.id, amount: 250, account: "钱包", date: now, asOf: now, in: db)
        let original = try read(db)
        var invalid = try BackupService().exportDocument(from: db)
        invalid.transactions[0].advanceWaived = 251
        #expect(throws: BackupService.BackupError.self) { try BackupService().replaceLibrary(with: invalid, in: db) }
        invalid.transactions[0].advanceWaived = nil
        invalid.transactions[1].advanceSourceID = "不存在"
        #expect(throws: BackupService.BackupError.self) { try BackupService().replaceLibrary(with: invalid, in: db) }
        #expect(try read(db) == original)
    }
}
