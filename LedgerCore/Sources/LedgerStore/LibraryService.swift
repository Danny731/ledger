import Foundation
import LedgerCore
import SwiftData

public enum ImportError: Error, Equatable {
    /// 库里已有数据。导入只支持空库（M1 的既定决定）。
    case libraryNotEmpty
    /// 导入器报告了无法跳过的行。
    case rowsFailedToImport(count: Int)
    /// 有账户在解析时缺失（名称对不上），写入无法继续。
    case missingAccounts([String])
}

/// 把一份导入结果写入空库；并负责从库中读回账单供重放和统计。
public struct LibraryService: Sendable {
    public init() {}

    public func importResult(_ result: ImportResult, confirmations: [AccountConfirmation], into container: ModelContainer) throws {
        let context = ModelContext(container)
        try importResult(result, confirmations: confirmations, into: context)
        try context.save()
    }

    public func importResult(_ result: ImportResult, confirmations: [AccountConfirmation], into context: ModelContext) throws {
        guard try Self.isEmpty(in: context) else {
            throw ImportError.libraryNotEmpty
        }
        let errors = result.issues.filter { $0.severity == .error }
        guard errors.isEmpty else {
            throw ImportError.rowsFailedToImport(count: errors.count)
        }

        let confirmed = Dictionary(confirmations.map { ($0.name, $0) }) { first, _ in first }
        var accounts: [String: Account] = [:]
        for (index, imported) in result.accounts.enumerated() {
            let confirmation = confirmed[imported.name]
            let account = Account(
                name: imported.name,
                isLiability: confirmation?.isLiability ?? imported.isLiability,
                excludedFromNetWorth: confirmation?.excludedFromNetWorth ?? imported.excludedFromNetWorth,
                sortOrder: index
            )
            context.insert(account)
            accounts[imported.name] = account
        }

        let missing = result.transactions
            .flatMap { [$0.account, $0.toAccount] }
            .compactMap { $0 }
            .filter { accounts[$0] == nil }
        guard missing.isEmpty else { throw ImportError.missingAccounts(Array(Set(missing)).sorted()) }

        var categories: [CategoryKey: Category] = [:]
        for (index, imported) in result.categories.enumerated() {
            let category = Category(flow: imported.flow, name: imported.name, sortOrder: index)
            context.insert(category)
            categories[CategoryKey(flow: imported.flow, name: imported.name)] = category
            for (subIndex, subName) in imported.subcategories.enumerated() {
                let subcategory = Subcategory(name: subName, sortOrder: subIndex)
                subcategory.category = category
                context.insert(subcategory)
            }
        }

        for transaction in result.transactions {
            let model = Transaction(
                id: transaction.id, kind: transaction.kind, amount: transaction.amount, fee: transaction.fee,
                date: transaction.date, sequence: transaction.sequence,
                category: transaction.category, subcategory: transaction.subcategory,
                note: transaction.note, tags: transaction.tags,
                account: accounts[transaction.account ?? ""],
                toAccount: accounts[transaction.toAccount ?? ""],
                excludedFromStats: transaction.excludedFromStats, excludedFromBudget: transaction.excludedFromBudget,
                reimbursable: transaction.reimbursable, refundedAmount: transaction.refundedAmount, book: transaction.book
            )
            context.insert(model)
        }
    }

    /// 导入/恢复只接受真正的空库，不能仅凭没有账单来判断。
    static func isEmpty(in context: ModelContext) throws -> Bool {
        try context.fetchCount(FetchDescriptor<Transaction>()) == 0
            && context.fetchCount(FetchDescriptor<Account>()) == 0
            && context.fetchCount(FetchDescriptor<Category>()) == 0
            && context.fetchCount(FetchDescriptor<Subcategory>()) == 0
            && context.fetchCount(FetchDescriptor<Budget>()) == 0
            && context.fetchCount(FetchDescriptor<RecurringRule>()) == 0
            && context.fetchCount(FetchDescriptor<ShoppingItem>()) == 0
            && context.fetchCount(FetchDescriptor<ReimbursementClaim>()) == 0
            && context.fetchCount(FetchDescriptor<PendingOrder>()) == 0
    }

    private struct CategoryKey: Hashable {
        var flow: CategoryFlow
        var name: String
    }
}

/// 用户在导入界面上对每个账户的确认（类型、是否计入净资产）。
public struct AccountConfirmation: Sendable, Equatable {
    public var name: String
    public var isLiability: Bool
    public var excludedFromNetWorth: Bool

    public init(name: String, isLiability: Bool, excludedFromNetWorth: Bool) {
        self.name = name
        self.isLiability = isLiability
        self.excludedFromNetWorth = excludedFromNetWorth
    }
}

public extension LibraryService {
    /// 读回全部账单，按时间排序（早的在前），供重放和统计。
    func loadTransactions(from container: ModelContainer) throws -> [LedgerTransaction] {
        let context = ModelContext(container)
        return try loadTransactions(from: context)
    }

    func loadTransactions(from context: ModelContext) throws -> [LedgerTransaction] {
        let descriptor = FetchDescriptor<Transaction>(
            sortBy: [SortDescriptor(\.date, order: .forward), SortDescriptor(\.sequence, order: .forward)]
        )
        return try context.fetch(descriptor).map { $0.toValue() }
    }

    func loadAccountStates(from context: ModelContext) throws -> [AccountState] {
        try context.fetch(FetchDescriptor<Account>(sortBy: [SortDescriptor(\.sortOrder)])).map { account in
            AccountState(
                name: account.name, isLiability: account.isLiability,
                excludedFromNetWorth: account.excludedFromNetWorth, isInactive: account.isInactive, bankName: account.bankName,
                creditStatement: account.creditStatement, creditStatementDay: account.creditStatementDay
            )
        }
    }
}

public struct AccountState: Sendable, Equatable {
    public var name: String
    public var isLiability: Bool
    public var excludedFromNetWorth: Bool
    public var isInactive: Bool
    public var bankName: String?
    public var creditStatement: CreditCardStatement?
    public var creditStatementDay: Int?

    public init(name: String, isLiability: Bool, excludedFromNetWorth: Bool, isInactive: Bool = false,
                bankName: String? = nil, creditStatement: CreditCardStatement? = nil, creditStatementDay: Int? = nil) {
        self.name = name
        self.isLiability = isLiability
        self.excludedFromNetWorth = excludedFromNetWorth
        self.isInactive = isInactive
        self.bankName = bankName
        self.creditStatement = creditStatement
        self.creditStatementDay = creditStatementDay
    }
}
