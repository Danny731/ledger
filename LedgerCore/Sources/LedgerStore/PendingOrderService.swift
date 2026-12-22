import Foundation
import LedgerCore
import SwiftData

@Model
public final class PendingOrder {
    public var id: String = UUID().uuidString
    public var title: String = ""
    public var totalAmount: Cents = 0
    public var expectedDate: Date?
    public var category: String = ""
    public var subcategory: String = ""
    public var account: String = ""
    public var note: String = ""
    public var createdAt: Date = Date.now
    public var closedAt: Date?
    public var cancelledAt: Date?

    public init(
        id: String = UUID().uuidString,
        title: String,
        totalAmount: Cents,
        expectedDate: Date? = nil,
        category: String? = nil,
        subcategory: String? = nil,
        account: String? = nil,
        note: String = "",
        createdAt: Date,
        closedAt: Date? = nil,
        cancelledAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.totalAmount = totalAmount
        self.expectedDate = expectedDate
        self.category = category ?? ""
        self.subcategory = subcategory ?? ""
        self.account = account ?? ""
        self.note = note
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.cancelledAt = cancelledAt
    }
}

extension PendingOrder {
    public func toValue() -> PendingOrderRecord {
        PendingOrderRecord(
            id: id,
            title: title,
            totalAmount: totalAmount,
            expectedDate: expectedDate,
            category: category.isEmpty ? nil : category,
            subcategory: subcategory.isEmpty ? nil : subcategory,
            account: account.isEmpty ? nil : account,
            note: note,
            createdAt: createdAt,
            closedAt: closedAt,
            cancelledAt: cancelledAt
        )
    }
}

@MainActor
public struct PendingOrderService {
    public struct Draft: Sendable, Equatable {
        public var title: String
        public var totalAmount: Cents
        public var expectedDate: Date?
        public var category: String?
        public var subcategory: String?
        public var account: String?
        public var note: String

        public init(
            title: String,
            totalAmount: Cents,
            expectedDate: Date? = nil,
            category: String? = nil,
            subcategory: String? = nil,
            account: String? = nil,
            note: String = ""
        ) {
            self.title = title
            self.totalAmount = totalAmount
            self.expectedDate = expectedDate
            self.category = category
            self.subcategory = subcategory
            self.account = account
            self.note = note
        }
    }

    public enum Problem: LocalizedError, Equatable {
        case invalidTitle
        case invalidAmount
        case missingOrder
        case inactiveOrder
        case invalidPayment
        case invalidAccount
        case ineligibleExpense
        case hasLinkedPayments
        case linkedBill

        public var errorDescription: String? {
            switch self {
            case .invalidTitle: "请输入待付订单名称。"
            case .invalidAmount: "请输入大于零的金额。"
            case .missingOrder: "找不到这笔待付订单。"
            case .inactiveOrder: "这笔待付订单已结清或已取消。"
            case .invalidPayment: "请输入大于零的付款金额，并选择不晚于今天的付款日期。"
            case .invalidAccount: "请选择一个启用的付款账户。"
            case .ineligibleExpense: "请选择已生效、有付款账户且尚未关联其他待付订单的支出。"
            case .hasLinkedPayments: "这笔待付订单已有付款记录，请先在订单详情中删除或解除关联。"
            case .linkedBill: "这笔账单已关联待付订单。请先在「工具 → 待付订单」解除关联或删除。"
            }
        }
    }

    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    public func statements(transactions: [LedgerTransaction], in context: ModelContext) throws -> [PendingOrderStatement] {
        let records = try context.fetch(FetchDescriptor<PendingOrder>()).map { $0.toValue() }
        return PendingOrderLedger.statements(orders: records, transactions: transactions)
    }

    @discardableResult
    public func create(_ draft: Draft, asOf now: Date, in context: ModelContext) throws -> String {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Problem.invalidTitle }
        guard draft.totalAmount > 0 else { throw Problem.invalidAmount }
        let accountName = try validatedOptionalAccount(draft.account, existing: nil, in: context)
        let order = PendingOrder(
            title: title,
            totalAmount: draft.totalAmount,
            expectedDate: draft.expectedDate,
            category: trimmedNil(draft.category),
            subcategory: trimmedNil(draft.category) == nil ? nil : trimmedNil(draft.subcategory),
            account: accountName,
            note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: now
        )
        try write(in: context) { context.insert(order) }
        return order.id
    }

    public func update(_ id: String, with draft: Draft, in context: ModelContext) throws {
        let order = try find(id, in: context)
        guard order.cancelledAt == nil else { throw Problem.inactiveOrder }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Problem.invalidTitle }
        guard draft.totalAmount > 0 else { throw Problem.invalidAmount }
        let currentAccount = order.account.isEmpty ? nil : order.account
        let accountName = try validatedOptionalAccount(draft.account, existing: currentAccount, in: context)
        let resolvedCategory = trimmedNil(draft.category)
        try write(in: context) {
            order.title = title
            order.totalAmount = draft.totalAmount
            order.expectedDate = draft.expectedDate
            order.category = resolvedCategory ?? ""
            order.subcategory = resolvedCategory == nil ? "" : (trimmedNil(draft.subcategory) ?? "")
            order.account = accountName ?? ""
            order.note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @discardableResult
    public func recordPayment(
        orderID: String,
        amount: Cents,
        fee: Cents = 0,
        account: String,
        category: String? = nil,
        subcategory: String? = nil,
        date: Date,
        note: String? = nil,
        asOf now: Date,
        in context: ModelContext
    ) throws -> String {
        let order = try find(orderID, in: context)
        let current = statement(for: order, linked: try linkedPayments(orderID, in: context).map { $0.toValue() })
        guard current.status == .pending else { throw Problem.inactiveOrder }
        let (_, overflow) = amount.addingReportingOverflow(fee)
        guard amount > 0, fee >= 0, !overflow, date <= now else { throw Problem.invalidPayment }
        let accounts = try LibraryService().loadAccountStates(from: context)
        guard accounts.contains(where: { $0.name == account && !$0.isInactive }) else { throw Problem.invalidAccount }

        let resolvedCategory = trimmedNil(category) ?? (order.category.isEmpty ? nil : order.category)
        let resolvedSubcategory: String? = if trimmedNil(category) != nil {
            trimmedNil(subcategory)
        } else if !order.category.isEmpty, !order.subcategory.isEmpty {
            order.subcategory
        } else {
            nil
        }
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedNote = trimmedNote.isEmpty ? order.title : trimmedNote

        let draft = TransactionDraft(
            kind: .expense,
            amount: amount,
            fee: fee,
            date: date,
            category: resolvedCategory,
            subcategory: resolvedSubcategory,
            note: resolvedNote,
            account: account
        )
        return try write(in: context) {
            let bill = try EditingService().stageTransaction(draft, into: context)
            bill.pendingOrderID = orderID
            bill.pendingOrderWasExpense = nil
            return bill.id
        }
    }

    public func linkExpense(_ expenseID: String, to orderID: String, asOf now: Date, in context: ModelContext) throws {
        let order = try find(orderID, in: context)
        let current = statement(for: order, linked: try linkedPayments(orderID, in: context).map { $0.toValue() })
        guard current.status == .pending else { throw Problem.inactiveOrder }
        guard let expense = try fetchTransaction(expenseID, in: context),
              PendingOrderLedger.eligibleExpenses([expense.toValue()], asOf: now).count == 1 else {
            throw Problem.ineligibleExpense
        }
        try write(in: context) {
            expense.pendingOrderID = orderID
            expense.pendingOrderWasExpense = true
        }
    }

    public func unlinkPayment(_ paymentID: String, from orderID: String, in context: ModelContext) throws {
        guard let payment = try fetchTransaction(paymentID, in: context),
              payment.pendingOrderID == orderID,
              payment.transactionKind == .expense else { throw Problem.missingOrder }
        try write(in: context) {
            payment.pendingOrderID = nil
            payment.pendingOrderWasExpense = nil
        }
    }

    public func removePayment(_ paymentID: String, from orderID: String, in context: ModelContext) throws {
        guard let payment = try fetchTransaction(paymentID, in: context),
              payment.pendingOrderID == orderID,
              payment.transactionKind == .expense else { throw Problem.missingOrder }
        if payment.pendingOrderWasExpense == true {
            try write(in: context) {
                payment.pendingOrderID = nil
                payment.pendingOrderWasExpense = nil
            }
            return
        }
        guard payment.reimbursementClaimID.isEmpty else { throw ReimbursementService.Problem.linkedBill }
        guard payment.advanceAmount == nil, payment.advanceSourceID == nil else { throw AdvanceService.Problem.linked }
        let installmentPeriods = try context.fetch(
            FetchDescriptor<Transaction>(predicate: #Predicate { $0.installmentPurchaseID == paymentID })
        )
        guard installmentPeriods.isEmpty else { throw EditingService.InstallmentError.linkedBill }
        try write(in: context) { context.delete(payment) }
    }

    public func close(_ id: String, asOf now: Date, in context: ModelContext) throws {
        let order = try find(id, in: context)
        guard order.cancelledAt == nil else { throw Problem.inactiveOrder }
        let current = statement(for: order, linked: try linkedPayments(id, in: context).map { $0.toValue() })
        guard current.status == .pending else { return }
        try write(in: context) { order.closedAt = now }
    }

    public func reopen(_ id: String, in context: ModelContext) throws {
        let order = try find(id, in: context)
        try write(in: context) {
            order.closedAt = nil
            order.cancelledAt = nil
        }
    }

    public func cancel(_ id: String, asOf now: Date, in context: ModelContext) throws {
        let order = try find(id, in: context)
        guard try linkedPayments(id, in: context).isEmpty else { throw Problem.hasLinkedPayments }
        try write(in: context) {
            order.closedAt = nil
            order.cancelledAt = now
        }
    }

    public func delete(_ id: String, in context: ModelContext) throws {
        let order = try find(id, in: context)
        guard try linkedPayments(id, in: context).isEmpty else { throw Problem.hasLinkedPayments }
        try write(in: context) { context.delete(order) }
    }

    // MARK: - 私有

    private func find(_ id: String, in context: ModelContext) throws -> PendingOrder {
        var descriptor = FetchDescriptor<PendingOrder>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let order = try context.fetch(descriptor).first else { throw Problem.missingOrder }
        return order
    }

    private func fetchTransaction(_ id: String, in context: ModelContext) throws -> Transaction? {
        var descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func linkedPayments(_ id: String, in context: ModelContext) throws -> [Transaction] {
        let target: String? = id
        return try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.pendingOrderID == target }))
    }

    private func statement(for order: PendingOrder, linked: [LedgerTransaction]) -> PendingOrderStatement {
        let payments = linked
            .filter { $0.kind == .expense }
            .sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
        return PendingOrderStatement(order: order.toValue(), payments: payments)
    }

    private func validatedOptionalAccount(_ account: String?, existing: String?, in context: ModelContext) throws -> String? {
        guard let trimmed = trimmedNil(account) else { return nil }
        if trimmed == existing { return trimmed }
        let accounts = try LibraryService().loadAccountStates(from: context)
        guard accounts.contains(where: { $0.name == trimmed && !$0.isInactive }) else {
            throw Problem.invalidAccount
        }
        return trimmed
    }

    private func trimmedNil(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func write<Result>(in context: ModelContext, _ operation: () throws -> Result) throws -> Result {
        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            let result = try operation()
            try saveChanges(context)
            return result
        } catch {
            context.rollback()
            throw error
        }
    }
}
