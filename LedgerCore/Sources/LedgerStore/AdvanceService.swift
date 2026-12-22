import Foundation
import LedgerCore
import SwiftData

@MainActor
public struct AdvanceService {
    private let saveChanges: @Sendable (ModelContext) throws -> Void
    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    public enum Problem: LocalizedError {
        case invalidExpense, invalidAmount, invalidReceipt, invalidAccount, linked, missing
        public var errorDescription: String? {
            switch self {
            case .invalidExpense: "请选择已生效、有付款账户且未报销、未垫付的支出。"
            case .invalidAmount: "垫付必须大于零，且不能超过扣除退款后的实付金额。"
            case .invalidReceipt: "请选择垫付当天起已到账的款项，金额应大于零且不超过待收。"
            case .invalidAccount: "请选择启用的到账账户。"
            case .linked: "请先到「工具 → 垫付管理」处理收回记录或取消垫付。"
            case .missing: "垫付记录已变化，请刷新后重试。"
            }
        }
    }

    public func mark(_ expenseID: String, amount: Cents, asOf now: Date, in context: ModelContext) throws {
        let bill = try find(expenseID, in: context)
        guard AdvanceLedger.canMark(bill.toValue(), asOf: now) else { throw Problem.invalidExpense }
        guard amount > 0, amount <= bill.toValue().netExpense else { throw Problem.invalidAmount }
        try write(context) { bill.advanceAmount = amount }
    }

    public func cancel(_ id: String, in context: ModelContext) throws {
        let bill = try find(id, in: context)
        guard bill.advanceAmount != nil, try receipts(id, in: context).isEmpty else { throw Problem.linked }
        try write(context) {
            bill.advanceAmount = nil
            bill.advanceWaived = nil
        }
    }

    public func waiveRemainder(_ id: String, asOf now: Date, in context: ModelContext) throws {
        let (bill, statement) = try current(id, asOf: now, in: context)
        guard statement.outstanding > 0 else { throw Problem.missing }
        try write(context) { bill.advanceWaived = statement.waived + statement.outstanding }
    }

    public func undoWaiver(_ id: String, in context: ModelContext) throws {
        let bill = try find(id, in: context)
        guard bill.advanceWaived != nil else { throw Problem.missing }
        try write(context) { bill.advanceWaived = nil }
    }

    @discardableResult
    public func record(_ id: String, amount: Cents, account: String, date: Date,
                       asOf now: Date, in context: ModelContext) throws -> String {
        let (_, statement) = try current(id, asOf: now, in: context)
        guard amount > 0, amount <= statement.outstanding, date <= now,
              AdvanceLedger.validDay(date, from: max(statement.expense.date, statement.expense.effectiveDate)) else {
            throw Problem.invalidReceipt
        }
        guard try LibraryService().loadAccountStates(from: context).contains(where: {
            $0.name == account && !$0.isInactive
        }) else { throw Problem.invalidAccount }
        let draft = TransactionDraft(kind: .advanceRecovery, amount: amount, date: date, note: "垫付收回", account: account)
        return try write(context) {
            let receipt = try EditingService().stageTransaction(draft, into: context)
            receipt.advanceSourceID = id
            return receipt.id
        }
    }

    public func linkIncome(_ incomeID: String, to id: String, asOf now: Date, in context: ModelContext) throws {
        let (_, statement) = try current(id, asOf: now, in: context)
        let bill = try find(incomeID, in: context)
        guard AdvanceLedger.canLink(bill.toValue(), to: statement, asOf: now) else { throw Problem.invalidReceipt }
        try write(context) {
            bill.transactionKind = .advanceRecovery
            bill.advanceSourceID = id
            bill.advanceWasIncome = true
        }
    }

    public func removeRecovery(_ receiptID: String, from id: String, in context: ModelContext) throws {
        let receipt = try find(receiptID, in: context)
        guard receipt.advanceSourceID == id, receipt.transactionKind == .advanceRecovery else { throw Problem.missing }
        try write(context) {
            if receipt.advanceWasIncome == true {
                receipt.transactionKind = .income
                receipt.advanceSourceID = nil
                receipt.advanceWasIncome = nil
            } else {
                context.delete(receipt)
            }
        }
    }

    private func find(_ id: String, in context: ModelContext) throws -> Transaction {
        let request = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == id })
        guard let bill = try context.fetch(request).first else { throw Problem.missing }
        return bill
    }

    private func receipts(_ id: String, in context: ModelContext) throws -> [Transaction] {
        try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.advanceSourceID == id }))
    }

    private func current(_ id: String, asOf now: Date, in context: ModelContext) throws -> (Transaction, AdvanceStatement) {
        let bill = try find(id, in: context)
        let linked = try receipts(id, in: context)
        let bills = [bill.toValue()] + linked.map { $0.toValue() }
        guard let statement = AdvanceLedger.statements(bills, asOf: now).first,
              statement.recoveries.count == linked.count else { throw Problem.missing }
        return (bill, statement)
    }

    private func write<T>(_ context: ModelContext, _ operation: () throws -> T) throws -> T {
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
