import Foundation
import LedgerCore
import SwiftData

/// 预算设置。设一次每月沿用（第 4 节规则），因此不绑年月；结余不结转。
/// 总预算和分类预算分开存：总预算的 category 为空串。
@Model
public final class Budget {
    /// "" 表示总预算；否则为支出分类名。
    public var category: String = ""
    public var amount: Cents = 0
    public var updatedAt: Date = Date.now

    public init(category: String, amount: Cents) {
        self.category = category
        self.amount = amount
        self.updatedAt = Date.now
    }
}

/// 预算读写 + 当月用量的对照。
public struct BudgetService: Sendable {
    public init() {}

    public struct Status: Sendable, Equatable, Identifiable {
        public var id: String { category }
        /// "" 表示总预算。
        public var category: String
        public var budget: Cents
        /// 本月已支出（口径与 LedgerStats.expense / CategoryStats 一致）。
        public var spent: Cents
        public var isTotal: Bool { category.isEmpty }
        public var isOver: Bool { spent > budget && budget > 0 }
        /// 用掉的比例；无预算时为 nil。
        public var progress: Double? {
            guard budget > 0 else { return nil }
            return Double(spent) / Double(budget)
        }
    }

    // MARK: - 读写

    public func setBudget(category: String = "", amount: Cents, into context: ModelContext) throws {
        guard amount >= 0 else { return }
        if let existing = try fetch(category: category, into: context) {
            existing.amount = amount
            existing.updatedAt = Date.now
        } else {
            context.insert(Budget(category: category, amount: amount))
        }
        try context.save()
    }

    public func removeBudget(category: String = "", into context: ModelContext) throws {
        guard let existing = try fetch(category: category, into: context) else { return }
        context.delete(existing)
        try context.save()
    }

    /// 全部预算（总预算在前，分类预算按支出从大到小）。
    public func allBudgets(into context: ModelContext) throws -> [Budget] {
        try context.fetch(FetchDescriptor<Budget>(sortBy: [SortDescriptor(\.category)]))
    }

    // MARK: - 当月对照

    /// 总预算 + 各分类预算的当月用量。「不计预算」的账单不占预算（但照常进收支统计）。
    public func statuses(
        for year: Int, month: Int, transactions: [LedgerTransaction], calendar: Calendar, asOf now: Date = .now, into context: ModelContext
    ) throws -> [Status] {
        let budgets = try allBudgets(into: context)
        // 总预算和分类预算都排除「不计预算」；收支报表仍使用完整账单。
        let budgetable = LedgerTransaction.effectiveOnly(transactions, asOf: now).filter { !$0.excludedFromBudget }
        let summary = LedgerStats.monthly(budgetable, calendar: calendar)
            .first { $0.year == year && $0.month == month }
        let monthExpense = summary?.expense ?? 0
        let byCategory = Dictionary(
            uniqueKeysWithValues: CategoryStats.expenseByCategory(budgetable, calendar: calendar, year: year, month: month).map { ($0.name, $0.amount) }
        )

        var statuses = budgets.map { budget -> Status in
            if budget.category.isEmpty {
                return Status(category: "", budget: budget.amount, spent: monthExpense)
            }
            return Status(category: budget.category, budget: budget.amount, spent: byCategory[budget.category] ?? 0)
        }
        statuses.sort { lhs, rhs in
            if lhs.isTotal != rhs.isTotal { return lhs.isTotal }
            return lhs.spent > rhs.spent
        }
        return statuses
    }

    private func fetch(category: String, into context: ModelContext) throws -> Budget? {
        var descriptor = FetchDescriptor<Budget>(predicate: #Predicate { $0.category == category })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
