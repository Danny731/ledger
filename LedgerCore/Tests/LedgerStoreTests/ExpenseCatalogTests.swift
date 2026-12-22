import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct ExpenseCatalogTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self,
                           Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func emptyLibraryCanStillImportAndExistingCatalogMigratesOnce() throws {
        let db = try container()
        let context = ModelContext(db)
        try ExpenseCatalog.installIfNeeded(in: context)
        #expect(try LibraryService.isEmpty(in: context))
        let account = Account(name: "测试账户")
        context.insert(account)
        let edit = EditingService()
        try edit.addCategory(named: "住宿", flow: .expense, subcategory: "房租", into: context)
        try edit.addCategory(named: "居住", flow: .expense, subcategory: "自定义", into: context)
        try edit.addCategory(named: "住宿", flow: .income, subcategory: "补贴", into: context)
        try edit.addCategory(named: "娱乐", flow: .expense, subcategory: "电影", into: context)
        try edit.addCategory(named: "购物", flow: .expense, subcategory: "日常", into: context)
        let rule = RecurringRule(kind: .expense, amount: 500, category: "会员/通讯", subcategory: "购物会员",
                                 account: account.name, recurrence: "monthly:1", startDate: .now)
        context.insert(rule)
        let samples: [(TransactionKind, String, String)] = [
            (.expense, "购物", "美妆"), (.expense, "娱乐", "电影"), (.expense, "住宿", "房租"),
            (.income, "住宿", "补贴"), (.expense, "购物", "日常"), (.expense, "餐饮", "甜品"),
            (.refund, "购物", "美妆"), (.repayment, "住宿", "房租")
        ]
        let records = samples.enumerated().map { index, sample in
            Transaction(id: "id-\(index)", kind: sample.0, amount: 500, date: .now, sequence: index,
                        category: sample.1, subcategory: sample.2, note: "测试", account: account)
        }
        for bill in records { context.insert(bill) }
        try context.save()
        let balances = LedgerReplay.run(transactions: records.map { $0.toValue() }).balances
        try ExpenseCatalog.installIfNeeded(in: context)
        try ExpenseCatalog.installIfNeeded(in: context)
        let parents = try context.fetch(FetchDescriptor<LedgerStore.Category>()).filter { $0.flow == "expense" }
        #expect(parents.count == 11)
        #expect(parents.flatMap(\.subcategories).count == 40)
        #expect(Set(parents.map(\.name)) == Set(ExpenseCatalog.presets.map(\.name)))
        #expect(parents.first { $0.name == "居住" }?.subcategories.contains { $0.name == "自定义" } == true)
        #expect(rule.subcategory == "购物会员")
        try edit.updateTransaction("id-1", with: .init(kind: .expense, amount: 500, date: records[1].date,
            category: "娱乐", subcategory: "电影", note: "仅修改备注", account: account.name), into: context)
        #expect(parents.first { $0.name == "娱乐" }?.subcategories.contains { $0.name == "电影" } == false)
        #expect(records.map(\.category) == samples.map { $0.1 })
        #expect(records.map(\.subcategory) == samples.map { $0.2 })
        #expect(LedgerReplay.run(transactions: records.map { $0.toValue() }).balances == balances)
    }

    @Test func separateBudgetsKeepBothParentsAndHistoricalPathsRemainSearchable() throws {
        let db = try container()
        let context = ModelContext(db)
        let edit = EditingService()
        let account = Account(name: "样本")
        context.insert(account)
        for name in ["住宿", "居住"] {
            try edit.addCategory(named: name, flow: .expense, subcategory: "旧分类", into: context)
            context.insert(Budget(category: name, amount: 10000))
        }
        let original = try edit.addTransaction(.init(kind: .expense, amount: 100, date: .now,
            category: "住宿", subcategory: "旧分类", account: account.name), into: context)
        let history = try edit.addTransaction(.init(kind: .expense, amount: 100, date: .now,
            category: "会员/通讯", subcategory: "充值", account: account.name), into: context)
        try ExpenseCatalog.installIfNeeded(in: context)
        let parents = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        let budgets = try context.fetch(FetchDescriptor<Budget>())
        #expect(Set(budgets.map(\.category)) == ["住宿", "居住"])
        #expect(original.category == "住宿" && original.subcategory == "旧分类")
        for name in ["住宿", "居住"] {
            #expect(parents.first { $0.name == name }?.subcategories.contains { $0.name == "旧分类" } == true)
        }
        #expect(history.subcategory == "充值")
        #expect(parents.first { $0.name == "会员/通讯" }?.subcategories.count == 2)
    }

    @Test func deletingLastPresetKeepsCustomCatalogOnReload() throws {
        let db = try container()
        let context = ModelContext(db)
        let edit = EditingService()
        context.insert(Account(name: "样本"))
        try context.save()
        try ExpenseCatalog.installIfNeeded(in: context)
        try edit.addCategory(named: "自定义", flow: .expense, into: context)
        for preset in ExpenseCatalog.presets {
            try edit.deleteCategory(named: preset.name, flow: .expense, into: context)
        }
        try ExpenseCatalog.installIfNeeded(in: context)
        let remaining = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        #expect(remaining.map(\.name) == ["自定义"])
    }

    @Test func editsSurviveReloadAndBackupAndFollowRules() throws {
        let db = try container()
        let context = ModelContext(db)
        let account = Account(name: "样本")
        context.insert(account)
        try context.save()
        try ExpenseCatalog.installIfNeeded(in: context)
        let edit = EditingService()
        try edit.saveSubcategory(original: nil, name: "新名称", symbol: "pencil", in: "餐饮", flow: .expense, into: context)
        let bill = try edit.addTransaction(.init(kind: .expense, amount: 100, date: .now, category: "餐饮",
                                                 subcategory: "新名称", account: account.name), into: context)
        let rule = RecurringRule(kind: .expense, amount: 100, category: "餐饮", subcategory: "新名称",
                                 account: account.name, recurrence: "monthly:7", startDate: .now)
        context.insert(rule)
        try edit.saveSubcategory(original: "新名称", name: "自选", symbol: "ticket", in: "餐饮", flow: .expense, into: context)
        #expect(bill.subcategory == "自选")
        #expect(rule.subcategory == "自选")
        #expect(throws: EditingService.CategoryError.self) {
            try edit.saveSubcategory(original: nil, name: " 自选 ", symbol: nil, in: "餐饮", flow: .expense, into: context)
        }
        let names = ["自选", "三餐", "奶茶咖啡", "饮料", "食材", "零食", "聚餐"]
        try edit.setSubcategoryOrder(names, in: "餐饮", flow: .expense, into: context)
        try edit.deleteSubcategory(named: "饮料", in: "餐饮", flow: .expense, into: context)
        let backup = try BackupService().exportDocument(from: context)
        let restoredDB = try container()
        let restored = ModelContext(restoredDB)
        try BackupService().restore(BackupCodec.decode(BackupCodec.encode(backup)), into: restored)
        try ExpenseCatalog.installIfNeeded(in: restored)
        let meal = try #require(try restored.fetch(FetchDescriptor<LedgerStore.Category>()).first { $0.name == "餐饮" })
        let children = meal.subcategories.sorted { $0.sortOrder < $1.sortOrder }
        #expect(children.map(\.name) == names.filter { $0 != "饮料" })
        #expect(children.first?.symbolName == "ticket")
        try edit.deleteSubcategory(named: "自选", in: "餐饮", flow: .expense, into: context)
        #expect(rule.subcategory.isEmpty && bill.subcategory.isEmpty)
    }

    @Test func batchRejectsMissingOrMixedRecordsBeforeChangingAnyBill() throws {
        let db = try container()
        let context = ModelContext(db)
        let edit = EditingService()
        let first = Transaction(id: "first", kind: .expense, amount: 100, date: .now, sequence: 1, category: "餐饮")
        let second = Transaction(id: "second", kind: .expense, amount: 200, date: .now, sequence: 2, category: "购物")
        let income = Transaction(id: "income", kind: .income, amount: 500, date: .now, sequence: 3, category: "工资")
        for bill in [first, second, income] { context.insert(bill) }
        try context.save()
        try ExpenseCatalog.installIfNeeded(in: context)
        for ids: Set<String> in [["first", "income"], ["second", "missing"]] {
            #expect(throws: EditingService.CategoryError.self) {
                try edit.categorizeExpenses(ids, category: "餐饮", subcategory: "饮料", into: context)
            }
        }
        #expect(second.category == "购物" && first.subcategory.isEmpty)
        try edit.categorizeExpenses(["first", "second"], category: "餐饮", subcategory: "饮料", into: context)
        #expect(first.subcategory == "饮料" && second.subcategory == "饮料")
        #expect(first.amount == 100 && second.amount == 200 && income.category == "工资")
    }
}
