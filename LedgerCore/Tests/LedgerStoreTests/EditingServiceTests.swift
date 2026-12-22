import Foundation
import LedgerCore
import SwiftData
import Testing

@testable import LedgerStore

private let fixture = """
收支类型,账单类型,金额,手续费,不计收支,不计预算,分类,子分类,记账日期,备注信息,标签,报销状态,退款状态,退款金额,账本名称,账户名称,转入账户名称,借款账户名称
其他,转账,300,0.00,否,否,还款,信用卡,2026-3-5 9:5,,,否,否,,,储蓄卡,信用卡,
收入,退款,50,,否,否,退款,,2026-3-4 10:00,,,否,是,,,储蓄卡,,
支出,借款,200,0.00,否,否,借出,,2026-3-3 20:20,,,否,否,,,储蓄卡,,
其他,转账,10,,否,否,内部转账,,2026-3-3 8:00,【转入】资产余额修改 -560.00>>-550.00,,否,否,,,,信用卡,,
支出,普通收支,60,,否,否,购物,数码,2026-3-2 12:30,"耳机, 黑色",,否,是,50.00,,信用卡,,
其他,转账,1000,-2.50,否,否,内部转账,,2026-3-2 9:00,,,否,否,,,储蓄卡,零钱,
支出,普通收支,20,-0.50,否,否,餐饮,三餐,2026-3-1 12:00,,,否,否,,,储蓄卡,,
支出,普通收支,20,-0.50,否,否,餐饮,三餐,2026-3-1 12:00,,,否,否,,,储蓄卡,,
收入,普通收支,8000,,否,否,职业收入,薪资,2026-3-1 9:00,,,否,否,,,储蓄卡,,
其他,转账,500,,否,否,内部转账,,2026-2-28 16:40,【资产初始化】初期余额-500.0,,否,否,,,信用卡,,
其他,转账,1234.56,,否,否,内部转账,,2026-2-28 16:30,【资产初始化】初期余额1234.56,,否,否,,,,储蓄卡,
"""

private func makeContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    return try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: configuration)
}

private func importedLibrary() throws -> (ModelContainer, ImportResult) {
    let container = try makeContainer()
    let result = try XiaoqingImporter().importCSV(fixture)
    try LibraryService().importResult(result, confirmations: [], into: container)
    return (container, result)
}

@Suite struct EditingServiceTransactionTests {
    /// 新记 → 余额净资产变化正确；编辑 → 随之更新；删除 → 恢复原值。
    @Test func addEditDeleteChangesBalancesCorrectly() throws {
        let (container, importResult) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()
        let reader = LibraryService()

        func balances() throws -> ReplayReport {
            LedgerReplay.run(transactions: try reader.loadTransactions(from: context), excludedFromNetWorth: [])
        }
        let before = try balances()

        // 新记一笔支出 100.00（手续费 1.00）在储蓄卡，餐饮/外卖。
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 12))!
        let draft = TransactionDraft(
            kind: .expense, amount: 10_000, fee: 100, date: date,
            category: "餐饮", subcategory: "外卖", note: "测试", account: "储蓄卡"
        )
        let added = try service.addTransaction(draft, into: context)
        var after = try balances()
        #expect(after.balances["储蓄卡"] == before.balances["储蓄卡"]! - 10_100)
        #expect(after.netWorth == before.netWorth - 10_100)

        // 编辑：改成收入 50.00、无手续费、分类职业收入。
        var edited = draft
        edited.kind = .income
        edited.amount = 5_000
        edited.fee = 0
        edited.category = "职业收入"
        edited.subcategory = nil
        try service.updateTransaction(added.id, with: edited, into: context)
        after = try balances()
        #expect(after.balances["储蓄卡"] == before.balances["储蓄卡"]! + 5_000)
        #expect(after.netWorth == before.netWorth + 5_000)

        // 删除：回到原值。
        try service.deleteTransaction(added.id, into: context)
        after = try balances()
        #expect(after.balances["储蓄卡"] == before.balances["储蓄卡"])
        #expect(after.netWorth == before.netWorth)
        #expect(try reader.loadTransactions(from: context).count == importResult.transactions.count)
    }

    @Test func transferFeeChargesPayerOnlyOnNewTransaction() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 9))!
        try service.addTransaction(
            TransactionDraft(kind: .transfer, amount: 50_000, fee: -250, date: date, account: "储蓄卡", toAccount: "零钱"),
            into: context
        )
        let report = LedgerReplay.run(transactions: try LibraryService().loadTransactions(from: context))
        // 付款方实付 amount + fee，收款方收到 amount 原值（ADR 0001）。
        #expect(report.balances["零钱"] == 100_000 + 50_000)
        #expect(report.balances["储蓄卡"] == 774_806 - 49_750)
    }

    @Test func invalidPaymentAmountsFailBeforeCreatingOrEditingBills() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = EditingService()
        let kinds: [TransactionKind] = [.expense, .transfer, .repayment, .lend]
        #expect(Set(TransactionKind.allCases.filter(\.supportsPaymentAdjustment)) == Set(kinds))
        let cases: [(Cents, Cents, TransactionDraft.PaymentError)] = [
            (100, -101, .discountExceedsAmount), (100, .min, .discountExceedsAmount),
            (.max, 1, .overflow), (-1, 20, .negativeAmount)
        ]
        for kind in kinds {
            let good = TransactionDraft(kind: kind, amount: 100, fee: -100, date: .now)
            let bill = try service.addTransaction(good, into: context)
            let original = bill.toValue()
            #expect(original.paidAmount == 0)
            for (amount, fee, problem) in cases {
                let invalid = TransactionDraft(kind: kind, amount: amount, fee: fee, date: good.date,
                                               category: "不应创建", note: "不应保存")
                #expect(throws: problem) { try service.addTransaction(invalid, into: context) }
                #expect(throws: problem) { try service.updateTransaction(bill.id, with: invalid, into: context) }
                #expect(bill.toValue() == original)
            }
        }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == kinds.count)
        #expect(try context.fetchCount(FetchDescriptor<LedgerStore.Category>()) == 0)
        #expect(!context.hasChanges)
    }

    @Test func editingHistoricalNegativePaymentPreservesItsAmountUnlessExplicitlyCorrected() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = EditingService()
        let old = Transaction(id: "sample", kind: .expense, amount: 100, fee: -150, date: .now, sequence: 0)
        context.insert(old)
        try context.save()
        var draft = TransactionDraft(from: old.toValue())
        draft.note = "补记备注"
        draft.category = "历史冲减"
        try service.updateTransaction(old.id, with: draft, into: context)
        let saved = try #require(try LibraryService().loadTransactions(from: container).first)
        #expect(saved.fee == -150 && saved.paidAmount == -50)
        #expect(saved.note == draft.note && saved.category == draft.category)
        draft.kind = .lend
        #expect(throws: TransactionDraft.PaymentError.discountExceedsAmount) {
            try service.updateTransaction(old.id, with: draft, into: context)
        }
        draft.kind = .expense
        draft.fee = -25
        try service.updateTransaction(old.id, with: draft, into: context)
        #expect(old.toValue().paidAmount == 75)
    }

    @Test func repaymentDiscountChangesDebitButNotPrincipalAndCanBecomeFee() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = EditingService()
        try service.addAccount(name: "支付账户", isLiability: false, into: context)
        try service.addAccount(name: "信用卡", isLiability: true, into: context)
        var payment = TransactionDraft(kind: .repayment, amount: 100_000, fee: -500, date: .now,
                                       account: "支付账户", toAccount: "信用卡")
        let saved = try service.addTransaction(payment, into: context)
        let discounted = saved.toValue()
        #expect(LedgerReplay.run(transactions: [discounted]).balances == ["支付账户": -99_500, "信用卡": 100_000])
        #expect(LedgerStats.contribution(discounted, to: .expense) == -500)
        payment.fee = 200
        try service.updateTransaction(saved.id, with: payment, into: context)
        let charged = try #require(try LibraryService().loadTransactions(from: container).first)
        #expect(LedgerReplay.run(transactions: [charged]).balances == ["支付账户": -100_200, "信用卡": 100_000])
        #expect(LedgerStats.contribution(charged, to: .expense) == 200)
    }

    @Test func createsMissingCategoryOnTheFly() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6))!

        try EditingService().addTransaction(
            TransactionDraft(kind: .expense, amount: 1_000, date: date, category: "宠物", subcategory: "猫粮", account: "储蓄卡"),
            into: context
        )
        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        let pet = categories.first { $0.name == "宠物" }
        #expect(pet != nil)
        #expect(pet?.flow == CategoryFlow.expense.rawValue)
        #expect(pet?.subcategories.map(\.name) == ["猫粮"])
    }

    @Test func sequencePlacesSameMinuteAfterExistingBills() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        // 与 fixture 里最后一笔（3-5 9:05 还款）同一分钟。
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 9, minute: 5))!

        let added = try EditingService().addTransaction(
            TransactionDraft(kind: .expense, amount: 100, date: date, account: "储蓄卡"), into: context
        )
        let all = try LibraryService().loadTransactions(from: context)
        let last = all.last
        #expect(last?.id == added.id)
        #expect(added.sequence == 11)
    }

    /// 回归：新记的账单日期早于已有账单时，按时间排到中间而不是浮到最前。
    /// 回归：新记的账单日期早于已有账单时，按时间排到中间而不是浮到最前。
    @Test func backdatedTransactionSortsByDateNotSequence() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        // 记在 3-1（fixture 最早的收支那天），sequence 是全局最大（11）。
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10))!

        let added = try EditingService().addTransaction(
            TransactionDraft(kind: .expense, amount: 100, date: date, account: "储蓄卡"), into: context
        )
        let all = try LibraryService().loadTransactions(from: context)
        #expect(added.sequence == 11)
        // 它在时间轴中间：前面有 3-1 之前（含初始余额）的账单，后面有 3-2 以后的。
        let index = try #require(all.firstIndex(where: { $0.id == added.id }))
        #expect(index > 0 && index < all.count - 1)
        #expect(all[index - 1].date <= added.date)
        #expect(all[index + 1].date >= added.date)
    }

    @Test func refundAccumulatesOnTargetExpense() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        // 目标：fixture 里 3-2 的购物支出 60 元（已带 50 退款，来自导入文件）。
        let target = try #require(try LibraryService().loadTransactions(from: context).first {
            $0.category == "购物" && ($0.refundedAmount ?? 0) == 5_000
        })

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6))!
        let added = try service.addTransaction(
            TransactionDraft(kind: .refund, amount: 1_000, date: date, account: "信用卡", refundTargetID: target.id),
            into: context
        )
        #expect(added.transactionKind == .refund)

        let reloaded = try LibraryService().loadTransactions(from: context)
        let updated = try #require(reloaded.first { $0.id == target.id })
        // 5000 + 1000。
        #expect(updated.refundedAmount == 6_000)

        // 统计：该支出计入月支出 60 − 60 = 0。
        let march = LedgerStats.monthly(reloaded, calendar: calendar).first { $0.month == 3 }
        #expect(march?.expense == 4_650 - 1_000)
    }

    @Test func refundRowItselfCarriesNoStatsWeight() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let before = try LibraryService().loadTransactions(from: context)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6))!
        // 没有指定目标时退款也可以记（比如忘了原账单）：只作为资金流入，不冲减任何支出。
        try EditingService().addTransaction(
            TransactionDraft(kind: .refund, amount: 2_000, date: date, account: "储蓄卡"),
            into: context
        )
        let after = try LibraryService().loadTransactions(from: context)
        let marchBefore = LedgerStats.monthly(before, calendar: calendar).first { $0.month == 3 }?.expense
        let marchAfter = LedgerStats.monthly(after, calendar: calendar).first { $0.month == 3 }?.expense
        // 退款行不进收入也不进支出（口径与导入的退款一致）。
        #expect(marchAfter == marchBefore)
    }
}

@Suite struct EditingServiceAccountTests {
    @Test func customOrderPersistsThroughRestoreAndRejectsStaleAccountLists() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let library = LibraryService()
        let editor = EditingService()
        let names = Array(try library.loadAccountStates(from: context).map(\.name).reversed())
        let bills = try library.loadTransactions(from: context)
        try editor.setAccountOrder(names, into: context)
        let restored = try makeContainer()
        let document = try BackupService().exportDocument(from: ModelContext(container))
        let target = ModelContext(restored)
        try BackupService().restore(document, into: target)
        #expect(try library.loadAccountStates(from: target).map(\.name) == names)
        #expect(try library.loadTransactions(from: target) == bills)
        try editor.addAccount(name: "新账户", isLiability: false, into: target)
        #expect(throws: (any Error).self) { try editor.setAccountOrder(names, into: target) }
        #expect(try library.loadAccountStates(from: target).map(\.name) == names + ["新账户"])
    }

    @Test func refusesDeletingAccountWithTransactionsButAllowsEmpty() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        #expect(try service.deleteAccountIfEmpty("储蓄卡", into: context) == false)

        try service.addAccount(name: "新卡", isLiability: false, into: context)
        #expect(try service.deleteAccountIfEmpty("新卡", into: context) == true)
        #expect(try context.fetch(FetchDescriptor<Account>()).count == 3)
    }

    @Test func renamesAccountAndKeepsTransactionsAttached() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        try service.renameAccount("零钱", to: "微信零钱", into: context)
        let transactions = try LibraryService().loadTransactions(from: context)
        let report = LedgerReplay.run(transactions: transactions)
        #expect(report.balances["微信零钱"] == 100_000)
        #expect(report.balances["零钱"] == nil)
    }

    @Test func duplicateAccountNameIsIgnoredAndRenameCollisionBlocked() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        try service.addAccount(name: "储蓄卡", isLiability: true, into: context)
        #expect(try context.fetch(FetchDescriptor<Account>()).count == 3)

        try service.renameAccount("零钱", to: "储蓄卡", into: context)
        let transactions = try LibraryService().loadTransactions(from: context)
        let report = LedgerReplay.run(transactions: transactions)
        // 改名被拒，零钱的账单还在零钱名下。
        #expect(report.balances["零钱"] == 100_000)
    }
}

@Suite struct EditingServiceCategoryTests {
    @Test func deletingCategoryMovesItsBillsToTarget() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        let moved = try service.deleteCategory(named: "餐饮", flow: .expense, movingBillsTo: "购物", into: context)
        #expect(moved == 2)

        let transactions = try LibraryService().loadTransactions(from: context)
        let dining = transactions.filter { $0.category == "餐饮" }
        #expect(dining.isEmpty)
        let movedBills = transactions.filter { $0.category == "购物" && $0.note != "耳机, 黑色" }
        #expect(movedBills.count == 2)
        #expect(movedBills.allSatisfy { $0.subcategory == nil })

        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        #expect(categories.first { $0.name == "餐饮" } == nil)
        // 三餐子分类随分类一起删掉。
        #expect(try context.fetch(FetchDescriptor<Subcategory>()).map(\.name).sorted() == ["数码", "薪资"])
    }

    @Test func refusesMovingBillsToItselfOrMissingCategory() throws {
        let (container, _) = try importedLibrary()
        let context = ModelContext(container)
        let service = EditingService()

        #expect(try service.deleteCategory(named: "餐饮", flow: .expense, movingBillsTo: "餐饮", into: context) == 0)
        #expect(try service.deleteCategory(named: "餐饮", flow: .expense, movingBillsTo: "不存在", into: context) == 0)
        #expect(try context.fetch(FetchDescriptor<LedgerStore.Category>()).count == 3)
    }
}
