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
    return try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: configuration
    )
}

private func importedTransactions() throws -> [LedgerTransaction] {
    try XiaoqingImporter().importCSV(fixture).transactions
}

private var beijingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = XiaoqingImporter.exportTimeZone
    return calendar
}

@Suite struct BudgetServiceTests {
    private var calendar: Calendar { beijingCalendar }

    @Test func totalAndCategoryBudgetsTrackMonthlySpending() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = BudgetService()
        let transactions = try importedTransactions()

        // 3 月支出：19.50+19.50+60−50 退款 −2.50 手续费 = 46.50；餐饮 = 39.00。
        try service.setBudget(amount: 4_000, into: context)
        try service.setBudget(category: "餐饮", amount: 3_000, into: context)
        var statuses = try service.statuses(for: 2026, month: 3, transactions: transactions, calendar: calendar, into: context)

        #expect(statuses.count == 2)
        let total = statuses.first { $0.isTotal }
        #expect(total?.budget == 4_000)
        #expect(total?.spent == 4_650)
        #expect(total?.isOver == true)

        let dining = statuses.first { $0.category == "餐饮" }
        #expect(dining?.budget == 3_000)
        #expect(dining?.spent == 3_900)
        #expect(dining?.isOver == true)

        // 2 月没有支出：不超支。
        statuses = try service.statuses(for: 2026, month: 2, transactions: transactions, calendar: calendar, into: context)
        #expect(statuses.first { $0.isTotal }?.spent == 0)
        #expect(statuses.first { $0.isTotal }?.isOver == false)
    }

    @Test func updatingAndRemovingBudgets() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let service = BudgetService()

        try service.setBudget(category: "餐饮", amount: 1_000, into: context)
        try service.setBudget(category: "餐饮", amount: 2_500, into: context)
        #expect(try service.allBudgets(into: context).count == 1)
        #expect(try service.allBudgets(into: context).first?.amount == 2_500)

        try service.removeBudget(category: "餐饮", into: context)
        #expect(try service.allBudgets(into: context).isEmpty)
        // 删不存在的预算不报错。
        try service.removeBudget(category: "餐饮", into: context)
    }
}

@Suite struct CategoryStatsTests {
    private var calendar: Calendar { beijingCalendar }

    @Test func expenseBreakdownMatchesMonthlyExpense() throws {
        let transactions = try importedTransactions()
        let byCategory = CategoryStats.expenseByCategory(transactions, calendar: calendar, year: 2026, month: 3)
        #expect(byCategory.map(\.name) == ["餐饮", "购物"])
        // 餐饮 19.50×2；购物 60 − 50 退款（手续费只在转账上）。
        #expect(byCategory[0].amount == 3_900)
        #expect(byCategory[1].amount == 1_000)

        let bySub = CategoryStats.expenseBySubcategory(transactions, calendar: calendar, year: 2026, month: 3)
        // 购物的退款账单有子分类「数码」：60−50=10。
        #expect(bySub.map(\.name) == ["三餐", "数码"])
        #expect(bySub[0].amount == 3_900)
        #expect(bySub[1].amount == 1_000)

        // 分类合计与 LedgerStats 的月支出对上（46.50 = 39.00 + 10.00 − 2.50 手续费）。
        let monthly = LedgerStats.monthly(transactions, calendar: calendar).first { $0.month == 3 }
        #expect(monthly?.expense == byCategory.reduce(0) { $0 + $1.amount } - 250)
    }

    @Test func dailyExpenseForCalendarHeatmap() throws {
        let transactions = try importedTransactions()
        let byDay = CategoryStats.expenseByDay(transactions, calendar: calendar, year: 2026, month: 3)
        // 3-1 两笔餐饮 39.00；3-2 购物 10.00（60−50 退款）。
        #expect(byDay[1] == 3_900)
        #expect(byDay[2] == 1_000)
        #expect(byDay[5] == nil)  // 还款不计入支出
    }
}
