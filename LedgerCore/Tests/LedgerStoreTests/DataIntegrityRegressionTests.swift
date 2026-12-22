import Foundation
import SwiftData
import Testing
import LedgerCore
@testable import LedgerStore

private var beijingCalendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = XiaoqingImporter.exportTimeZone
    return c
}
private func day(_ d: Int, hour: Int = 9) -> Date {
    beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: d, hour: hour))!
}
private func makeContainer() throws -> ModelContainer {
    try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
}
private func bill(_ id: String) -> PaymentBill {
    PaymentBill(id: id, source: .alipay, kind: .expense, amount: 1000, date: day(1), counterparty: "商店", item: "商品", sourceCategory: "新分类", paymentMethod: "余额")
}
@Suite struct DataIntegrityRegressionTests {

    @Test func weeklyIncludesFirstDueDay() {
        let due = Recurrence.weekly(weekday: 3).occurrences(from: day(4) - 1, through: day(5), calendar: beijingCalendar)
        #expect(due == [day(4)])
    }

    @Test func weeklyDoesNotGenerateFutureOccurrences() {
        let due = Recurrence.weekly(weekday: 3).occurrences(from: day(2, hour: 8), through: day(4, hour: 8), calendar: beijingCalendar)
        #expect(due.isEmpty)
    }

    @Test func renamedAccountRemainsAttachedToRecurringBills() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "旧账户"))
        context.insert(RecurringRule(kind: .expense, amount: 1000, account: "旧账户", recurrence: "monthly:15", startDate: day(1)))
        try context.save()
        try EditingService().renameAccount("旧账户", to: "新账户", into: context)
        try RecurringService().catchUp(asOf: day(15), into: context)
        let tx = try LibraryService().loadTransactions(from: context)
        #expect(tx.count == 1)
        #expect(tx.first?.account == "新账户")
    }

    @Test func paymentBatchDeduplicatesOrdersAndCategories() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "支付宝"))
        try context.save()
        let result = try EditingService().importPaymentBills([bill("alipay-1"), bill("alipay-1"), bill("alipay-2")], paymentMethodToAccount: ["余额": "支付宝"], into: context)
        #expect(result.imported == 2)
        #expect(result.duplicates == 1)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 1)
    }

    @Test func invalidPaymentMappingMustNotSaveOrphanBill() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "储蓄账户"))
        try context.save()
        #expect(throws: EditingService.PaymentImportError.invalidAccount("支付宝")) {
            try EditingService().importPaymentBills([bill("alipay-1")], paymentMethodToAccount: ["余额": "支付宝"], into: context)
        }
        #expect(try LibraryService().loadTransactions(from: context).isEmpty)
    }

    @Test func excludedExpenseDoesNotConsumeTotalBudget() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        try BudgetService().setBudget(amount: 10000, into: context)
        let tx = LedgerTransaction(id: "x", kind: .expense, amount: 3000, date: day(1), sequence: 0, excludedFromBudget: true)
        let status = try BudgetService().statuses(for: 2026, month: 3, transactions: [tx], calendar: beijingCalendar, into: context)
        #expect(status.first?.spent == 0)
    }

    @Test func excludedTransferFeeDoesNotCountAsExpense() {
        let tx = LedgerTransaction(id: "x", kind: .transfer, amount: 3000, fee: 200, date: day(1), sequence: 0, excludedFromStats: true)
        #expect(LedgerStats.monthly([tx], calendar: beijingCalendar).first?.expense == 0)
    }

    @Test func editingRepaymentDateChangesItsEffectiveDate() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "银行卡"))
        context.insert(Account(name: "信用卡", isLiability: true))
        try context.save()
        let tx = Transaction(id: "x", kind: .repayment, amount: 3000, date: day(20), sequence: 0, effectiveDate: day(20))
        context.insert(tx)
        try context.save()
        try EditingService().updateTransaction("x", with: TransactionDraft(kind: .repayment, amount: 3000, date: day(10), account: "银行卡", toAccount: "信用卡"), into: context)
        let values = try LibraryService().loadTransactions(from: context)
        #expect(LedgerTransaction.effectiveOnly(values, asOf: day(11)).count == 1)
    }

    @Test func deletingExpenseCategoryDoesNotMoveIncomeCategory() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = EditingService()
        try service.addCategory(named: "其他", flow: .expense, into: context)
        try service.addCategory(named: "其他", flow: .income, into: context)
        try service.addCategory(named: "购物", flow: .expense, into: context)
        _ = try service.addTransaction(TransactionDraft(kind: .income, amount: 1000, date: day(1), category: "其他"), into: context)
        try service.deleteCategory(named: "其他", flow: .expense, movingBillsTo: "购物", into: context)
        #expect(try LibraryService().loadTransactions(from: context).first?.category == "其他")
    }

    @Test func failedRestoreDoesNotEraseExistingData() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "原账户"))
        try context.save()
        let data = try BackupCodec.encode(BackupDocument(accounts: [], categories: [], transactions: []))
        let decoded = try BackupCodec.decode(data)
        // 调用界面使用的原子替换入口。
        let service = BackupService()
        #expect(throws: BackupService.BackupError.emptyBackup) {
            try service.replaceLibrary(with: decoded, in: context)
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Account>()) == 1)
    }

    @Test func importingIntoAccountOnlyLibraryMustNotCreateDuplicateAccounts() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "测试账户"))
        try context.save()
        let csv = """
        收支类型,账单类型,金额,手续费,不计收支,不计预算,分类,子分类,记账日期,备注信息,标签,报销状态,退款状态,退款金额,账本名称,账户名称,转入账户名称,借款账户名称
        支出,普通收支,10,,否,否,餐饮,,2026-3-1 12:00,,,否,否,,,测试账户,,
        """
        let imported = try XiaoqingImporter().importCSV(csv)
        #expect(throws: ImportError.libraryNotEmpty) {
            try LibraryService().importResult(imported, confirmations: [], into: context)
        }
        let names = try context.fetch(FetchDescriptor<Account>()).map(\.name)
        #expect(names.count == Set(names).count)
    }

    @Test func replacementRollsBackAllDataWhenSavingFails() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try ModelContainer(
            for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
            configurations: ModelConfiguration(url: directory.appendingPathComponent("ledger.store"))
        )
        let context = ModelContext(container)
        let account = Account(name: "保留账户")
        context.insert(account)
        context.insert(Transaction(id: "保留账单", kind: .expense, amount: 1234, date: day(1), sequence: 0, account: account))
        let category = LedgerStore.Category(flow: .expense, name: "保留分类")
        context.insert(category)
        let subcategory = Subcategory(name: "保留子分类")
        subcategory.category = category
        context.insert(subcategory)
        context.insert(Budget(category: "保留分类", amount: 5000))
        context.insert(RecurringRule(kind: .income, amount: 1000, account: account.name, recurrence: "monthly:15", startDate: day(1)))
        context.insert(ShoppingItem(name: "保留清单", estimatedAmount: 999, note: "备注"))
        try context.save()
        let before = try BackupService().exportDocument(from: context)
        let replacement = BackupDocument(accounts: [], categories: [], transactions: [], shoppingItems: [
            BackupShoppingItem(name: "新清单", estimatedAmount: 1, note: "", createdAt: day(1), isDone: false)
        ])
        enum SaveFailure: Error { case rejected }
        let failingService = BackupService(saveChanges: { _ in throw SaveFailure.rejected })
        let autosaveBefore = context.autosaveEnabled

        #expect(throws: SaveFailure.rejected) {
            try failingService.replaceLibrary(with: replacement, in: context)
        }
        #expect(context.autosaveEnabled == autosaveBefore)
        // 同一 context 和从磁盘重新打开的库都必须与替换前一致。
        var after = try BackupService().exportDocument(from: context)
        after.createdAt = before.createdAt
        #expect(after == before)
        let reopened = try ModelContainer(
            for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
            configurations: ModelConfiguration(url: directory.appendingPathComponent("ledger.store"))
        )
        var persisted = try BackupService().exportDocument(from: ModelContext(reopened))
        persisted.createdAt = before.createdAt
        #expect(persisted == before)
    }

    @Test func successfulReplacementRemovesOldDataAndRestoresNewRelationships() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "旧账户"))
        context.insert(ShoppingItem(name: "旧清单"))
        context.insert(Budget(category: "", amount: 1000))
        try context.save()
        let document = BackupDocument(
            accounts: [BackupAccount(id: "a", name: "新账户", createdAt: day(1))], categories: [],
            transactions: [BackupTransaction(id: "t", kind: .income, amount: 2000, fee: 0, date: day(2), sequence: 0, accountID: "a")]
        )
        try BackupService().replaceLibrary(with: document, in: context)
        let fresh = ModelContext(container)
        #expect(try fresh.fetch(FetchDescriptor<Account>()).map(\.name) == ["新账户"])
        #expect(try fresh.fetchCount(FetchDescriptor<ShoppingItem>()) == 0)
        #expect(try fresh.fetchCount(FetchDescriptor<Budget>()) == 0)
        let transactions = try LibraryService().loadTransactions(from: fresh)
        #expect(LedgerReplay.run(transactions: transactions).balances["新账户"] == 2000)
    }

    @Test func invalidBackupReferencesAreRejectedBeforeReplacing() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "原账户"))
        try context.save()
        let document = BackupDocument(accounts: [], categories: [], transactions: [
            BackupTransaction(id: "t", kind: .expense, amount: 1000, fee: 0, date: day(1), sequence: 0, accountID: "missing")
        ])
        #expect(throws: BackupService.BackupError.invalidBackup("账单类型或账户引用无效")) {
            try BackupService().replaceLibrary(with: document, in: context)
        }
        #expect(try ModelContext(container).fetch(FetchDescriptor<Account>()).map(\.name) == ["原账户"])
    }

    @Test(arguments: ["category", "subcategory", "budget", "rule", "shopping"])
    func importRejectsLibrariesWithOnlyNonTransactionData(_ kind: String) throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        switch kind {
        case "category": context.insert(LedgerStore.Category(flow: .expense, name: "已有分类"))
        case "subcategory": context.insert(Subcategory(name: "已有子分类"))
        case "budget": context.insert(Budget(category: "", amount: 5000))
        case "rule": context.insert(RecurringRule(kind: .expense, amount: 100, account: "账户", recurrence: "monthly:1", startDate: day(1)))
        default: context.insert(ShoppingItem(name: "已有清单"))
        }
        try context.save()
        let csv = """
        收支类型,账单类型,金额,记账日期,账户名称
        支出,普通收支,1,2026-3-1 12:00,账户
        """
        let imported = try XiaoqingImporter().importCSV(csv)
        #expect(throws: ImportError.libraryNotEmpty) {
            try LibraryService().importResult(imported, confirmations: [], into: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<Account>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
    }

    @Test func renamingUpdatesBothSidesOfPausedRecurringTransfers() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "甲"))
        context.insert(Account(name: "乙"))
        let rule = RecurringRule(kind: .transfer, amount: 1000, account: "甲", toAccount: "乙", recurrence: "monthly:15", startDate: day(1))
        rule.isPaused = true
        context.insert(rule)
        try context.save()
        try EditingService().renameAccount("甲", to: "新甲", into: context)
        try EditingService().renameAccount("乙", to: "新乙", into: context)
        #expect(rule.account == "新甲")
        #expect(rule.toAccount == "新乙")
        rule.isPaused = false
        try RecurringService().catchUp(asOf: day(15), into: context)
        let transactions = try LibraryService().loadTransactions(from: context)
        let balances = LedgerReplay.run(transactions: transactions).balances
        #expect(balances["新甲"] == -1000)
        #expect(balances["新乙"] == 1000)
    }

    @Test func invalidLaterMappingRejectsWholePaymentBatch() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "支付宝"))
        try context.save()
        var later = bill("alipay-2")
        later.paymentMethod = "银行卡"
        #expect(throws: EditingService.PaymentImportError.invalidAccount("缺失账户")) {
            try EditingService().importPaymentBills([bill("alipay-1"), later], paymentMethodToAccount: ["银行卡": "缺失账户"], into: context)
        }
        // 即使调用方之后保存，也不应把前半批或其分类写进库。
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 0)
    }

    @Test(arguments: [false, true])
    func missingOrInactivePlatformAccountDoesNotFallBackToUnrelatedAccount(_ inactive: Bool) throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "无关账户"))
        if inactive {
            let account = Account(name: "支付宝")
            account.isInactive = true
            context.insert(account)
        }
        try context.save()
        #expect(throws: EditingService.PaymentImportError.invalidAccount("支付宝")) {
            try EditingService().importPaymentBills([bill("alipay-1")], paymentMethodToAccount: [:], into: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
    }

    @Test func paymentCategoriesAreReusedWithinFlowButSeparateAcrossFlows() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "支付宝"))
        var income = bill("income")
        income.kind = .income
        try EditingService().importPaymentBills([bill("expense-1"), bill("expense-2"), income], paymentMethodToAccount: [:], into: context)
        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        #expect(categories.count == 2)
        #expect(Set(categories.map(\.flow)) == ["expense", "income"])
        let repeated = try EditingService().importPaymentBills([bill("expense-1"), income], paymentMethodToAccount: [:], into: context)
        #expect(repeated.imported == 0)
        #expect(repeated.duplicates == 2)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 2)
    }

    @Test func weeklyCatchUpIncludesStartDateAndRemainsIdempotentAcrossForegrounds() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "账户"))
        // 界面只选日期，保留的时分秒不能导致当天首期丢失。
        context.insert(RecurringRule(kind: .expense, amount: 1000, account: "账户", recurrence: "weekly:3", startDate: day(4, hour: 16)))
        let service = RecurringService()
        #expect(try service.catchUp(asOf: day(4, hour: 16), into: context) == 1)
        #expect(try service.catchUp(asOf: day(11, hour: 8), into: context) == 0)
        #expect(try service.catchUp(asOf: day(11), into: context) == 1)
        #expect(try service.catchUp(asOf: day(11, hour: 16), into: context) == 0)
        #expect(try service.catchUp(asOf: day(25), into: context) == 2)
        let dates = try LibraryService().loadTransactions(from: context).map(\.date)
        #expect(dates == [day(4), day(11), day(18), day(25)])
    }

    @Test func movingOrdinaryBillToFutureDelaysItsBalanceEffect() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "账户"))
        let service = EditingService()
        let transaction = try service.addTransaction(TransactionDraft(kind: .expense, amount: 1000, date: day(1), account: "账户"), into: context)
        try service.updateTransaction(transaction.id, with: TransactionDraft(kind: .expense, amount: 1000, date: day(20), account: "账户"), into: context)
        let values = try LibraryService().loadTransactions(from: context)
        #expect(LedgerTransaction.effectiveOnly(values, asOf: day(10)).isEmpty)
        #expect(LedgerTransaction.effectiveOnly(values, asOf: day(20)).count == 1)
    }

    @Test func editingOnlyNotePreservesSeparateEffectiveDate() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Transaction(id: "t", kind: .repayment, amount: 1000, date: day(1), sequence: 0, effectiveDate: day(20)))
        try context.save()
        try EditingService().updateTransaction("t", with: TransactionDraft(kind: .repayment, amount: 1000, date: day(1), note: "改备注"), into: context)
        #expect(try LibraryService().loadTransactions(from: context).first?.effectiveDate == day(20))
    }

    @Test(arguments: [CategoryFlow.expense, .income])
    func deletingSameNamedSubcategoryOnlyChangesSelectedFlow(_ flow: CategoryFlow) throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = EditingService()
        for kind in [TransactionKind.expense, .income] {
            _ = try service.addTransaction(TransactionDraft(kind: kind, amount: 1000, date: day(1), category: "其他", subcategory: "同名"), into: context)
        }
        try service.deleteSubcategory(named: "同名", in: "其他", flow: flow, into: context)
        let transactions = try LibraryService().loadTransactions(from: context)
        let selectedKind: TransactionKind = flow == .expense ? .expense : .income
        #expect(transactions.first { $0.kind == selectedKind }?.subcategory == nil)
        #expect(transactions.first { $0.kind != selectedKind }?.subcategory == "同名")
        #expect(try context.fetchCount(FetchDescriptor<Subcategory>()) == 1)
    }

    @Test func budgetExclusionsApplyToTotalCategoriesAndFeesWithoutChangingReports() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = BudgetService()
        try service.setBudget(amount: 10000, into: context)
        try service.setBudget(category: "餐饮", amount: 5000, into: context)
        let transactions = [
            LedgerTransaction(id: "normal", kind: .expense, amount: 1000, date: day(1), sequence: 0, category: "餐饮"),
            LedgerTransaction(id: "no-budget", kind: .expense, amount: 2000, date: day(1), sequence: 1, category: "餐饮", excludedFromBudget: true),
            LedgerTransaction(id: "no-stats", kind: .expense, amount: 4000, date: day(1), sequence: 2, category: "餐饮", excludedFromStats: true),
            LedgerTransaction(id: "fee", kind: .transfer, amount: 5000, fee: 300, date: day(1), sequence: 3, excludedFromBudget: true)
        ]
        let statuses = try service.statuses(for: 2026, month: 3, transactions: transactions, calendar: beijingCalendar, into: context)
        #expect(statuses.first { $0.isTotal }?.spent == 1000)
        #expect(statuses.first { !$0.isTotal }?.spent == 1000)
        #expect(LedgerStats.monthly(transactions, calendar: beijingCalendar).first?.expense == 3300)
    }

    @Test(arguments: [TransactionKind.transfer, .repayment], [200, -200])
    func excludedTransferAndRepaymentFeesStillAffectBalances(_ kind: TransactionKind, _ fee: Int) {
        let transaction = LedgerTransaction(id: "t", kind: kind, amount: 3000, fee: fee, date: day(1), sequence: 0, account: "甲", toAccount: "乙", excludedFromStats: true)
        #expect(LedgerStats.monthly([transaction], calendar: beijingCalendar).first?.expense == 0)
        let balances = LedgerReplay.run(transactions: [transaction]).balances
        #expect(balances["甲"] == -3000 - fee)
        #expect(balances["乙"] == 3000)
    }
}
