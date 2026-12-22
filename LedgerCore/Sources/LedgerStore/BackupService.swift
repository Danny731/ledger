import Foundation
import LedgerCore
import SwiftData

/// 备份/恢复服务。导出全部数据；恢复到空库，或原子替换现有库。
public struct BackupService: Sendable {
    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { self.saveChanges = { try $0.save() } }

    /// 持久化边界可替换，回归测试据此模拟保存失败。
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) {
        self.saveChanges = saveChanges
    }

    public enum BackupError: Error, Equatable, LocalizedError {
        case libraryNotEmpty
        case emptyBackup
        case invalidBackup(String)

        public var errorDescription: String? {
            switch self {
            case .libraryNotEmpty: return "库里已有数据，不能直接恢复。"
            case .emptyBackup: return "备份没有任何数据，未进行恢复。"
            case .invalidBackup(let reason): return "备份内容无效：\(reason)"
            }
        }
    }

    // MARK: - 备份

    public func exportDocument(from context: ModelContext) throws -> BackupDocument {
        let accounts = try context.fetch(FetchDescriptor<Account>(sortBy: [SortDescriptor(\.sortOrder)]))
        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        let transactions = try context.fetch(
            FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.date), SortDescriptor(\.sequence)])
        )
        let budgets = try context.fetch(FetchDescriptor<Budget>(sortBy: [SortDescriptor(\.category)]))
        let rules = try context.fetch(FetchDescriptor<RecurringRule>())
        let shoppingItems = try context.fetch(FetchDescriptor<ShoppingItem>(sortBy: [SortDescriptor(\.createdAt)]))
        let claims = try context.fetch(FetchDescriptor<ReimbursementClaim>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.id)]))
        let pendingOrders = try context.fetch(FetchDescriptor<PendingOrder>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.id)]))

        // SwiftData 模型对象没有稳定的公开 id，导出时按 fetch 顺序分配序号 id；
        // 它只需要在单次备份内一致（用于账单→账户的引用）。
        var accountIDs: [ObjectIdentifier: String] = [:]
        var backupAccounts: [BackupAccount] = []
        for (index, account) in accounts.enumerated() {
            let id = "acct-\(index)"
            accountIDs[ObjectIdentifier(account)] = id
            backupAccounts.append(
                BackupAccount(
                    id: id, name: account.name, isLiability: account.isLiability,
                    excludedFromNetWorth: account.excludedFromNetWorth, isInactive: account.isInactive,
                    sortOrder: account.sortOrder, createdAt: account.createdAt.truncatedToMilliseconds, bankName: account.bankName,
                    creditStatement: account.creditStatement, creditStatementDay: account.creditStatementDay
                )
            )
        }
        let backupCategories = categories.enumerated().map { index, category in
            BackupCategory(
                id: "cat-\(index)",
                flow: CategoryFlow(rawValue: category.flow) ?? .expense,
                name: category.name, sortOrder: category.sortOrder,
                subcategories: category.subcategories.sorted { $0.sortOrder < $1.sortOrder }.enumerated().map { subIndex, sub in
                    BackupSubcategory(id: "cat-\(index)-sub-\(subIndex)", name: sub.name, sortOrder: sub.sortOrder, symbolName: sub.symbolName)
                }, expensePresetsInstalled: category.expensePresetsInstalled
            )
        }
        let backupTransactions = transactions.map { transaction in
            BackupTransaction(
                id: transaction.id, kind: transaction.transactionKind, amount: transaction.amount, fee: transaction.fee,
                date: transaction.date, sequence: transaction.sequence,
                effectiveDate: transaction.effectiveDate > transaction.date ? transaction.effectiveDate : nil,
                category: transaction.category.isEmpty ? nil : transaction.category,
                subcategory: transaction.subcategory.isEmpty ? nil : transaction.subcategory,
                note: transaction.note, tags: transaction.tags,
                accountID: transaction.account.flatMap { accountIDs[ObjectIdentifier($0)] } ?? "",
                toAccountID: transaction.toAccount.flatMap { accountIDs[ObjectIdentifier($0)] } ?? "",
                excludedFromStats: transaction.excludedFromStats, excludedFromBudget: transaction.excludedFromBudget,
                reimbursable: transaction.reimbursable,
                refundedAmount: transaction.refundedAmount < 0 ? nil : transaction.refundedAmount,
                book: transaction.book.isEmpty ? nil : transaction.book,
                reimbursementClaimID: transaction.reimbursementClaimID.isEmpty ? nil : transaction.reimbursementClaimID,
                loanSourceID: transaction.loanSourceID.isEmpty ? nil : transaction.loanSourceID,
                loanRecoveryWasIncome: transaction.loanRecoveryWasIncome ? true : nil,
                installmentPurchaseID: transaction.installmentPurchaseID.isEmpty ? nil : transaction.installmentPurchaseID,
                foreignExpense: transaction.foreignExpense, installmentPaymentID: transaction.installmentPaymentID,
                installmentBilledDate: transaction.installmentBilledDate?.truncatedToMilliseconds,
                advanceAmount: transaction.advanceAmount, advanceWaived: transaction.advanceWaived,
                advanceSourceID: transaction.advanceSourceID, advanceWasIncome: transaction.advanceWasIncome,
                pendingOrderID: transaction.pendingOrderID, pendingOrderWasExpense: transaction.pendingOrderWasExpense,
                cardPostingDate: transaction.cardPostingDate?.truncatedToMilliseconds
            )
        }
        return BackupDocument(
            createdAt: Date.now.truncatedToMilliseconds,
            accounts: backupAccounts, categories: backupCategories, transactions: backupTransactions,
            budgets: budgets.map { BackupBudget(category: $0.category, amount: $0.amount) },
            recurringRules: rules.map { rule in
                BackupRule(
                    kind: rule.kind, amount: rule.amount, fee: rule.fee,
                    category: rule.category, subcategory: rule.subcategory, note: rule.note,
                    account: rule.account, toAccount: rule.toAccount, recurrence: rule.recurrence,
                    startDate: rule.startDate.truncatedToMilliseconds,
                    lastGeneratedDate: rule.lastGeneratedDate.truncatedToMilliseconds,
                    isPaused: rule.isPaused
                )
            },
            shoppingItems: shoppingItems.map {
                BackupShoppingItem(
                    name: $0.name, estimatedAmount: $0.estimatedAmount, note: $0.note,
                    createdAt: $0.createdAt.truncatedToMilliseconds, isDone: $0.isDone
                )
            },
            reimbursementClaims: claims.map {
                BackupReimbursementClaim(id: $0.id, title: $0.title, createdAt: $0.createdAt.truncatedToMilliseconds,
                                         closedAt: $0.closedAt?.truncatedToMilliseconds)
            },
            pendingOrders: pendingOrders.map {
                BackupPendingOrder(
                    id: $0.id, title: $0.title, totalAmount: $0.totalAmount,
                    expectedDate: $0.expectedDate?.truncatedToMilliseconds,
                    category: $0.category, subcategory: $0.subcategory, account: $0.account, note: $0.note,
                    createdAt: $0.createdAt.truncatedToMilliseconds,
                    closedAt: $0.closedAt?.truncatedToMilliseconds,
                    cancelledAt: $0.cancelledAt?.truncatedToMilliseconds
                )
            }
        )
    }

    // MARK: - 恢复

    /// 恢复到空库。库非空时抛错；需要替换时使用 replaceLibrary。
    public func restore(_ document: BackupDocument, into context: ModelContext) throws {
        try validate(document)
        guard try LibraryService.isEmpty(in: context) else {
            throw BackupError.libraryNotEmpty
        }
        try performWrite(in: context) { insert(document, into: context) }
    }

    /// 先校验，再在一次保存中替换全部数据；失败则恢复替换前的状态。
    public func replaceLibrary(with document: BackupDocument, in context: ModelContext) throws {
        try validate(document)
        try performWrite(in: context) {
            try deleteStoredData(in: context)
            insert(document, into: context)
        }
    }

    private func validate(_ document: BackupDocument) throws {
        guard !document.accounts.isEmpty || !document.transactions.isEmpty || !document.categories.isEmpty
                || !document.budgets.isEmpty || !document.recurringRules.isEmpty || !document.shoppingItems.isEmpty
                || !document.reimbursementClaims.isEmpty || !document.pendingOrders.isEmpty else {
            throw BackupError.emptyBackup
        }
        let accountIDs = Set(document.accounts.map(\.id))
        guard accountIDs.count == document.accounts.count,
              Set(document.accounts.map(\.name)).count == document.accounts.count,
              !document.accounts.contains(where: { $0.id.isEmpty || $0.name.isEmpty }) else {
            throw BackupError.invalidBackup("账户 ID 或名称为空或重复")
        }
        guard !document.accounts.contains(where: { ($0.creditStatement?.amount ?? 0) < 0 }) else {
            throw BackupError.invalidBackup("信用卡账单金额无效")
        }
        guard document.accounts.compactMap(\.creditStatementDay).allSatisfy({ (1...31).contains($0) }) else {
            throw BackupError.invalidBackup("每月账单日无效")
        }
        guard Set(document.transactions.map(\.id)).count == document.transactions.count else {
            throw BackupError.invalidBackup("账单 ID 重复")
        }
        for transaction in document.transactions {
            if let expense = transaction.foreignExpense,
               !expense.isValid || transaction.kind != TransactionKind.expense.rawValue {
                throw BackupError.invalidBackup("外币消费信息无效")
            }
            guard TransactionKind(rawValue: transaction.kind) != nil,
                  [transaction.accountID, transaction.toAccountID].allSatisfy({ $0.isEmpty || accountIDs.contains($0) }) else {
                throw BackupError.invalidBackup("账单类型或账户引用无效")
            }
        }
        try validateReimbursements(document)
        try validatePendingOrders(document)
        try validateLoanRecoveries(document.transactions)
        try validateAdvances(document.transactions)
        let purchases = Dictionary(uniqueKeysWithValues: document.transactions.filter { $0.kind == TransactionKind.expense.rawValue }.map { ($0.id, $0) })
        let byID = Dictionary(uniqueKeysWithValues: document.transactions.map { ($0.id, $0) })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        let installmentIDs = Set(document.transactions.compactMap(\.installmentPurchaseID))
        var assigned: [String: Cents] = [:]
        for bill in document.transactions {
            if let posting = bill.cardPostingDate {
                // 账户类型、账单日可以事后修改，恢复时仅校验这笔账单自身的归属信息。
                let firstDay = calendar.startOfDay(for: max(bill.date, bill.effectiveDate ?? bill.date))
                guard bill.kind == TransactionKind.expense.rawValue || bill.kind == TransactionKind.refund.rawValue,
                      !bill.accountID.isEmpty, !installmentIDs.contains(bill.id), posting >= firstDay else {
                    throw BackupError.invalidBackup("信用卡账单计入日期或关联账单无效")
                }
            }
            guard let purchaseID = bill.installmentPurchaseID else {
                if bill.installmentPaymentID != nil || bill.installmentBilledDate != nil {
                    throw BackupError.invalidBackup("分期还款关联无效")
                }
                continue
            }
            guard bill.kind == TransactionKind.repayment.rawValue, let purchase = purchases[purchaseID],
                  !purchase.accountID.isEmpty, bill.toAccountID == purchase.accountID,
                  bill.accountID != bill.toAccountID,
                  bill.amount >= 0, bill.date >= purchase.date else {
                throw BackupError.invalidBackup("分期排期与原支出的关联无效")
            }
            if let billedDate = bill.installmentBilledDate {
                guard bill.accountID.isEmpty,
                      calendar.startOfDay(for: billedDate) >= calendar.startOfDay(for: purchase.date) else {
                    throw BackupError.invalidBackup("分期计入账单日期无效")
                }
            }
            if let id = bill.installmentPaymentID {
                guard let payment = byID[id], payment.kind == TransactionKind.repayment.rawValue,
                      bill.accountID.isEmpty, payment.installmentPurchaseID == nil,
                      !payment.accountID.isEmpty, payment.accountID != payment.toAccountID,
                      payment.toAccountID == bill.toAccountID, payment.date >= purchase.date else {
                    throw BackupError.invalidBackup("分期还款关联无效")
                }
                let (cost, costOverflow) = bill.amount.addingReportingOverflow(bill.fee)
                let (total, totalOverflow) = assigned[id, default: 0].addingReportingOverflow(cost)
                guard !costOverflow, !totalOverflow, cost >= 0, total <= payment.amount else {
                    throw BackupError.invalidBackup("信用卡还款不足以覆盖关联分期")
                }
                assigned[id] = total
            }
        }
    }

    private func validateAdvances(_ bills: [BackupTransaction]) throws {
        let invalid = BackupError.invalidBackup("垫付金额或收回记录无效")
        var remaining: [String: Cents] = [:]
        let byID = Dictionary(uniqueKeysWithValues: bills.map { ($0.id, $0) })
        for bill in bills {
            if let amount = bill.advanceAmount {
                let (paid, overflow) = bill.amount.addingReportingOverflow(bill.fee)
                let refunded = max(0, bill.refundedAmount)
                let waived = bill.advanceWaived ?? 0
                guard bill.kind == TransactionKind.expense.rawValue, !bill.id.isEmpty,
                      !bill.accountID.isEmpty, !bill.reimbursable, bill.reimbursementClaimID == nil,
                      !overflow, paid > refunded, amount > 0, amount <= paid - refunded,
                      waived >= 0, waived <= amount else { throw invalid }
                remaining[bill.id] = amount - waived
            } else if bill.advanceWaived != nil { throw invalid }
        }
        for bill in bills {
            guard bill.kind == TransactionKind.advanceRecovery.rawValue else {
                guard bill.advanceSourceID == nil, bill.advanceWasIncome == nil else { throw invalid }
                continue
            }
            guard let id = bill.advanceSourceID, let original = byID[id], let limit = remaining[id],
                  !bill.accountID.isEmpty, bill.toAccountID.isEmpty, bill.amount > 0, bill.amount <= limit,
                  AdvanceLedger.validDay(bill.date, from: original.date),
                  AdvanceLedger.validDay(bill.effectiveDate ?? bill.date, from: original.effectiveDate ?? original.date)
            else { throw invalid }
            remaining[id] = limit - bill.amount
        }
    }

    private func validateLoanRecoveries(_ transactions: [BackupTransaction]) throws {
        let loans = Dictionary(uniqueKeysWithValues: transactions.filter { $0.kind == TransactionKind.lend.rawValue }.map { ($0.id, $0) })
        let invalid = BackupError.invalidBackup("借出与本金收回的关联无效")
        var recovered: [String: Cents] = [:]
        for bill in transactions {
            guard bill.kind == TransactionKind.loanRecovery.rawValue else {
                guard bill.loanSourceID == nil, bill.loanRecoveryWasIncome != true else { throw invalid }
                continue
            }
            guard let id = bill.loanSourceID, let loan = loans[id], bill.reimbursementClaimID == nil,
                  bill.amount > 0, !bill.accountID.isEmpty, bill.toAccountID.isEmpty, bill.date >= loan.date,
                  (bill.effectiveDate ?? bill.date) >= (loan.effectiveDate ?? loan.date) else { throw invalid }
            let (total, overflow) = recovered[id, default: 0].addingReportingOverflow(bill.amount)
            guard !overflow, total <= loan.amount else { throw invalid }
            recovered[id] = total
        }
    }

    private func validateReimbursements(_ document: BackupDocument) throws {
        let claims = document.reimbursementClaims
        let ids = Set(claims.map(\.id))
        let invalid = BackupError.invalidBackup("报销单或关联账单无效")
        guard ids.count == claims.count, claims.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }) else { throw invalid }
        var limits: [String: Cents] = [:]
        var receipts: [String: Cents] = [:]
        for bill in document.transactions {
            guard let id = bill.reimbursementClaimID else {
                if bill.kind == TransactionKind.reimbursement.rawValue { throw invalid }
                continue
            }
            guard ids.contains(id), bill.amount >= 0 else { throw invalid }
            switch TransactionKind(rawValue: bill.kind) {
            case .expense:
                let (paid, overflow) = bill.amount.addingReportingOverflow(bill.fee)
                let (net, refundOverflow) = paid.subtractingReportingOverflow(max(0, bill.refundedAmount))
                let (total, sumOverflow) = limits[id, default: 0].addingReportingOverflow(net)
                guard !overflow, !refundOverflow, !sumOverflow, net >= 0 else { throw invalid }
                limits[id] = total
            case .reimbursement:
                let (total, overflow) = receipts[id, default: 0].addingReportingOverflow(bill.amount)
                guard !overflow, bill.amount > 0, bill.fee == 0, !bill.accountID.isEmpty, bill.toAccountID.isEmpty,
                      bill.effectiveDate.map({ $0 == bill.date }) ?? true else { throw invalid }
                receipts[id] = total
            default:
                throw invalid
            }
        }
        guard ids.allSatisfy({ id in limits[id] != nil && receipts[id, default: 0] <= limits[id, default: 0] }) else { throw invalid }
    }

    private func validatePendingOrders(_ document: BackupDocument) throws {
        let orders = document.pendingOrders
        let invalid = BackupError.invalidBackup("待付订单或关联付款无效")
        guard Set(orders.map(\.id)).count == orders.count,
              orders.allSatisfy({
                  !$0.id.isEmpty
                      && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && $0.totalAmount > 0
                      && !($0.closedAt != nil && $0.cancelledAt != nil)
              }) else {
            throw invalid
        }
        let ordersByID = Dictionary(uniqueKeysWithValues: orders.map { ($0.id, $0) })
        for bill in document.transactions {
            guard let orderID = bill.pendingOrderID else {
                guard bill.pendingOrderWasExpense == nil else { throw invalid }
                continue
            }
            guard let order = ordersByID[orderID],
                  order.cancelledAt == nil,
                  bill.kind == TransactionKind.expense.rawValue,
                  !bill.accountID.isEmpty else {
                throw invalid
            }
        }
    }

    private func insert(_ document: BackupDocument, into context: ModelContext) {
        for claim in document.reimbursementClaims {
            context.insert(ReimbursementClaim(id: claim.id, title: claim.title, createdAt: claim.createdAt, closedAt: claim.closedAt))
        }
        for order in document.pendingOrders {
            context.insert(PendingOrder(
                id: order.id, title: order.title, totalAmount: order.totalAmount, expectedDate: order.expectedDate,
                category: order.category, subcategory: order.subcategory, account: order.account, note: order.note,
                createdAt: order.createdAt, closedAt: order.closedAt, cancelledAt: order.cancelledAt
            ))
        }
        for backup in document.shoppingItems {
            let item = ShoppingItem(name: backup.name, estimatedAmount: backup.estimatedAmount, note: backup.note)
            item.createdAt = backup.createdAt
            item.isDone = backup.isDone
            context.insert(item)
        }

        var accountsByID: [String: Account] = [:]
        for backup in document.accounts {
            let account = Account(
                name: backup.name, isLiability: backup.isLiability,
                excludedFromNetWorth: backup.excludedFromNetWorth, sortOrder: backup.sortOrder
            )
            account.isInactive = backup.isInactive
            account.bankName = backup.bankName
            account.creditStatement = backup.creditStatement
            account.creditStatementDay = backup.creditStatementDay
            account.createdAt = backup.createdAt
            context.insert(account)
            accountsByID[backup.id] = account
        }

        for backup in document.categories {
            let category = LedgerStore.Category(
                flow: CategoryFlow(rawValue: backup.flow) ?? .expense, name: backup.name, sortOrder: backup.sortOrder
            )
            category.expensePresetsInstalled = backup.expensePresetsInstalled
            context.insert(category)
            for sub in backup.subcategories {
                let subcategory = Subcategory(name: sub.name, sortOrder: sub.sortOrder)
                subcategory.symbolName = sub.symbolName
                subcategory.category = category
                context.insert(subcategory)
            }
        }

        for backup in document.budgets {
            context.insert(Budget(category: backup.category, amount: backup.amount))
        }

        for backup in document.recurringRules {
            let rule = RecurringRule(
                kind: TransactionKind(rawValue: backup.kind) ?? .expense,
                amount: backup.amount, fee: backup.fee,
                category: backup.category.isEmpty ? nil : backup.category,
                subcategory: backup.subcategory.isEmpty ? nil : backup.subcategory,
                note: backup.note,
                account: backup.account, toAccount: backup.toAccount.isEmpty ? nil : backup.toAccount,
                recurrence: backup.recurrence, startDate: backup.startDate
            )
            rule.lastGeneratedDate = backup.lastGeneratedDate
            rule.isPaused = backup.isPaused
            context.insert(rule)
        }

        for backup in document.transactions {
            let transaction = Transaction(
                id: backup.id,
                kind: TransactionKind(rawValue: backup.kind) ?? .expense,
                amount: backup.amount, fee: backup.fee, date: backup.date, sequence: backup.sequence,
                effectiveDate: backup.effectiveDate,
                category: backup.category.isEmpty ? nil : backup.category,
                subcategory: backup.subcategory.isEmpty ? nil : backup.subcategory,
                note: backup.note, tags: backup.tags,
                account: accountsByID[backup.accountID],
                toAccount: accountsByID[backup.toAccountID],
                excludedFromStats: backup.excludedFromStats, excludedFromBudget: backup.excludedFromBudget,
                reimbursable: backup.reimbursable,
                refundedAmount: backup.refundedAmount < 0 ? nil : backup.refundedAmount,
                book: backup.book.isEmpty ? nil : backup.book
            )
            transaction.reimbursementClaimID = backup.reimbursementClaimID ?? ""
            transaction.loanSourceID = backup.loanSourceID ?? ""
            transaction.loanRecoveryWasIncome = backup.loanRecoveryWasIncome ?? false
            transaction.foreignExpense = backup.foreignExpense
            transaction.installmentPurchaseID = backup.installmentPurchaseID ?? ""
            transaction.installmentPaymentID = backup.installmentPaymentID
            transaction.installmentBilledDate = backup.installmentBilledDate
            transaction.advanceAmount = backup.advanceAmount
            transaction.advanceWaived = backup.advanceWaived
            transaction.advanceSourceID = backup.advanceSourceID
            transaction.advanceWasIncome = backup.advanceWasIncome
            transaction.pendingOrderID = backup.pendingOrderID
            transaction.pendingOrderWasExpense = backup.pendingOrderWasExpense
            transaction.cardPostingDate = backup.cardPostingDate
            context.insert(transaction)
        }
    }

    /// 独立清库入口；恢复替换应调用 replaceLibrary，不能先单独提交清库。
    public func wipeLibrary(in context: ModelContext) throws {
        try performWrite(in: context) { try deleteStoredData(in: context) }
    }

    /// 批量 delete(model:) 和关系的强制反向约束冲突，逐个删。
    private func deleteStoredData(in context: ModelContext) throws {
        for item in try context.fetch(FetchDescriptor<ShoppingItem>()) { context.delete(item) }
        for rule in try context.fetch(FetchDescriptor<RecurringRule>()) { context.delete(rule) }
        for budget in try context.fetch(FetchDescriptor<Budget>()) { context.delete(budget) }
        for transaction in try context.fetch(FetchDescriptor<Transaction>()) { context.delete(transaction) }
        for claim in try context.fetch(FetchDescriptor<ReimbursementClaim>()) { context.delete(claim) }
        for order in try context.fetch(FetchDescriptor<PendingOrder>()) { context.delete(order) }
        for subcategory in try context.fetch(FetchDescriptor<Subcategory>()) { context.delete(subcategory) }
        for category in try context.fetch(FetchDescriptor<LedgerStore.Category>()) { context.delete(category) }
        for account in try context.fetch(FetchDescriptor<Account>()) { context.delete(account) }
    }

    private func performWrite(in context: ModelContext, changes: () throws -> Void) throws {
        // 先保留调用方已有的修改，rollback 只撤销本次替换。
        try context.save()
        let autosaveEnabled = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosaveEnabled }
        do {
            try changes()
            try saveChanges(context)
        } catch {
            context.rollback()
            throw error
        }
    }
}

/// JSON 里的日期精度是毫秒；导出前把带亚毫秒精度的时刻截到毫秒，保证编解码往返相等。
/// 业务日期（账单时间）来自导入文件，是整值，不受影响。
extension Date {
    var truncatedToMilliseconds: Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded() / 1000)
    }
}
