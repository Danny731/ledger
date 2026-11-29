import Foundation
import LedgerCore
import SwiftData

/// M2 的记账写入服务：新记、编辑、删除账单；账户和分类管理。
/// 余额本身不存储——改完账单后由 LedgerReplay 重放得到，规则仍在 LedgerCore。
public struct EditingService: Sendable {
    private let saveInstallmentChanges: @Sendable (ModelContext) throws -> Void
    public init() { saveInstallmentChanges = { try $0.save() } }
    init(saveInstallmentChanges: @escaping @Sendable (ModelContext) throws -> Void) {
        self.saveInstallmentChanges = saveInstallmentChanges
    }

    // MARK: - 账单

    /// 新记一笔。sequence 取全局最大 + 1：它只用来稳定同一时间内的次序，
    /// 跨时间的先后一律按 date 排（回读和重放都按 (date, sequence)）。
    public func addTransaction(_ draft: TransactionDraft, into context: ModelContext) throws -> Transaction {
        guard draft.kind != .reimbursement else { throw ReimbursementService.Problem.linkedBill }
        guard draft.kind != .loanRecovery else { throw LoanService.Problem.linkedBill }
        let transaction = try stageTransaction(draft, into: context)
        try context.save()
        return transaction
    }

    /// 同模块复合操作可先暂存账单，再与清单删除一起保存。
    func stageTransaction(_ draft: TransactionDraft, into context: ModelContext) throws -> Transaction {
        try draft.validateForeignExpense()
        let refundTarget = draft.kind == .refund
            ? try draft.refundTargetID.flatMap { try fetchTransaction(id: $0, into: context) } : nil
        if let target = refundTarget, target.transactionKind == .expense, !target.reimbursementClaimID.isEmpty {
            try ReimbursementService.validateExpenseChange(target, amount: target.amount, fee: target.fee,
                                                           refunded: (target.refunded ?? 0) + draft.amount, in: context)
        }
        let accounts = try fetchAccounts(into: context)
        let categories = try fetchCategories(into: context)

        let sequence = (try context.fetch(FetchDescriptor<Transaction>()).map(\.sequence).max() ?? -1) + 1

        let transaction = Transaction(
            id: UUID().uuidString,
            kind: draft.kind,
            amount: draft.amount,
            fee: draft.fee,
            date: draft.date,
            sequence: sequence,
            category: draft.category,
            subcategory: draft.subcategory,
            note: draft.note,
            tags: draft.tags,
            account: accounts[draft.account ?? ""],
            toAccount: accounts[draft.toAccount ?? ""],
            excludedFromStats: draft.excludedFromStats,
            excludedFromBudget: draft.excludedFromBudget,
            reimbursable: draft.reimbursable,
            refundedAmount: nil,
            book: nil
        )
        transaction.foreignExpense = draft.foreignExpense
        context.insert(transaction)
        if let category = draft.category, let flow = flowFor(draft.kind) {
            ensureCategory(named: category, flow: flow, subcategory: draft.subcategory, categories: categories, into: context)
        }
        // 退款：把退款额挂到被退款的原支出上（冲减口径的依据在这，统计层只认 refundedAmount）。
        if let target = refundTarget, target.transactionKind == .expense {
            target.refunded = (target.refunded ?? 0) + draft.amount
        }
        return transaction
    }

    /// 编辑一笔。账户、金额、分类等全部以 draft 为准。
    public func updateTransaction(_ id: String, with draft: TransactionDraft, asOf now: Date = .now,
                                  into context: ModelContext) throws {
        guard let transaction = try fetchTransaction(id: id, into: context) else { return }
        guard draft.kind != .reimbursement, transaction.transactionKind != .reimbursement else {
            throw ReimbursementService.Problem.linkedBill
        }
        guard draft.kind != .loanRecovery, transaction.transactionKind != .loanRecovery else {
            throw LoanService.Problem.linkedBill
        }
        let linkedPeriods = try periodsLinked(to: id, in: context)
        if !linkedPeriods.isEmpty {
            guard draft.kind == .repayment,
                  draft.toAccount == transaction.toAccount?.name, let payer = draft.account,
                  payer != draft.toAccount, try fetchAccounts(into: context)[payer] != nil,
                  draft.amount >= linkedPeriods.reduce(0, { $0 + $1.toValue().paidAmount }) else {
                throw InstallmentError.linkedPayment
            }
            if draft.date != transaction.date {
                guard draft.date <= now else { throw InstallmentError.invalidLinkedPaymentDate }
                for period in linkedPeriods {
                    guard let purchase = try fetchTransaction(id: period.installmentPurchaseID, into: context),
                          draft.date >= purchase.date else { throw InstallmentError.invalidLinkedPaymentDate }
                }
            }
        }
        if !transaction.installmentPurchaseID.isEmpty {
            guard !transaction.toValue().isInstallmentSchedule else { throw InstallmentError.linkedBill }
            let purchaseID = transaction.installmentPurchaseID
            let purchase = try fetchTransaction(id: purchaseID, into: context)
            let accounts = try fetchAccounts(into: context)
            guard draft.kind == .repayment, draft.amount == transaction.amount, draft.toAccount == transaction.toAccount?.name,
                  let payer = draft.account, accounts[payer] != nil, payer != draft.toAccount,
                  let purchase, draft.date >= purchase.date else { throw InstallmentError.linkedBill }
        } else if transaction.transactionKind == .expense {
            let periods = try installments(purchaseID: id, in: context)
            if !periods.isEmpty {
                guard draft.kind == .expense, draft.amount == transaction.amount,
                      draft.account == transaction.account?.name else { throw InstallmentError.linkedBill }
                if draft.date != transaction.date {
                    for period in periods {
                        guard draft.date <= min(period.date, period.toValue().effectiveDate) else {
                            throw InstallmentError.invalidPurchaseDate
                        }
                        if let paymentID = period.installmentPaymentID {
                            guard let payment = try fetchTransaction(id: paymentID, into: context),
                                  draft.date <= payment.date else { throw InstallmentError.invalidPurchaseDate }
                        }
                    }
                }
            }
        }
        if transaction.transactionKind == .lend {
            let recoveries = try LoanService.linkedBills(to: id, in: context)
            if !recoveries.isEmpty {
                let recovered = recoveries.reduce(0) { $0 + $1.amount }
                guard draft.kind == .lend, draft.amount >= recovered,
                      recoveries.allSatisfy({ $0.date >= draft.date && $0.toValue().effectiveDate >= draft.date }) else {
                    throw LoanService.Problem.linkedBill
                }
            }
        }
        if !transaction.reimbursementClaimID.isEmpty {
            guard draft.kind == .expense, draft.reimbursable, draft.date == transaction.date || draft.date <= now else {
                throw ReimbursementService.Problem.linkedBill
            }
            try ReimbursementService.validateExpenseChange(transaction, amount: draft.amount, fee: draft.fee,
                                                           refunded: transaction.refunded ?? 0, in: context)
        }
        let accounts = try fetchAccounts(into: context)
        let categories = try fetchCategories(into: context)

        try draft.validateForeignExpense()
        transaction.foreignExpense = draft.kind == .expense ? (transaction.foreignExpense ?? draft.foreignExpense) : nil
        transaction.transactionKind = draft.kind
        transaction.amount = draft.amount
        transaction.fee = draft.fee
        // 表单中的日期也是入账日期；仅改备注时保留既有的独立生效日期。
        if transaction.date != draft.date { transaction.effectiveDate = draft.date }
        transaction.date = draft.date
        transaction.category = draft.category ?? ""
        transaction.subcategory = draft.subcategory ?? ""
        transaction.note = draft.note
        transaction.tags = draft.tags
        transaction.account = accounts[draft.account ?? ""]
        transaction.toAccount = accounts[draft.toAccount ?? ""]
        transaction.excludedFromStats = draft.excludedFromStats
        transaction.excludedFromBudget = draft.excludedFromBudget
        transaction.reimbursable = draft.reimbursable

        if let category = draft.category, let flow = flowFor(draft.kind) {
            ensureCategory(named: category, flow: flow, subcategory: draft.subcategory, categories: categories, into: context)
        }
        try context.save()
    }

    /// 删除退款行时无法可靠反查它冲减的原支出（导出文件没有关联字段），
    /// 从原支出上改退款额请走编辑；这里直接删行，资金事实保留在余额里。
    public func deleteTransaction(_ id: String, into context: ModelContext) throws {
        guard let transaction = try fetchTransaction(id: id, into: context) else { return }
        guard transaction.reimbursementClaimID.isEmpty else { throw ReimbursementService.Problem.linkedBill }
        guard transaction.loanSourceID.isEmpty else { throw LoanService.Problem.linkedBill }
        if transaction.transactionKind == .lend, try !LoanService.linkedBills(to: id, in: context).isEmpty {
            throw LoanService.Problem.linkedBill
        }
        let linkedPeriods = try periodsLinked(to: id, in: context)
        let periods = transaction.transactionKind == .expense ? try installments(purchaseID: id, in: context) : []
        do {
            for period in linkedPeriods { period.installmentPaymentID = nil }
            for period in periods {
                if period.toValue().isInstallmentSchedule { context.delete(period) }
                else { period.installmentPurchaseID = "" }
            }
            context.delete(transaction)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    // MARK: - 支付平台账单导入

    /// 导入支付宝/微信账单（追加模式）：按平台交易号去重，已导入过的跳过。
    /// 账户映射：支付方式原文 → 应用账户名；映射表由导入界面确认后传入。
    /// 分类映射：平台的分类文本直接当应用分类名用（导入后可在分类管理里归并）。
    public struct PaymentImportSummary: Sendable, Equatable {
        public var imported: Int
        public var duplicates: Int
        public init(imported: Int, duplicates: Int) {
            self.imported = imported
            self.duplicates = duplicates
        }
    }

    public enum PaymentImportError: Error, Equatable, LocalizedError {
        case invalidAccount(String)

        public var errorDescription: String? {
            switch self {
            case .invalidAccount(let name): return "账户「\(name)」不存在或已停用，请重新选择支付方式对应的账户。"
            }
        }
    }

    @discardableResult
    public func importPaymentBills(
        _ bills: [PaymentBill], paymentMethodToAccount: [String: String], into context: ModelContext
    ) throws -> PaymentImportSummary {
        let accounts = try fetchAccounts(into: context)
        var categories = try fetchCategories(into: context)
        var existingIDs = Set(try context.fetch(FetchDescriptor<Transaction>()).map(\.id))

        // 先校验整批映射，再写入；后面的条目无效时不能留下已插入的半批数据。
        var pending: [(bill: PaymentBill, account: Account)] = []
        var duplicates = 0
        for bill in bills {
            guard existingIDs.insert(bill.id).inserted else {
                duplicates += 1
                continue
            }
            let accountName = paymentMethodToAccount[bill.paymentMethod]
                ?? defaultAccount(for: bill.source)
            guard let account = accounts[accountName], !account.isInactive else {
                throw PaymentImportError.invalidAccount(accountName)
            }
            pending.append((bill, account))
        }
        var sequence = (try context.fetch(FetchDescriptor<Transaction>()).map(\.sequence).max() ?? -1) + 1
        for (bill, account) in pending {
            let note = [bill.counterparty, bill.item].filter { !$0.isEmpty }.joined(separator: " · ")
            let transaction = Transaction(
                id: bill.id,
                kind: bill.kind,
                amount: bill.amount,
                date: bill.date,
                sequence: sequence,
                category: bill.sourceCategory.isEmpty ? nil : bill.sourceCategory,
                note: note,
                account: account
            )
            context.insert(transaction)
            if !bill.sourceCategory.isEmpty {
                let flow: CategoryFlow = bill.kind == .income ? .income : .expense
                let category = ensureCategory(
                    named: bill.sourceCategory, flow: flow,
                    subcategory: nil, categories: categories, into: context
                )
                categories[CategoryKey(flow: flow, name: bill.sourceCategory)] = category
            }
            sequence += 1
        }
        try context.save()
        return PaymentImportSummary(imported: pending.count, duplicates: duplicates)
    }

    /// 支付方式没映射到时，落到平台对应的默认账户（存在「支付宝/微信钱包」账户就用它）。
    private func defaultAccount(for source: PaymentBill.Source) -> String {
        switch source {
        case .alipay: return "支付宝"
        case .wechat: return "微信钱包"
        }
    }

    // MARK: - 分期

    /// 分期参数：实扣制——当天生成 1 笔全额支出（负债账户余额立刻全额减少），
    /// 之后 N 笔排期还款（生效日期到点才进余额重放）。
    public struct Installment {
        public var periodCount: Int
        /// 每期手续费（元内单位「分」，可为 0）。每期还款 = 本金/期数 + 手续费；本金除不尽时首期多退少补。
        public var feePerPeriod: Cents
        /// 兼容显式指定账户的调用。普通分期留空，逐期登记付款账户。
        public var repaymentAccount: String?

        public init(periodCount: Int, feePerPeriod: Cents, repaymentAccount: String? = nil) {
            self.periodCount = periodCount
            self.feePerPeriod = feePerPeriod
            self.repaymentAccount = repaymentAccount
        }
    }

    /// 记一笔分期支出。返回生成的全部账单（1 支出 + N 排期还款）。
    public func addInstallment(_ draft: TransactionDraft, installment: Installment, into context: ModelContext) throws -> [Transaction] {
        precondition(draft.kind == .expense)
        precondition(installment.periodCount >= 1)
        // 分期只对负债账户有意义（信用卡/白条）；资产账户分期没有「额度」语义。
        let accounts = try fetchAccounts(into: context)
        guard let card = draft.account.flatMap({ accounts[$0] }), card.isLiability else {
            throw InstallmentError.notALiabilityAccount(draft.account ?? "")
        }
        let payer = installment.repaymentAccount.flatMap { accounts[$0] }
        if let name = installment.repaymentAccount, payer == nil || name == draft.account {
            throw InstallmentError.invalidRepaymentAccount(name)
        }

        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            var created: [Transaction] = []
            let purchase = try stageTransaction(draft, into: context)
            created.append(purchase)

            let base = draft.amount / installment.periodCount
            let remainder = draft.amount % installment.periodCount
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = XiaoqingImporter.exportTimeZone
            for period in 1...installment.periodCount {
                // 每期还款日：购买月的下一个月开始、同日；除不尽的本金补在首期。
                var components = calendar.dateComponents([.year, .month, .day], from: draft.date)
                components.month = (components.month ?? 1) + period
                components.day = min(components.day ?? 1, 28)  // 避免月末越界
                guard let due = calendar.date(from: components) else { continue }
                let principal = base + (period == 1 ? remainder : 0)
                let maxSequence = (try context.fetch(FetchDescriptor<Transaction>()).map(\.sequence).max() ?? 0) + 1
                let repayment = Transaction(
                    id: UUID().uuidString,
                    kind: .repayment,
                    amount: principal,
                    fee: installment.feePerPeriod,
                    date: due,
                    sequence: maxSequence,
                    effectiveDate: due,
                    note: "第\(period)/\(installment.periodCount)期",
                    account: payer,
                    toAccount: card
                )
                repayment.installmentPurchaseID = purchase.id
                context.insert(repayment)
                created.append(repayment)
            }
            try saveInstallmentChanges(context)
            return created
        } catch { context.rollback(); throw error }

    }

    public func linkInstallmentPayment(_ periodID: String, to paymentID: String,
                                       asOf now: Date, into context: ModelContext) throws {
        guard let period = try fetchTransaction(id: periodID, into: context),
              period.installmentPaymentID == nil else { throw InstallmentError.linkedBill }
        let bills = try LibraryService().loadTransactions(from: context)
        guard InstallmentLedger.paymentCandidates(for: period.toValue(), in: bills, asOf: now)
            .contains(where: { $0.id == paymentID }) else { throw InstallmentError.ineligiblePayment }
        do {
            period.account = nil
            period.installmentPaymentID = paymentID
            try saveInstallmentChanges(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    public func unlinkInstallmentPayment(_ periodID: String, into context: ModelContext) throws {
        guard let period = try fetchTransaction(id: periodID, into: context),
              period.installmentPaymentID != nil else { throw InstallmentError.linkedBill }
        do {
            period.installmentPaymentID = nil
            try saveInstallmentChanges(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    private func periodsLinked(to paymentID: String, in context: ModelContext) throws -> [Transaction] {
        try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.installmentPaymentID == paymentID }))
    }

    public enum InstallmentError: LocalizedError, Equatable {
        case notALiabilityAccount(String)
        case invalidRepaymentAccount(String)
        case ineligiblePayment
        case linkedPayment
        case linkedBill
        case invalidLinkedPaymentDate
        case invalidPurchaseDate

        public var errorDescription: String? {
            switch self {
            case .notALiabilityAccount: "请选择一个负债账户来分期。"
            case .invalidRepaymentAccount: "请选择一个不同的还款来源账户。"
            case .ineligiblePayment: "请选择同一张卡已入账、金额足够的还款。"
            case .linkedPayment: "这笔信用卡还款已关联分期。请保留还入信用卡和足够的还款金额。"
            case .linkedBill: "这笔账单已关联分期计划。请保留原本金及分期账户。"
            case .invalidLinkedPaymentDate: "还款时间须在所关联的分期购买时间当天或之后，且不能晚于现在。"
            case .invalidPurchaseDate: "分期购买时间须在已关联的还款和排期之前或同时。"
            }
        }
    }

    private func installments(purchaseID: String, in context: ModelContext) throws -> [Transaction] {
        try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.installmentPurchaseID == purchaseID }))
    }

    // MARK: - 账户

    /// 新建账户。同名账户已存在时返回它，不重复建。
    public func addAccount(name: String, isLiability: Bool, into context: ModelContext) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let accounts = try fetchAccounts(into: context)
        guard accounts[trimmed] == nil else { return }
        let maxOrder = try context.fetch(FetchDescriptor<Account>()).map(\.sortOrder).max() ?? -1
        context.insert(Account(name: trimmed, isLiability: isLiability, sortOrder: maxOrder + 1))
        try context.save()
    }

    public func renameAccount(_ name: String, to newName: String, into context: ModelContext) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, name != trimmed else { return }
        let accounts = try fetchAccounts(into: context)
        guard accounts[name] != nil, accounts[trimmed] == nil else { return }
        let rules = try context.fetch(FetchDescriptor<RecurringRule>())
        accounts[name]?.name = trimmed
        for rule in rules {
            if rule.account == name { rule.account = trimmed }
            if rule.toAccount == name { rule.toAccount = trimmed }
        }
        try context.save()
    }

    public func setBank(_ bankName: String?, for accountName: String, into context: ModelContext) throws {
        guard let account = try fetchAccounts(into: context)[accountName] else {
            throw ImportError.missingAccounts([accountName])
        }
        account.bankName = bankName
        try context.save()
    }

    public func setCreditStatement(_ statement: CreditCardStatement, for accountName: String,
                                   into context: ModelContext) throws {
        guard statement.amount >= 0 else { throw CreditStatementError.invalidAmount }
        guard let account = try fetchAccounts(into: context)[accountName] else {
            throw ImportError.missingAccounts([accountName])
        }
        account.creditStatement = statement
        try context.save()
    }

    public func setCreditStatementDay(_ day: Int?, for accountName: String, into context: ModelContext) throws {
        if let day, !(1...31).contains(day) { throw CreditStatementError.invalidDay }
        guard let account = try fetchAccounts(into: context)[accountName] else {
            throw ImportError.missingAccounts([accountName])
        }
        account.creditStatementDay = day
        try context.save()
    }

    private enum CreditStatementError: LocalizedError {
        case invalidAmount, invalidDay
        var errorDescription: String? {
            switch self {
            case .invalidAmount: "请输入非负的账单金额。"
            case .invalidDay: "每月账单日须为 1–31 日。"
            }
        }
    }

    public func setAccount(_ name: String, isLiability: Bool? = nil, excludedFromNetWorth: Bool? = nil, inactive: Bool? = nil, into context: ModelContext) throws {
        let accounts = try fetchAccounts(into: context)
        guard let account = accounts[name] else { return }
        if let isLiability { account.isLiability = isLiability }
        if let excludedFromNetWorth { account.excludedFromNetWorth = excludedFromNetWorth }
        if let inactive { account.isInactive = inactive }
        try context.save()
    }

    /// 有账单的账户不能删除，只能停用。
    public func deleteAccountIfEmpty(_ name: String, into context: ModelContext) throws -> Bool {
        let accounts = try fetchAccounts(into: context)
        guard let account = accounts[name] else { return false }
        let hasTransactions = account.outgoingTransactions.isEmpty == false || account.incomingTransactions.isEmpty == false
        guard !hasTransactions else { return false }
        context.delete(account)
        try context.save()
        return true
    }

    public func moveAccount(_ name: String, toOrder index: Int, into context: ModelContext) throws {
        var ordered = try context.fetch(FetchDescriptor<Account>(sortBy: [SortDescriptor(\.sortOrder)]))
        guard let current = ordered.firstIndex(where: { $0.name == name }) else { return }
        let account = ordered.remove(at: current)
        ordered.insert(account, at: max(0, min(index, ordered.count)))
        try saveOrder(ordered, into: context)
    }

    public func setAccountOrder(_ names: [String], into context: ModelContext) throws {
        let accounts = try fetchAccounts(into: context)
        guard names.count == accounts.count, Set(names) == Set(accounts.keys) else {
            throw AccountOrderError()
        }
        try saveOrder(names.compactMap { accounts[$0] }, into: context)
    }

    private struct AccountOrderError: LocalizedError {
        var errorDescription: String? { "账户列表已变化，请重新打开排序页面。" }
    }

    private func saveOrder(_ accounts: [Account], into context: ModelContext) throws {
        for (index, account) in accounts.enumerated() { account.sortOrder = index }
        do { try context.save() }
        catch { context.rollback(); throw error }
    }

    // MARK: - 分类

    /// 新建（或拿到已有的）分类。flow 决定支出还是收入那套。
    public func addCategory(named name: String, flow: CategoryFlow, subcategory: String? = nil, into context: ModelContext) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        var categories = try fetchCategories(into: context)
        let category = ensureCategory(named: trimmed, flow: flow, subcategory: subcategory, categories: categories, into: context)
        _ = category
        categories = try fetchCategories(into: context)
        try context.save()
    }

    /// 删除分类前必须把账单挪去另一个分类；返回挪过去的笔数。
    @discardableResult
    public func deleteCategory(named name: String, flow: CategoryFlow, movingBillsTo target: String = "", into context: ModelContext) throws -> Int {
        let categories = try fetchCategories(into: context)
        let key = CategoryKey(flow: flow, name: name)
        guard let category = categories[key], name != target else { return 0 }
        let matches = try context.fetch(FetchDescriptor<Transaction>()).filter {
            $0.category == name && flowFor($0.transactionKind) == flow
        }
        guard matches.isEmpty || categories[CategoryKey(flow: flow, name: target)] != nil else { return 0 }
        var moved = 0
        for transaction in matches {
            transaction.category = target
            transaction.subcategory = ""
            moved += 1
        }
        for subcategory in category.subcategories { context.delete(subcategory) }
        context.delete(category)
        try context.save()
        return moved
    }

    public func deleteSubcategory(named name: String, in parent: String, flow: CategoryFlow, into context: ModelContext) throws {
        let categories = try fetchCategories(into: context)
        guard let category = categories[CategoryKey(flow: flow, name: parent)] else { return }
        guard let subcategory = category.subcategories.first(where: { $0.name == name }) else { return }
        for transaction in try context.fetch(FetchDescriptor<Transaction>())
        where transaction.category == parent && transaction.subcategory == name
            && flowFor(transaction.transactionKind) == flow {
            transaction.subcategory = ""
        }
        context.delete(subcategory)
        try context.save()
    }

    // MARK: - 私有

    private func fetchTransaction(id: String, into context: ModelContext) throws -> Transaction? {
        var descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func fetchAccounts(into context: ModelContext) throws -> [String: Account] {
        Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Account>()).map { ($0.name, $0) })
    }

    private func fetchCategories(into context: ModelContext) throws -> [CategoryKey: Category] {
        var map: [CategoryKey: Category] = [:]
        for category in try context.fetch(FetchDescriptor<Category>()) {
            map[CategoryKey(flow: CategoryFlow(rawValue: category.flow) ?? .expense, name: category.name)] = category
        }
        return map
    }

    private struct CategoryKey: Hashable {
        var flow: CategoryFlow
        var name: String
    }

    /// 建账单时若分类还不存在，顺手建出来，避免界面上先建分类再记账的强制顺序。
    @discardableResult
    private func ensureCategory(
        named name: String, flow: CategoryFlow, subcategory: String?, categories: [CategoryKey: Category], into context: ModelContext
    ) -> Category {
        let key = CategoryKey(flow: flow, name: name)
        if let existing = categories[key] {
            if let subcategory, !subcategory.isEmpty, !existing.subcategories.contains(where: { $0.name == subcategory }) {
                let sub = Subcategory(name: subcategory)
                sub.category = existing
                context.insert(sub)
            }
            return existing
        }
        let category = Category(flow: flow, name: name)
        context.insert(category)
        if let subcategory, !subcategory.isEmpty {
            let sub = Subcategory(name: subcategory)
            sub.category = category
            context.insert(sub)
        }
        return category
    }

    private func flowFor(_ kind: TransactionKind) -> CategoryFlow? {
        switch kind {
        case .expense, .refund: return .expense
        case .income: return .income
        default: return nil
        }
    }

}

private struct InvalidForeignExpense: LocalizedError {
    var errorDescription: String? { "请核对原币金额、参考汇率和人民币扣款。" }
}

/// 记一笔 / 编辑账单的表单值。
public struct TransactionDraft: Sendable, Equatable {
    public var kind: TransactionKind
    public var amount: Cents
    public var fee: Cents
    public var date: Date
    public var category: String?
    public var subcategory: String?
    public var note: String
    public var tags: [String]
    public var account: String?
    public var toAccount: String?
    public var excludedFromStats: Bool
    public var excludedFromBudget: Bool
    public var reimbursable: Bool
    /// 退款账单指向被退款的那笔支出（按行指纹或 UUID）。
    public var foreignExpense: ForeignExpense?
    public var refundTargetID: String?

    public init(
        kind: TransactionKind, amount: Cents, fee: Cents = 0, date: Date,
        category: String? = nil, subcategory: String? = nil, note: String = "", tags: [String] = [],
        account: String? = nil, toAccount: String? = nil,
        excludedFromStats: Bool = false, excludedFromBudget: Bool = false, reimbursable: Bool = false,
        refundTargetID: String? = nil, foreignExpense: ForeignExpense? = nil
    ) {
        self.kind = kind
        self.amount = amount
        self.fee = fee
        self.date = date
        self.category = category
        self.subcategory = subcategory
        self.note = note
        self.tags = tags
        self.account = account
        self.toAccount = toAccount
        self.excludedFromStats = excludedFromStats
        self.excludedFromBudget = excludedFromBudget
        self.reimbursable = reimbursable
        self.refundTargetID = refundTargetID
        self.foreignExpense = foreignExpense
    }

    fileprivate func validateForeignExpense() throws {
        if let foreignExpense, !foreignExpense.isValid || kind != .expense || amount <= 0 {
            throw InvalidForeignExpense()
        }
    }

    public init(from transaction: LedgerTransaction) {
        self.init(
            kind: transaction.kind, amount: transaction.amount, fee: transaction.fee, date: transaction.date,
            category: transaction.category, subcategory: transaction.subcategory, note: transaction.note,
            tags: transaction.tags,
            account: transaction.account, toAccount: transaction.toAccount,
            excludedFromStats: transaction.excludedFromStats, excludedFromBudget: transaction.excludedFromBudget,
            reimbursable: transaction.reimbursable, foreignExpense: transaction.foreignExpense
        )
    }
}
