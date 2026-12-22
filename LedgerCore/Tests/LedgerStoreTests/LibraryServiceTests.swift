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
其他,转账,10,,否,否,内部转账,,2026-3-3 8:00,【转入】资产余额修改 -560.00>>-550.00,,否,否,,,,信用卡,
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

@Suite struct LibraryServiceTests {
    @Test func roundTripsImportedDataThroughTheStore() throws {
        let result = try XiaoqingImporter().importCSV(fixture)
        let container = try makeContainer()
        let service = LibraryService()

        try service.importResult(result, confirmations: [], into: container)

        let transactions = try service.loadTransactions(from: container)
        #expect(transactions.count == 11)
        #expect(transactions.map(\.kind) == result.transactions.map(\.kind))

        // 回读后重放，余额应与直接从导入结果重放一致（同 LedgerCoreTests 的预期数字）。
        let report = LedgerReplay.run(transactions: transactions, checkpoints: result.checkpoints)
        #expect(report.balances["储蓄卡"] == 774_806)
        #expect(report.balances["零钱"] == 100_000)
        #expect(report.balances["信用卡"] == -25000)
        #expect(report.loanReceivable == 20_000)
        #expect(report.netWorth == 869_806)
        #expect(report.allCheckpointsPassed)
    }

    @Test func appliesAccountConfirmations() throws {
        let result = try XiaoqingImporter().importCSV(fixture)
        let container = try makeContainer()
        let service = LibraryService()

        try service.importResult(
            result,
            confirmations: [.init(name: "信用卡", isLiability: true, excludedFromNetWorth: false),
                            .init(name: "零钱", isLiability: false, excludedFromNetWorth: true)],
            into: container
        )

        let context = ModelContext(container)
        let states = try service.loadAccountStates(from: context)
        #expect(states.first { $0.name == "信用卡" }?.isLiability == true)
        #expect(states.first { $0.name == "零钱" }?.excludedFromNetWorth == true)
        #expect(states.first { $0.name == "储蓄卡" }?.isLiability == false)
    }

    @Test func refusesToImportIntoNonEmptyLibrary() throws {
        let result = try XiaoqingImporter().importCSV(fixture)
        let container = try makeContainer()
        let service = LibraryService()

        try service.importResult(result, confirmations: [], into: container)
        #expect(throws: ImportError.libraryNotEmpty) {
            try service.importResult(result, confirmations: [], into: container)
        }
    }

    @Test func refusesToImportWhenRowsFailed() throws {
        let broken = """
        收支类型,账单类型,金额,手续费,不计收支,不计预算,分类,子分类,记账日期,备注信息,标签,报销状态,退款状态,退款金额,账本名称,账户名称,转入账户名称,借款账户名称
        支出,普通收支,abc,,否,否,餐饮,,2026-3-1 12:00,,,否,否,,,储蓄卡,,
        """
        let result = try XiaoqingImporter().importCSV(broken)
        let container = try makeContainer()

        #expect(throws: ImportError.rowsFailedToImport(count: 1)) {
            try LibraryService().importResult(result, confirmations: [], into: container)
        }
    }

    @Test func persistsCategoriesWithSubcategories() throws {
        let result = try XiaoqingImporter().importCSV(fixture)
        let container = try makeContainer()
        try LibraryService().importResult(result, confirmations: [], into: container)

        let context = ModelContext(container)
        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        #expect(categories.count == 3)
        let dining = categories.first { $0.name == "餐饮" }
        #expect(dining?.subcategories.map(\.name) == ["三餐"])
        let income = categories.first { $0.name == "职业收入" }
        #expect(income?.flow == CategoryFlow.income.rawValue)    }
}
