import Foundation
import LedgerCore

/// 备份文件的顶层结构。带版本号，M4-M9 新增的数据加新字段或新 section，
/// 恢复旧版本文件时缺失的部分用默认值，保持正向兼容。
public struct BackupDocument: Sendable, Codable, Equatable {
    public static let currentVersion = 16
    public static let formatName = "ledger-backup"

    public var format: String
    public var version: Int
    public var createdAt: Date
    public var accounts: [BackupAccount]
    public var categories: [BackupCategory]
    public var transactions: [BackupTransaction]
    /// v1 备份没有这个字段，decodeMissingKey 时不报错（旧文件无预算）。
    public var budgets: [BackupBudget]
    /// 定时记账规则。早期 v1 备份没有时为空。
    public var recurringRules: [BackupRule]
    /// v2 加入：全部购物清单项，旧备份没有时为空。
    public var shoppingItems: [BackupShoppingItem]
    public var reimbursementClaims: [BackupReimbursementClaim]
    public var pendingOrders: [BackupPendingOrder]

    public init(
        format: String = BackupDocument.formatName, version: Int = BackupDocument.currentVersion,
        createdAt: Date = Date.now, accounts: [BackupAccount], categories: [BackupCategory],
        transactions: [BackupTransaction], budgets: [BackupBudget] = [], recurringRules: [BackupRule] = [],
        shoppingItems: [BackupShoppingItem] = [], reimbursementClaims: [BackupReimbursementClaim] = [],
        pendingOrders: [BackupPendingOrder] = []
    ) {
        self.format = format
        self.version = version
        self.createdAt = createdAt
        self.accounts = accounts
        self.categories = categories
        self.transactions = transactions
        self.budgets = budgets
        self.recurringRules = recurringRules
        self.shoppingItems = shoppingItems
        self.reimbursementClaims = reimbursementClaims
        self.pendingOrders = pendingOrders
    }
}

public struct BackupReimbursementClaim: Sendable, Codable, Equatable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var closedAt: Date?
}

public struct BackupPendingOrder: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var totalAmount: Cents
    public var expectedDate: Date?
    public var category: String
    public var subcategory: String
    public var account: String
    public var note: String
    public var createdAt: Date
    public var closedAt: Date?
    public var cancelledAt: Date?

    public init(
        id: String, title: String, totalAmount: Cents, expectedDate: Date? = nil,
        category: String = "", subcategory: String = "", account: String = "", note: String = "",
        createdAt: Date, closedAt: Date? = nil, cancelledAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.totalAmount = totalAmount
        self.expectedDate = expectedDate
        self.category = category
        self.subcategory = subcategory
        self.account = account
        self.note = note
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.cancelledAt = cancelledAt
    }
}

public struct BackupShoppingItem: Sendable, Codable, Equatable {
    public var name: String
    public var estimatedAmount: Cents
    public var note: String
    public var createdAt: Date
    public var isDone: Bool

    public init(name: String, estimatedAmount: Cents, note: String, createdAt: Date, isDone: Bool) {
        self.name = name
        self.estimatedAmount = estimatedAmount
        self.note = note
        self.createdAt = createdAt
        self.isDone = isDone
    }
}

/// 定时记账规则。周期是 Recurrence 的 rawValue（"monthly:15" 等）。
public struct BackupRule: Sendable, Codable, Equatable {
    public var kind: String
    public var amount: Cents
    public var fee: Cents
    public var category: String
    public var subcategory: String
    public var note: String
    public var account: String
    public var toAccount: String
    public var recurrence: String
    public var startDate: Date
    public var lastGeneratedDate: Date
    public var isPaused: Bool

    public init(
        kind: String, amount: Cents, fee: Cents = 0, category: String = "", subcategory: String = "",
        note: String = "", account: String, toAccount: String = "", recurrence: String,
        startDate: Date, lastGeneratedDate: Date, isPaused: Bool = false
    ) {
        self.kind = kind
        self.amount = amount
        self.fee = fee
        self.category = category
        self.subcategory = subcategory
        self.note = note
        self.account = account
        self.toAccount = toAccount
        self.recurrence = recurrence
        self.startDate = startDate
        self.lastGeneratedDate = lastGeneratedDate
        self.isPaused = isPaused
    }
}

/// 预算条目。category 为空串表示总预算。
public struct BackupBudget: Sendable, Codable, Equatable {
    public var category: String
    public var amount: Cents

    public init(category: String, amount: Cents) {
        self.category = category
        self.amount = amount
    }
}

extension BackupDocument {
    /// 旧备份缺少后来新增的字段时用默认值，保持向后兼容。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        version = try container.decode(Int.self, forKey: .version)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        accounts = try container.decode([BackupAccount].self, forKey: .accounts)
        categories = try container.decode([BackupCategory].self, forKey: .categories)
        transactions = try container.decode([BackupTransaction].self, forKey: .transactions)
        budgets = try container.decodeIfPresent([BackupBudget].self, forKey: .budgets) ?? []
        recurringRules = try container.decodeIfPresent([BackupRule].self, forKey: .recurringRules) ?? []
        shoppingItems = try container.decodeIfPresent([BackupShoppingItem].self, forKey: .shoppingItems) ?? []
        reimbursementClaims = try container.decodeIfPresent([BackupReimbursementClaim].self, forKey: .reimbursementClaims) ?? []
        pendingOrders = try container.decodeIfPresent([BackupPendingOrder].self, forKey: .pendingOrders) ?? []
    }
}

/// 金额以「分」的整数进 JSON，不用浮点数（与 Money 的决定一致）。
public struct BackupAccount: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var isLiability: Bool
    public var excludedFromNetWorth: Bool
    public var isInactive: Bool
    public var bankName: String?
    public var creditStatement: CreditCardStatement?
    public var creditStatementDay: Int?
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String, name: String, isLiability: Bool = false, excludedFromNetWorth: Bool = false,
        isInactive: Bool = false, sortOrder: Int = 0, createdAt: Date = Date.now, bankName: String? = nil,
        creditStatement: CreditCardStatement? = nil, creditStatementDay: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.isLiability = isLiability
        self.excludedFromNetWorth = excludedFromNetWorth
        self.isInactive = isInactive
        self.bankName = bankName
        self.creditStatement = creditStatement
        self.creditStatementDay = creditStatementDay
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public struct BackupCategory: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    /// "expense" 或 "income"。
    public var flow: String
    public var name: String
    public var sortOrder: Int
    public var subcategories: [BackupSubcategory]
    public var expensePresetsInstalled: Bool?

    public init(id: String, flow: CategoryFlow, name: String, sortOrder: Int = 0, subcategories: [BackupSubcategory] = [],
                expensePresetsInstalled: Bool? = nil) {
        self.id = id
        self.flow = flow.rawValue
        self.name = name
        self.sortOrder = sortOrder
        self.subcategories = subcategories
        self.expensePresetsInstalled = expensePresetsInstalled
    }
}

public struct BackupSubcategory: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var sortOrder: Int
    public var symbolName: String?

    public init(id: String, name: String, sortOrder: Int = 0, symbolName: String? = nil) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.symbolName = symbolName
    }
}

/// 与 LedgerTransaction 一一对应；可选字段用空串/哨兵表示，避免 JSON 里 null 的歧义。
public struct BackupTransaction: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var kind: String
    public var amount: Cents
    public var fee: Cents
    public var date: Date
    /// 分期排期还款的生效日期；与 date 一致表示普通账单。旧备份无此字段时按 date 处理。
    public var effectiveDate: Date?
    public var sequence: Int
    public var category: String
    public var subcategory: String
    public var note: String
    public var tags: [String]
    /// 账户和转入账户存备份里的 id，恢复时映射回对象关系。
    public var accountID: String
    public var toAccountID: String
    public var excludedFromStats: Bool
    public var excludedFromBudget: Bool
    public var reimbursable: Bool
    /// -1 表示无退款，与存储层哨兵一致。
    public var refundedAmount: Cents
    public var book: String
    public var reimbursementClaimID: String?
    public var loanSourceID: String?
    public var loanRecoveryWasIncome: Bool?
    public var foreignExpense: ForeignExpense?
    public var installmentPurchaseID: String?
    public var installmentPaymentID: String?
    public var installmentBilledDate: Date?
    public var advanceAmount: Cents?
    public var advanceWaived: Cents?
    public var advanceSourceID: String?
    public var advanceWasIncome: Bool?
    public var pendingOrderID: String?
    public var pendingOrderWasExpense: Bool?
    /// v16 起可单独指定普通消费及退款的信用卡计入日。
    public var cardPostingDate: Date?

    public init(
        id: String, kind: TransactionKind, amount: Cents, fee: Cents, date: Date, sequence: Int,
        effectiveDate: Date? = nil,
        category: String? = nil, subcategory: String? = nil, note: String = "", tags: [String] = [],
        accountID: String? = nil, toAccountID: String? = nil,
        excludedFromStats: Bool = false, excludedFromBudget: Bool = false, reimbursable: Bool = false,
        refundedAmount: Cents? = nil, book: String? = nil, reimbursementClaimID: String? = nil,
        loanSourceID: String? = nil, loanRecoveryWasIncome: Bool? = nil, installmentPurchaseID: String? = nil,
        foreignExpense: ForeignExpense? = nil, installmentPaymentID: String? = nil,
        installmentBilledDate: Date? = nil, advanceAmount: Cents? = nil, advanceWaived: Cents? = nil,
        advanceSourceID: String? = nil, advanceWasIncome: Bool? = nil,
        pendingOrderID: String? = nil, pendingOrderWasExpense: Bool? = nil,
        cardPostingDate: Date? = nil
    ) {
        self.id = id
        self.kind = kind.rawValue
        self.amount = amount
        self.fee = fee
        self.date = date
        self.effectiveDate = effectiveDate
        self.sequence = sequence
        self.category = category ?? ""
        self.subcategory = subcategory ?? ""
        self.note = note
        self.tags = tags
        self.accountID = accountID ?? ""
        self.toAccountID = toAccountID ?? ""
        self.excludedFromStats = excludedFromStats
        self.excludedFromBudget = excludedFromBudget
        self.reimbursable = reimbursable
        self.refundedAmount = refundedAmount ?? -1
        self.book = book ?? ""
        self.reimbursementClaimID = reimbursementClaimID
        self.loanSourceID = loanSourceID
        self.loanRecoveryWasIncome = loanRecoveryWasIncome
        self.installmentPurchaseID = installmentPurchaseID
        self.installmentPaymentID = installmentPaymentID
        self.installmentBilledDate = installmentBilledDate
        self.advanceAmount = advanceAmount
        self.advanceWaived = advanceWaived
        self.advanceSourceID = advanceSourceID
        self.advanceWasIncome = advanceWasIncome
        self.pendingOrderID = pendingOrderID
        self.pendingOrderWasExpense = pendingOrderWasExpense
        self.cardPostingDate = cardPostingDate
        self.foreignExpense = foreignExpense
    }
}

public enum BackupCodec {
    public enum CodecError: Error, Equatable {
        case notABackup
        case unsupportedVersion(Int)
        case corrupted(String)
    }

    /// JSON 编解码。日期用 ISO 8601 含小数秒（毫秒时间戳会截掉亚毫秒精度）。
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(iso8601String(from: date))
        }
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = date(fromISO8601: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "无法解析日期：\(text)")
            }
            return date
        }
        return decoder
    }

    /// ISO8601DateFormatter 非线程安全也非 Sendable，用 nonisolated(unsafe) + 锁：
    /// 所有访问都经过 iso8601String / date(fromISO8601:) 的锁保护。
    private static let formatterLock = NSLock()
    private nonisolated(unsafe) static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func iso8601String(from date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return iso8601Formatter.string(from: date)
    }

    private static func date(fromISO8601 text: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return iso8601Formatter.date(from: text)
    }

    public static func encode(_ document: BackupDocument) throws -> Data {
        try encoder.encode(document)
    }

    public static func decode(_ data: Data) throws -> BackupDocument {
        // 外部文件可能根本不是 JSON 或缺字段；先探查 format/version，给出可读错误而不是 DecodingError。
        guard let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodecError.notABackup
        }
        guard probe["format"] as? String == BackupDocument.formatName else { throw CodecError.notABackup }
        if let version = probe["version"] as? Int, version > BackupDocument.currentVersion {
            throw CodecError.unsupportedVersion(version)
        }
        do {
            return try decoder.decode(BackupDocument.self, from: data)
        } catch {
            throw CodecError.corrupted(error.localizedDescription)
        }
    }
}
