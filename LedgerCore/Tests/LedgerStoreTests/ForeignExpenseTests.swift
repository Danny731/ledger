import Foundation
import LedgerCore
import LedgerStore
import SwiftData
import Testing

@Suite @MainActor struct ForeignExpenseTests {
    @Test func expressionsAndRateDirection() throws {
        #expect(CurrencyExpression.amount("1280 + 350 * 2") == 1980)
        #expect(CurrencyExpression.amount("4÷2-0.25") == 1.75)
        for invalid in ["", "3+", "1/0", "2.3.4", "2abc", "3-3", "1 2"] {
            #expect(CurrencyExpression.amount(invalid) == nil)
        }
        let rates = try JSONDecoder().decode(ExchangeRates.self, from: Data(
            #"{"base":"CNY","date":"2026-11-20","rates":{"JPY":20}}"#.utf8))
        let quote = try #require(rates.expense(amount: 2000.1, currency: "JPY"))
        #expect(quote.cnyPerUnit == 0.05)
        #expect(quote.estimatedCents == 10001)
        #expect(rates.expense(amount: 1, currency: "USD") == nil)
        #expect(!ExchangeRates.validDay("2026-02-30"))
    }

    @Test func actualDebitAndOriginalQuoteSurviveEditAndBackup() throws {
        let container = try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self,
            Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let editing = EditingService()
        let backup = BackupService()
        try editing.addAccount(name: "测试卡", isLiability: false, into: context)
        let fx = ForeignExpense(currency: "JPY", amount: 2000, cnyPerUnit: 0.048, rateDate: "2026-11-20")
        let transaction = try editing.addTransaction(.init(kind: .expense, amount: 9830, date: Date(timeIntervalSince1970: 100),
            account: "测试卡", foreignExpense: fx), into: context)
        var edit = TransactionDraft(from: transaction.toValue())
        edit.note = "出差"
        try editing.updateTransaction(transaction.id, with: edit, into: context)
        let document = try BackupCodec.decode(BackupCodec.encode(backup.exportDocument(from: context)))
        try backup.replaceLibrary(with: document, in: context)
        let bills = try LibraryService().loadTransactions(from: context)
        #expect(bills.count == 1)
        #expect(bills.first?.foreignExpense == fx)
        #expect(bills.first?.foreignExpense?.estimatedCents == 9600)
        #expect(LedgerReplay.run(transactions: bills).balances["测试卡"] == -9830)
        #expect(LedgerStats.monthly(bills, calendar: .current).first?.expense == 9830)
        var invalid = document
        invalid.transactions[0].foreignExpense = .init(currency: "JPY", amount: 2000, cnyPerUnit: -1, rateDate: nil)
        #expect(throws: BackupService.BackupError.invalidBackup("外币消费信息无效")) {
            try backup.replaceLibrary(with: invalid, in: context)
        }
        #expect(try LibraryService().loadTransactions(from: context) == bills)
        var old = document
        old.version = 5
        old.transactions[0].foreignExpense = nil
        try backup.replaceLibrary(with: BackupCodec.decode(BackupCodec.encode(old)), in: context)
        #expect(try LibraryService().loadTransactions(from: context).first?.foreignExpense == nil)
    }
}
