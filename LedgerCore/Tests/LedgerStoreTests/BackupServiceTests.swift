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

private func importedLibrary() throws -> ModelContainer {
    let container = try makeContainer()
    let result = try XiaoqingImporter().importCSV(fixture)
    try LibraryService().importResult(
        result,
        confirmations: [.init(name: "信用卡", isLiability: true, excludedFromNetWorth: false),
                        .init(name: "零钱", isLiability: false, excludedFromNetWorth: true)],
        into: container
    )
    return container
}

@Suite struct BackupServiceTests {
    @Test func creditStatementRoundTripsWithItsAccountAndLeavesBillsIntact() throws {
        let source = try importedLibrary()
        let context = ModelContext(source)
        let statement = CreditCardStatement(date: Date(timeIntervalSince1970: 1_700_000_000), amount: 12_345)
        let bills = try LibraryService().loadTransactions(from: context)
        try EditingService().setCreditStatement(statement, for: "信用卡", into: context)
        try EditingService().setCreditStatementDay(31, for: "信用卡", into: context)
        #expect(try LibraryService().loadTransactions(from: context) == bills)
        let document = try BackupService().exportDocument(from: context)
        let restored = ModelContext(try makeContainer())
        try BackupService().restore(BackupCodec.decode(BackupCodec.encode(document)), into: restored)
        let accounts = try LibraryService().loadAccountStates(from: restored)
        #expect(accounts.first { $0.name == "信用卡" }?.creditStatement == statement)
        #expect(accounts.first { $0.name == "信用卡" }?.creditStatementDay == 31)
        #expect(accounts.first { $0.name == "零钱" }?.creditStatement == nil)
    }

    @Test func cardPostingDatesRoundTripAfterAccountSettingsChange() throws {
        let source = try makeContainer()
        let context = ModelContext(source)
        let account = Account(name: "测试卡", isLiability: true)
        account.creditStatementDay = 7
        context.insert(account)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let original = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 23)))
        let next = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 8)))
        let future = try #require(calendar.date(from: DateComponents(year: 2100, month: 1, day: 8)))
        let expense = Transaction(id: "buy", kind: .expense, amount: 900, date: original, sequence: 0, account: account)
        let refund = Transaction(id: "refund", kind: .refund, amount: 150, date: next, sequence: 1, account: account)
        expense.cardPostingDate = next
        refund.cardPostingDate = future
        context.insert(expense)
        context.insert(refund)
        account.creditStatementDay = nil
        account.isLiability = false
        try context.save()

        let service = BackupService()
        let document = try service.exportDocument(from: context)
        let decoded = try BackupCodec.decode(BackupCodec.encode(document))
        #expect(decoded.transactions.map(\.cardPostingDate) == [next, future])
        let restored = ModelContext(try makeContainer())
        try service.restore(decoded, into: restored)
        let bills = try LibraryService().loadTransactions(from: restored)
        #expect(bills.map(\.date) == [original, next])
        #expect(bills.map(\.effectiveDate) == [original, next])
        #expect(bills.map(\.cardPostingDate) == [next, future])
    }

    @Test func v15WithoutCardPostingDatesPreservesOriginalBills() throws {
        let source = try importedLibrary()
        let service = BackupService()
        var legacy = try service.exportDocument(from: ModelContext(source))
        legacy.version = 15
        let data = try BackupCodec.encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("cardPostingDate"))
        let restored = try makeContainer()
        try service.restore(BackupCodec.decode(data), into: ModelContext(restored))
        let before = try fullSnapshot(from: source)
        #expect(try fullSnapshot(from: restored) == before)
    }

    @Test func invalidCardPostingCannotReplaceExistingBills() throws {
        let source = try importedLibrary()
        let context = ModelContext(source)
        let before = try fullSnapshot(from: source)
        let service = BackupService()
        let original = try service.exportDocument(from: context)
        let index = try #require(original.transactions.firstIndex { $0.kind == TransactionKind.expense.rawValue })
        var entry = original.transactions[index]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let start = calendar.startOfDay(for: entry.date)
        entry.cardPostingDate = start
        var missingAccount = entry
        missingAccount.accountID = ""
        var wrongKind = entry
        wrongKind.kind = TransactionKind.income.rawValue
        var tooEarly = entry
        tooEarly.cardPostingDate = start.addingTimeInterval(-1)
        var delayed = entry
        delayed.effectiveDate = start.addingTimeInterval(86_400)
        let period = BackupTransaction(id: "schedule", kind: .repayment, amount: 100, fee: 0, date: entry.date,
                                       sequence: 200, toAccountID: entry.accountID, installmentPurchaseID: entry.id)
        for invalid in [[missingAccount], [wrongKind], [tooEarly], [delayed], [entry, period]] {
            var broken = original
            broken.transactions = invalid
            #expect(throws: BackupService.BackupError.invalidBackup("信用卡账单计入日期或关联账单无效")) {
                try service.replaceLibrary(with: broken, in: context)
            }
            #expect(try fullSnapshot(from: source) == before)
        }

        // 同一个北京时间自然日可按零点保存，即使原消费发生在白天。
        var valid = original
        valid.transactions[index] = entry
        try service.replaceLibrary(with: valid, in: context)
        let restored = try LibraryService().loadTransactions(from: context)
        #expect(restored.first { $0.id == entry.id }?.cardPostingDate == start)
    }

    /// 验收标准：备份 → 清库 → 恢复 → 数据完全一致。
    @Test func backupWipeRestoreRoundTripsExactly() throws {
        let source = try importedLibrary()
        let service = BackupService()
        let reader = LibraryService()

        let sourceContext = ModelContext(source)
        let document = try service.exportDocument(from: sourceContext)
        let snapshotBefore = try fullSnapshot(from: source)

        // 清库。
        try service.wipeLibrary(in: sourceContext)
        #expect(try fullSnapshot(from: source).transactions.isEmpty)

        // 恢复到刚清空的库。
        try service.restore(document, into: sourceContext)
        let snapshotAfter = try fullSnapshot(from: source)

        #expect(snapshotBefore.accounts == snapshotAfter.accounts)
        #expect(snapshotBefore.categories == snapshotAfter.categories)
        #expect(snapshotBefore.transactions == snapshotAfter.transactions)

        // 重放结果也一致（余额、净资产、不计净资产集合）。
        #expect(snapshotBefore.replay == snapshotAfter.replay)
    }

    /// 恢复到另一个全新的空容器也一致。
    @Test func restoreIntoFreshContainerMatches() throws {
        let source = try importedLibrary()
        let service = BackupService()
        let document = try service.exportDocument(from: ModelContext(source))
        let snapshotBefore = try fullSnapshot(from: source)

        let target = try makeContainer()
        try service.restore(document, into: ModelContext(target))
        let snapshotAfter = try fullSnapshot(from: target)

        #expect(snapshotBefore == snapshotAfter)
    }

    @Test func refusesRestoringIntoNonEmptyLibrary() throws {
        let source = try importedLibrary()
        let service = BackupService()
        let document = try service.exportDocument(from: ModelContext(source))

        #expect(throws: BackupService.BackupError.libraryNotEmpty) {
            try service.restore(document, into: ModelContext(source))
        }
    }

    @Test func codecRoundTripsThroughJSON() throws {
        let source = try importedLibrary()
        let document = try BackupService().exportDocument(from: ModelContext(source))

        let data = try BackupCodec.encode(document)
        let decoded = try BackupCodec.decode(data)
        #expect(decoded == document)
        #expect(decoded.version == BackupDocument.currentVersion)
        #expect(decoded.format == BackupDocument.formatName)
    }

    @Test func codecRejectsForeignFilesAndFutureVersions() throws {
        struct NotABackup: Codable { var hello: String }
        let foreign = try JSONEncoder().encode(NotABackup(hello: "world"))
        #expect(throws: BackupCodec.CodecError.notABackup) {
            _ = try BackupCodec.decode(foreign)
        }

        var future = try BackupService().exportDocument(from: ModelContext(try importedLibrary()))
        future.version = BackupDocument.currentVersion + 1
        let futureData = try BackupCodec.encode(future)
        #expect(throws: BackupCodec.CodecError.unsupportedVersion(BackupDocument.currentVersion + 1)) {
            _ = try BackupCodec.decode(futureData)
        }
    }

    @Test func shoppingItemsRoundTripThroughJSONWipeAndFreshLibrary() throws {
        let source = try makeContainer()
        let context = ModelContext(source)
        let pending = ShoppingItem(name: "台灯", estimatedAmount: 12_345, note: "暖光，放书桌")
        pending.createdAt = Date(timeIntervalSince1970: 1_800_000_000.123)
        let done = ShoppingItem(name: "收纳盒", estimatedAmount: 0, note: "")
        done.createdAt = Date(timeIntervalSince1970: 1_800_000_001.456)
        done.isDone = true
        context.insert(pending)
        context.insert(done)
        try context.save()

        let service = BackupService()
        let document = try service.exportDocument(from: context)
        let decoded = try BackupCodec.decode(BackupCodec.encode(document))
        #expect(decoded == document)
        #expect(decoded.shoppingItems == [
            BackupShoppingItem(name: "台灯", estimatedAmount: 12_345, note: "暖光，放书桌",
                               createdAt: pending.createdAt, isDone: false),
            BackupShoppingItem(name: "收纳盒", estimatedAmount: 0, note: "",
                               createdAt: done.createdAt, isDone: true)
        ])

        // 没有账户、账单，只有清单的备份也能在新库中恢复。
        let target = try makeContainer()
        let targetContext = ModelContext(target)
        try service.restore(decoded, into: targetContext)
        #expect(try service.exportDocument(from: targetContext).shoppingItems == decoded.shoppingItems)
        #expect(try ShoppingListService().pending(into: targetContext).map(\.name) == ["台灯"])

        try service.wipeLibrary(in: context)
        #expect(try ModelContext(source).fetchCount(FetchDescriptor<ShoppingItem>()) == 0)
        try service.restore(decoded, into: context)
        #expect(try service.exportDocument(from: context).shoppingItems == decoded.shoppingItems)
    }

    @Test func refusesRestoringOverExistingShoppingItems() throws {
        let source = try makeContainer()
        let context = ModelContext(source)
        context.insert(ShoppingItem(name: "待买物品"))
        try context.save()
        let service = BackupService()
        let document = try service.exportDocument(from: context)

        #expect(throws: BackupService.BackupError.libraryNotEmpty) {
            try service.restore(document, into: context)
        }
        #expect(try context.fetchCount(FetchDescriptor<ShoppingItem>()) == 1)
    }

    @Test func rejectsCompletelyEmptyBackup() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = BackupService()
        let document = try service.exportDocument(from: context)
        #expect(throws: BackupService.BackupError.emptyBackup) {
            try service.restore(document, into: context)
        }
    }

    /// 旧备份缺少新增字段时仍能恢复，当前购物清单在清库时移除。
    @Test func restoresLegacyBackupWithoutOptionalSections() throws {
        let source = try importedLibrary()
        let context = ModelContext(source)
        let service = BackupService()
        let document = try service.exportDocument(from: context)
        let before = try fullSnapshot(from: source)
        var json = try #require(JSONSerialization.jsonObject(with: BackupCodec.encode(document)) as? [String: Any])
        json["version"] = 1
        for key in ["budgets", "recurringRules", "shoppingItems"] { json.removeValue(forKey: key) }
        let decoded = try BackupCodec.decode(JSONSerialization.data(withJSONObject: json))
        #expect(decoded.budgets.isEmpty)
        #expect(decoded.recurringRules.isEmpty)
        #expect(decoded.shoppingItems.isEmpty)
        #expect(decoded.version == 1)

        context.insert(ShoppingItem(name: "不在旧备份中的物品"))
        try context.save()
        try service.wipeLibrary(in: context)
        try service.restore(decoded, into: context)
        #expect(try fullSnapshot(from: source) == before)
        #expect(try ModelContext(source).fetchCount(FetchDescriptor<ShoppingItem>()) == 0)
    }

    // MARK: - 快照工具

    struct FullSnapshot: Equatable {
        var accounts: [AccountState]
        var categories: [String]
        var transactions: [LedgerTransaction]
        var replay: ReplayReport
    }

    private func fullSnapshot(from container: ModelContainer) throws -> FullSnapshot {
        let context = ModelContext(container)
        let reader = LibraryService()
        let transactions = try reader.loadTransactions(from: context)
        let accounts = try reader.loadAccountStates(from: context)
        let categoryNames = try context.fetch(FetchDescriptor<LedgerStore.Category>())
            .map { "\($0.flow):\($0.name):\($0.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name).joined(separator: ","))" }
            .sorted()
        let excluded = Set(accounts.filter(\.excludedFromNetWorth).map(\.name))
        return FullSnapshot(
            accounts: accounts,
            categories: categoryNames,
            transactions: transactions,
            replay: LedgerReplay.run(transactions: transactions, excludedFromNetWorth: excluded)
        )
    }
}
