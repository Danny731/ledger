import Foundation
import LedgerCore
import SwiftData

@MainActor
public struct LoanService {
    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    public enum Problem: LocalizedError, Equatable {
        case missingLoan, invalidRecovery, invalidAccount, ineligibleIncome, linkedBill

        public var errorDescription: String? {
            switch self {
            case .missingLoan: "找不到这笔借出账单，或账单尚未生效。"
            case .invalidRecovery: "请输入大于零且不超过待收本金的金额，并选择借出当天或之后的到账日期。"
            case .invalidAccount: "请选择一个启用的到账账户。"
            case .ineligibleIncome: "这笔收入已关联、尚未生效，或金额超出待收本金。"
            case .linkedBill: "这笔账单已关联本金收回。请先在「工具 → 借款管理」处理关联记录。"
            }
        }
    }

    @discardableResult
    public func record(loanID: String, amount: Cents, account: String, date: Date, asOf now: Date,
                       in context: ModelContext) throws -> String {
        let statement = try findStatement(loanID, asOf: now, in: context)
        guard amount > 0, amount <= statement.outstanding, date >= statement.loan.date,
              date >= statement.loan.effectiveDate, date <= now else {
            throw Problem.invalidRecovery
        }
        let states = try LibraryService().loadAccountStates(from: context)
        guard states.contains(where: { $0.name == account && !$0.isInactive }) else { throw Problem.invalidAccount }
        let draft = TransactionDraft(kind: .loanRecovery, amount: amount, date: date, note: "本金收回", account: account)
        return try write(in: context) {
            let receipt = try EditingService().stageTransaction(draft, into: context)
            receipt.loanSourceID = loanID
            return receipt.id
        }
    }

    public func linkIncome(_ incomeID: String, to loanID: String, asOf now: Date, in context: ModelContext) throws {
        let statement = try findStatement(loanID, asOf: now, in: context)
        guard let bill = try Self.findBill(incomeID, in: context),
              !LoanLedger.eligibleIncome([bill.toValue()], for: statement, asOf: now).isEmpty else { throw Problem.ineligibleIncome }
        try write(in: context) {
            bill.transactionKind = .loanRecovery
            bill.loanSourceID = loanID
            bill.loanRecoveryWasIncome = true
        }
    }

    public func removeRecovery(_ receiptID: String, from loanID: String, in context: ModelContext) throws {
        guard let receipt = try Self.findBill(receiptID, in: context),
              receipt.transactionKind == .loanRecovery && receipt.loanSourceID == loanID else { throw Problem.ineligibleIncome }
        try write(in: context) {
            if receipt.loanRecoveryWasIncome {
                receipt.transactionKind = .income
                receipt.loanSourceID = ""
                receipt.loanRecoveryWasIncome = false
            } else {
                context.delete(receipt)
            }
        }
    }

    nonisolated static func linkedBills(to id: String, in context: ModelContext) throws -> [Transaction] {
        try context.fetch(FetchDescriptor<Transaction>(predicate: #Predicate { $0.loanSourceID == id }))
    }

    private nonisolated static func findBill(_ id: String, in context: ModelContext) throws -> Transaction? {
        var descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func findStatement(_ loanID: String, asOf now: Date, in context: ModelContext) throws -> LoanStatement {
        guard let loan = try Self.findBill(loanID, in: context) else { throw Problem.missingLoan }
        let receipts = try Self.linkedBills(to: loanID, in: context)
        guard let result = LoanLedger.statements([loan.toValue()] + receipts.map { $0.toValue() }, asOf: now).first else {
            throw Problem.missingLoan
        }
        return result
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
