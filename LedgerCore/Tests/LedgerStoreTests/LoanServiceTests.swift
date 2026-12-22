import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct LoanServiceTests {
    private let payer = "测试出借账户"
    private let receiver = "测试到账账户"
    private let borrowedAt = Date(timeIntervalSince1970: 1_797_000_000)
    private var now: Date { borrowedAt.addingTimeInterval(40 * 86_400) }

    private func database() throws -> ModelContainer {
        try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self,
                           RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func seed(_ context: ModelContext) throws -> (loan: String, income: String) {
        let editing = EditingService()
        try editing.addAccount(name: payer, isLiability: false, into: context)
        try editing.addAccount(name: receiver, isLiability: false, into: context)
        let loan = try editing.addTransaction(.init(kind: .lend, amount: 42_000, fee: 100, date: borrowedAt,
                                                    account: payer), into: context)
        let income = try editing.addTransaction(.init(kind: .income, amount: 24_000, date: now, category: "其他",
                                                      note: "测试旧收回", tags: ["保留"], account: receiver), into: context)
        return (loan.id, income.id)
    }

    @Test func existingIncomeIsReclassifiedInPlaceAndNewPaymentsSettleTheRemainder() throws {
        let context = ModelContext(try database())
        let (loan, income) = try seed(context)
        let library = LibraryService()
        let service = LoanService()
        let before = try library.loadTransactions(from: context)
        let original = try #require(before.first { $0.id == income })
        let balances = LedgerReplay.run(transactions: before).balances

        try service.linkIncome(income, to: loan, asOf: now, in: context)
        let linked = try library.loadTransactions(from: context)
        #expect(linked.count == before.count)
        #expect(LedgerReplay.run(transactions: linked).balances == balances)
        var expected = original
        expected.kind = .loanRecovery
        expected.loanSourceID = loan
        expected.loanRecoveryWasIncome = true
        #expect(linked.first { $0.id == income } == expected)
        #expect(LedgerStats.monthly(linked, calendar: .current).allSatisfy { $0.income == 0 && $0.expense == 0 })
        #expect(LoanLedger.statements(linked, asOf: now).first?.outstanding == 18_000)
        #expect(throws: LoanService.Problem.ineligibleIncome) {
            try service.linkIncome(income, to: loan, asOf: now, in: context)
        }
        #expect(throws: LoanService.Problem.invalidRecovery) {
            try service.record(loanID: loan, amount: 18_001, account: receiver, date: now, asOf: now, in: context)
        }

        let first = try service.record(loanID: loan, amount: 5000, account: receiver, date: now, asOf: now, in: context)
        try service.record(loanID: loan, amount: 13_000, account: receiver, date: now, asOf: now, in: context)
        let settled = try library.loadTransactions(from: context)
        #expect(LoanLedger.statements(settled, asOf: now).first?.outstanding == 0)
        #expect(LedgerReplay.run(transactions: settled).balances == [payer: -42_100, receiver: 42_000])
        #expect(LedgerStats.monthly(settled, calendar: .current).allSatisfy { $0.income == 0 && $0.expense == 0 })

        let backup = BackupService()
        let document = try BackupCodec.decode(BackupCodec.encode(backup.exportDocument(from: context)))
        let restored = ModelContext(try database())
        try backup.restore(document, into: restored)
        #expect(try library.loadTransactions(from: restored) == settled)
        var invalid = document
        let index = try #require(invalid.transactions.firstIndex { $0.id == income })
        invalid.transactions[index].loanSourceID = "missing"
        #expect(throws: BackupService.BackupError.invalidBackup("借出与本金收回的关联无效")) {
            try backup.replaceLibrary(with: invalid, in: restored)
        }
        #expect(try library.loadTransactions(from: restored) == settled)

        try service.removeRecovery(income, from: loan, in: restored)
        let unlinked = try library.loadTransactions(from: restored)
        #expect(unlinked.first { $0.id == income } == original)
        #expect(LedgerReplay.run(transactions: unlinked).balances[receiver] == 42_000)
        try service.removeRecovery(first, from: loan, in: restored)
        let corrected = try library.loadTransactions(from: restored)
        #expect(LedgerReplay.run(transactions: corrected).balances[receiver] == 37_000)
        #expect(LoanLedger.statements(corrected, asOf: now).first?.outstanding == 29_000)
    }

    @Test func writeFailureAndInvalidEditsPreserveTheOriginalBills() throws {
        enum SaveFailure: Error { case fail }
        let context = ModelContext(try database())
        let (loan, income) = try seed(context)
        let service = LoanService(saveChanges: { _ in throw SaveFailure.fail })
        let library = LibraryService()
        let initial = try library.loadTransactions(from: context)
        #expect(throws: SaveFailure.fail) { try service.linkIncome(income, to: loan, asOf: now, in: context) }
        #expect(throws: SaveFailure.fail) {
            try service.record(loanID: loan, amount: 100, account: receiver, date: now, asOf: now, in: context)
        }
        #expect(try library.loadTransactions(from: context) == initial)

        try LoanService().linkIncome(income, to: loan, asOf: now, in: context)
        let editing = EditingService()
        #expect(throws: LoanService.Problem.linkedBill) { try editing.deleteTransaction(loan, into: context) }
        #expect(throws: LoanService.Problem.linkedBill) { try editing.deleteTransaction(income, into: context) }
        var draft = TransactionDraft(from: try #require(initial.first { $0.id == loan }))
        draft.amount = 23_999
        let change = draft
        #expect(throws: LoanService.Problem.linkedBill) { try editing.updateTransaction(loan, with: change, into: context) }
        let bills = try library.loadTransactions(from: context)
        #expect(LoanLedger.statements(bills, asOf: now).first?.outstanding == 18_000)
    }
}
