import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct UIAuditStoreTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Account.self, LedgerStore.Category.self, Subcategory.self, Transaction.self, Budget.self,
                           RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    @Test func pendingBadgeStopsExactlyWhenTheRecordBecomesEffective() {
        let due = now.addingTimeInterval(3600)
        let record = LedgerTransaction(id: "schedule", kind: .repayment, amount: 1000,
                                       date: now, sequence: 0, effectiveDate: due)
        #expect(record.isPending(asOf: now))
        #expect(record.isPending(asOf: due.addingTimeInterval(-1)))
        #expect(!record.isPending(asOf: due))
        #expect(!record.isPending(asOf: due.addingTimeInterval(1)))
    }

    @Test func pendingExpenseDoesNotConsumeTotalOrCategoryBudgets() throws {
        let db = try container(), context = ModelContext(db)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let parts = calendar.dateComponents([.year, .month], from: now)
        let service = BudgetService()
        try service.setBudget(amount: 1000, into: context)
        try service.setBudget(category: "餐饮", amount: 1000, into: context)
        let pending = LedgerTransaction(id: "pending", kind: .expense, amount: 2000, date: now,
                                        sequence: 0, effectiveDate: now.addingTimeInterval(3600), category: "餐饮")
        let before = try service.statuses(for: parts.year!, month: parts.month!, transactions: [pending], calendar: calendar, asOf: now, into: context)
        #expect(before.allSatisfy { $0.spent == 0 })
        let after = try service.statuses(for: parts.year!, month: parts.month!, transactions: [pending], calendar: calendar, asOf: now.addingTimeInterval(3600), into: context)
        #expect(after.allSatisfy { $0.spent == 2000 })
    }

    @Test func emptyCategoryCanBeDeletedWithoutCreatingAFakeDestination() throws {
        let db = try container(), context = ModelContext(db)
        context.insert(LedgerStore.Category(flow: .expense, name: "空分类"))
        try context.save()
        try EditingService().deleteCategory(named: "空分类", flow: .expense, into: context)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 0)
    }

    @Test func unclassifiedExpensesAppearInCategorySubcategoryAndDrilldown() {
        let values = [LedgerTransaction(id: "nil", kind: .expense, amount: 1000, date: now, sequence: 0),
                      LedgerTransaction(id: "named", kind: .expense, amount: 2000, date: now, sequence: 1, category: "未分类")]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let parts = calendar.dateComponents([.year, .month], from: now)
        let categories = CategoryStats.expenseByCategory(values, calendar: calendar, year: parts.year!, month: parts.month!)
        let subcategories = CategoryStats.expenseBySubcategory(values, calendar: calendar, year: parts.year!, month: parts.month!)
        #expect(categories.count == 1)
        #expect(categories.first?.amount == 3000)
        #expect(categories == subcategories)
        #expect(CategoryStats.expenseTransactions(values, calendar: calendar, year: parts.year!, month: parts.month!, category: "未分类").count == 2)
    }
}

@Suite @MainActor struct ShoppingPurchaseAuditTests {
    private func database(url: URL? = nil) throws -> ModelContainer {
        let config = url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: Account.self, LedgerStore.Category.self, Subcategory.self, Transaction.self,
                                  Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: config)
    }
    private func seed(_ context: ModelContext) throws -> ShoppingItem {
        context.insert(Account(name: "购买账户"))
        let item = ShoppingItem(name: "清单商品", estimatedAmount: 1000)
        context.insert(item)
        try context.save()
        return item
    }
    private var draft: TransactionDraft { .init(kind: .expense, amount: 1234, date: Date(timeIntervalSince1970: 1_700_000_000),
                                                category: "购物", note: "清单商品", account: "购买账户") }

    @Test func purchaseCommitsBillAndRemovalOnceAndReturnsActualBillID() throws {
        let db = try database(), context = ModelContext(db)
        let item = try seed(context)
        let service = ShoppingListService()
        let id = try service.markBought(item, draft: draft, into: context)
        #expect(try context.fetchCount(FetchDescriptor<ShoppingItem>()) == 0)
        let bills = try LibraryService().loadTransactions(from: context)
        #expect(bills.count == 1)
        #expect(bills.first?.id == id)
        #expect(bills.first?.amount == 1234)
        #expect(throws: ShoppingListService.PurchaseError.itemUnavailable) {
            try service.markBought(item, draft: draft, into: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)
    }

    @Test func failingPurchaseRollsBackBillCategoryAndRemovalBeforeRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("purchase.store")
        let db = try database(url: url), context = ModelContext(db)
        _ = try seed(context)
        let item = try ShoppingListService().pending(into: context).first!
        enum Failure: Error { case save }
        let failing = ShoppingListService(saveChanges: { _ in throw Failure.save })
        let autosave = context.autosaveEnabled
        #expect(throws: Failure.save) { try failing.markBought(item, draft: draft, into: context) }
        #expect(context.autosaveEnabled == autosave)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 0)
        #expect(try ShoppingListService().pending(into: context).count == 1)
        let reopened = try database(url: url), reader = ModelContext(reopened)
        #expect(try reader.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<ShoppingItem>()) == 1)
        try ShoppingListService().markBought(item, draft: draft, into: context)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<ShoppingItem>()) == 0)
    }

    @Test func invalidPurchaseDoesNotRemoveItemOrInsertNegativeBill() throws {
        let db = try database(), context = ModelContext(db)
        let item = try seed(context)
        var invalid = draft
        invalid.amount = -1
        #expect(throws: ShoppingListService.PurchaseError.invalidDraft) { try ShoppingListService().markBought(item, draft: invalid, into: context) }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<ShoppingItem>()) == 1)
    }
}

@Suite @MainActor struct InstallmentSaveAuditTests {
    @Test func installmentFailureDoesNotLeavePurchaseWithoutRepaymentSchedule() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("installment.store")
        func open() throws -> ModelContainer {
            try ModelContainer(for: Account.self, LedgerStore.Category.self, Subcategory.self, Transaction.self,
                               Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: ModelConfiguration(url: url))
        }
        let db = try open(), context = ModelContext(db)
        context.insert(Account(name: "分期卡", isLiability: true))
        context.insert(Account(name: "还款来源"))
        try context.save()
        let draft = TransactionDraft(kind: .expense, amount: 10000, date: Date(timeIntervalSince1970: 1_700_000_000), category: "购物", account: "分期卡")
        enum Failure: Error { case save }
        let failing = EditingService(saveInstallmentChanges: { _ in throw Failure.save })
        let options = EditingService.Installment(periodCount: 3, feePerPeriod: 100, repaymentAccount: "还款来源")
        #expect(throws: Failure.save) { try failing.addInstallment(draft, installment: options, into: context) }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 0)
        let reopened = try open()
        #expect(try ModelContext(reopened).fetchCount(FetchDescriptor<Transaction>()) == 0)
        let created = try EditingService().addInstallment(draft, installment: options, into: context)
        #expect(created.count == 4)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 4)
    }
}
