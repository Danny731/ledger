import Foundation
import LedgerCore
import SwiftData

/// 校准前重新读取已生效流水，同一主线程上的确认操作串行执行。
@MainActor
public struct AccountReconciliationService {
    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { saveChanges = { try $0.save() } }

    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) {
        self.saveChanges = saveChanges
    }

    public enum CalibrationError: Error, Equatable, LocalizedError {
        case accountUnavailable
        case balanceChanged

        public var errorDescription: String? {
            switch self {
            case .accountUnavailable: "这个账户已不存在。"
            case .balanceChanged: "账面余额已更新，请核对新的差额后再确认。"
            }
        }
    }

    /// 差额为零时返回 nil。校准使用与资产页相同的已生效余额。
    @discardableResult
    public func apply(_ preview: AccountReconciliation, to account: String, asOf now: Date = .now,
                      in context: ModelContext) throws -> String? {
        let library = LibraryService()
        guard try library.loadAccountStates(from: context).contains(where: { $0.name == account }) else {
            throw CalibrationError.accountUnavailable
        }
        // 表单打开期间可能有定时账单到期，确认前先补记，使用与刷新资产页相同的快照。
        do {
            try RecurringService().catchUp(asOf: now, into: context)
        } catch {
            context.rollback()
            throw error
        }
        let transactions = try library.loadTransactions(from: context)
        let effective = LedgerTransaction.effectiveOnly(transactions, asOf: now)
        let current = LedgerReplay.run(transactions: effective).balances[account, default: 0]
        guard current == preview.bookBalance else { throw CalibrationError.balanceChanged }
        guard preview.difference != 0 else { return nil }

        let increasesBalance = preview.difference > 0
        let note = "余额校准 \(Money.format(preview.bookBalance)) → \(Money.format(preview.actualBalance))"
        let draft = TransactionDraft(kind: .adjustment, amount: abs(preview.difference), date: now, note: note,
                                     account: increasesBalance ? nil : account,
                                     toAccount: increasesBalance ? account : nil)
        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            let adjustment = try EditingService().stageTransaction(draft, into: context)
            try saveChanges(context)
            return adjustment.id
        } catch {
            context.rollback()
            throw error
        }
    }
}
