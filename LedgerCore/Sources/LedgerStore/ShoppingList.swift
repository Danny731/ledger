import Foundation
import LedgerCore
import SwiftData

/// 购物清单项：想买的先记下，买了转成支出账单。
@Model
public final class ShoppingItem {
    public var name: String = ""
    /// 预估价；0 表示没估。
    public var estimatedAmount: Cents = 0
    public var note: String = ""
    public var createdAt: Date = Date.now
    public var isDone: Bool = false

    public init(name: String, estimatedAmount: Cents = 0, note: String = "") {
        self.name = name
        self.estimatedAmount = estimatedAmount
        self.note = note
        self.createdAt = Date.now
    }
}

public struct ShoppingListService: Sendable {
    private let saveChanges: @Sendable (ModelContext) throws -> Void
    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    public enum PurchaseError: Error, Equatable, LocalizedError {
        case itemUnavailable, invalidDraft
        public var errorDescription: String? {
            switch self {
            case .itemUnavailable: "清单项已完成或不存在，请返回刷新。"
            case .invalidDraft: "请输入有效金额并选择可用账户。"
            }
        }
    }

    public func add(name: String, estimatedAmount: Cents, note: String, into context: ModelContext) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        context.insert(ShoppingItem(name: trimmed, estimatedAmount: estimatedAmount, note: note))
        try context.save()
    }

    /// 买了：生成支出账单（调用方组装 draft），移除清单项。返回账单 id。
    @discardableResult
    public func markBought(_ item: ShoppingItem, draft: TransactionDraft, into context: ModelContext) throws -> String {
        guard let current = try pending(into: context).first(where: { $0.persistentModelID == item.persistentModelID }) else {
            throw PurchaseError.itemUnavailable
        }
        let accounts = try context.fetch(FetchDescriptor<Account>())
        guard draft.kind == .expense, draft.amount >= 0,
              accounts.contains(where: { $0.name == draft.account && !$0.isInactive }) else { throw PurchaseError.invalidDraft }
        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            let transaction = try EditingService().stageTransaction(draft, into: context)
            context.delete(current)
            try saveChanges(context)
            return transaction.id
        } catch { context.rollback(); throw error }
    }

    public func remove(_ item: ShoppingItem, into context: ModelContext) throws {
        context.delete(item)
        try context.save()
    }

    public func pending(into context: ModelContext) throws -> [ShoppingItem] {
        try context.fetch(FetchDescriptor<ShoppingItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
            .filter { !$0.isDone }
    }
}
