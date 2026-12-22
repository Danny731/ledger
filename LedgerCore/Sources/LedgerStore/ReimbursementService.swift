import Foundation
import LedgerCore
import SwiftData

@Model
public final class ReimbursementClaim {
    public var id: String = UUID().uuidString
    public var title: String = ""
    public var createdAt: Date = Date.now
    public var closedAt: Date?

    public init(id: String = UUID().uuidString, title: String, createdAt: Date, closedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.closedAt = closedAt
    }
}

public struct ReimbursementStatement: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let closedAt: Date?
    public let expenses: [LedgerTransaction]
    public let receipts: [LedgerTransaction]
    public var total: Cents { expenses.reduce(0) { $0 + max(0, $1.paidAmount - ($1.refundedAmount ?? 0)) } }
    public var received: Cents { receipts.reduce(0) { $0 + $1.amount } }
    public var isClosed: Bool { closedAt != nil || received >= total }
    public var pending: Cents { isClosed ? 0 : total - received }
    public var selfPaid: Cents { closedAt == nil ? 0 : max(0, total - received) }
}

@MainActor
public struct ReimbursementService {
    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    public enum Problem: LocalizedError, Equatable {
        case invalidTitle, invalidExpenses, missingClaim, closed, invalidReceipt, invalidAccount, linkedBill, belowReceived

        public var errorDescription: String? {
            switch self {
            case .invalidTitle: "请输入报销单名称。"
            case .invalidExpenses: "请选择已生效、可报销且尚未加入其他报销单的支出。"
            case .missingClaim: "找不到这张报销单。"
            case .closed: "这张报销单已结清。"
            case .invalidReceipt: "请输入大于零且不超过待到账的金额，并选择已到账的日期。"
            case .invalidAccount: "请选择一个启用的到账账户。"
            case .linkedBill: "这笔账单已关联报销单。请先在「工具 → 报销」处理关联记录。"
            case .belowReceived: "修改后可报销的支出将小于已经到账的金额，请先核对报销单。"
            }
        }
    }

    public static func eligible(_ bills: [LedgerTransaction], asOf now: Date) -> [LedgerTransaction] {
        bills.filter {
            $0.kind == .expense && $0.advanceAmount == nil && $0.reimbursable && $0.reimbursementClaimID == nil
                && $0.date <= now && !$0.isPending(asOf: now) && $0.netExpense > 0
        }.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
    }

    public func statements(transactions: [LedgerTransaction], in context: ModelContext) throws -> [ReimbursementStatement] {
        let groups = Dictionary(grouping: transactions.compactMap { bill in
            bill.reimbursementClaimID.map { (id: $0, bill: bill) }
        }, by: \.id)
        return try context.fetch(FetchDescriptor<ReimbursementClaim>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])).map { claim in
            statement(for: claim, bills: groups[claim.id, default: []].map(\.bill))
        }
    }

    @discardableResult
    public func create(title: String, expenseIDs: Set<String>, asOf now: Date, in context: ModelContext) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Problem.invalidTitle }
        let bills = try context.fetch(FetchDescriptor<Transaction>()).filter { expenseIDs.contains($0.id) }
        guard !expenseIDs.isEmpty, bills.count == expenseIDs.count,
              Self.eligible(bills.map { $0.toValue() }, asOf: now).count == bills.count else { throw Problem.invalidExpenses }
        _ = try Self.expenseTotal(bills.map { $0.toValue().netExpense })
        let claim = ReimbursementClaim(title: title, createdAt: now)
        try write(in: context) {
            context.insert(claim)
            for bill in bills { bill.reimbursementClaimID = claim.id }
        }
        return claim.id
    }

    @discardableResult
    public func recordReceipt(claimID: String, amount: Cents, account: String, date: Date, asOf now: Date,
                              in context: ModelContext) throws -> String {
        let claim = try find(claimID, in: context)
        let current = statement(for: claim, bills: try linkedBills(claimID, in: context).map { $0.toValue() })
        guard !current.isClosed else { throw Problem.closed }
        guard amount > 0, amount <= current.pending, date <= now else { throw Problem.invalidReceipt }
        let accounts = try LibraryService().loadAccountStates(from: context)
        guard accounts.contains(where: { $0.name == account && !$0.isInactive }) else { throw Problem.invalidAccount }
        let draft = TransactionDraft(kind: .reimbursement, amount: amount, date: date, note: "报销到账 · \(claim.title)", account: account)
        return try write(in: context) {
            let receipt = try EditingService().stageTransaction(draft, into: context)
            receipt.reimbursementClaimID = claimID
            return receipt.id
        }
    }

    public func close(_ id: String, asOf now: Date, in context: ModelContext) throws {
        let claim = try find(id, in: context)
        let current = statement(for: claim, bills: try linkedBills(id, in: context).map { $0.toValue() })
        guard !current.isClosed else { return }
        try write(in: context) { claim.closedAt = now }
    }

    public func reopen(_ id: String, in context: ModelContext) throws {
        let claim = try find(id, in: context)
        try write(in: context) { claim.closedAt = nil }
    }

    public func removeReceipt(_ receiptID: String, from id: String, in context: ModelContext) throws {
        guard let receipt = try linkedBills(id, in: context).first(where: {
            $0.id == receiptID && $0.transactionKind == .reimbursement
        }) else { throw Problem.missingClaim }
        try write(in: context) { context.delete(receipt) }
    }

    public func removeUnpaidClaim(_ id: String, in context: ModelContext) throws {
        let claim = try find(id, in: context)
        let bills = try linkedBills(id, in: context)
        guard !bills.contains(where: { $0.transactionKind == .reimbursement }) else { throw Problem.linkedBill }
        try write(in: context) {
            for bill in bills { bill.reimbursementClaimID = "" }
            context.delete(claim)
        }
    }

    private func find(_ id: String, in context: ModelContext) throws -> ReimbursementClaim {
        var descriptor = FetchDescriptor<ReimbursementClaim>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let claim = try context.fetch(descriptor).first else { throw Problem.missingClaim }
        return claim
    }

    private func linkedBills(_ id: String, in context: ModelContext) throws -> [Transaction] {
        try Self.linkedBills(id, in: context)
    }

    private nonisolated static func linkedBills(_ id: String, in context: ModelContext) throws -> [Transaction] {
        try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.reimbursementClaimID == id }))
    }

    nonisolated static func validateExpenseChange(_ expense: Transaction, amount: Cents, fee: Cents, refunded: Cents,
                                                  in context: ModelContext) throws {
        let (paid, overflow) = amount.addingReportingOverflow(fee)
        let (newExpense, refundOverflow) = paid.subtractingReportingOverflow(refunded)
        guard !overflow, !refundOverflow, newExpense >= 0 else { throw Problem.invalidExpenses }
        let bills = try linkedBills(expense.reimbursementClaimID, in: context).map { $0.toValue() }
        let otherExpenses = bills.filter { $0.kind == .expense && $0.id != expense.id }.map(\.netExpense)
        let total = try expenseTotal(otherExpenses + [newExpense])
        let received = ReimbursementLedger.receivedByClaim(bills)[expense.reimbursementClaimID, default: 0]
        guard total >= received else { throw Problem.belowReceived }
    }

    private nonisolated static func expenseTotal(_ amounts: [Cents]) throws -> Cents {
        try amounts.reduce(0) { total, amount in
            let (sum, overflow) = total.addingReportingOverflow(amount)
            guard !overflow else { throw Problem.invalidExpenses }
            return sum
        }
    }

    private func statement(for claim: ReimbursementClaim, bills: [LedgerTransaction]) -> ReimbursementStatement {
        let ordered = bills.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
        return ReimbursementStatement(id: claim.id, title: claim.title, closedAt: claim.closedAt,
                                      expenses: ordered.filter { $0.kind == .expense },
                                      receipts: ordered.filter { $0.kind == .reimbursement })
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
