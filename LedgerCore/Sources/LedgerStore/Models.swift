import Foundation
import LedgerCore
import SwiftData

/// 账户。CloudKit 约束：属性有默认值，无唯一约束（同名靠查询去重）。
@Model
public final class Account {
    public var name: String = ""
    public var bankName: String?
    public var creditStatementDate: Date?
    public var creditStatementAmount: Cents?
    public var creditStatementDay: Int?
    /// 负债账户为 true（信用卡、花呗等）。
    public var isLiability: Bool = false
    /// 余额照常记录，但不计入净资产。
    public var excludedFromNetWorth: Bool = false
    /// 停用后记账时不再可选，历史账单和余额保留。
    public var isInactive: Bool = false
    public var sortOrder: Int = 0
    public var createdAt: Date = Date.now

    @Relationship(deleteRule: .nullify, inverse: \Transaction.account)
    public var outgoingTransactions: [Transaction] = []
    @Relationship(deleteRule: .nullify, inverse: \Transaction.toAccount)
    public var incomingTransactions: [Transaction] = []

    public var creditStatement: CreditCardStatement? {
        get {
            guard let creditStatementDate, let creditStatementAmount else { return nil }
            return CreditCardStatement(date: creditStatementDate, amount: creditStatementAmount)
        }
        set {
            creditStatementDate = newValue?.date
            creditStatementAmount = newValue?.amount
        }
    }

    public init(name: String, isLiability: Bool = false, excludedFromNetWorth: Bool = false, sortOrder: Int = 0) {
        self.name = name
        self.isLiability = isLiability
        self.excludedFromNetWorth = excludedFromNetWorth
        self.sortOrder = sortOrder
    }
}

/// 分类。两套：支出、收入；两级：分类、子分类。
@Model
public final class Category {
    /// "expense" 或 "income"，对应 CategoryFlow.rawValue。
    public var flow: String = CategoryFlow.expense.rawValue
    public var name: String = ""
    public var sortOrder: Int = 0
    public var subcategories: [Subcategory] = []
    public var expensePresetsInstalled: Bool?

    public init(flow: CategoryFlow, name: String, sortOrder: Int = 0) {
        self.flow = flow.rawValue
        self.name = name
        self.sortOrder = sortOrder
    }
}

@Model
public final class Subcategory {
    public var name: String = ""
    public var sortOrder: Int = 0
    public var category: Category? = nil
    public var symbolName: String?

    public init(name: String, sortOrder: Int = 0) {
        self.name = name
        self.sortOrder = sortOrder
    }
}

/// 账单。对应 LedgerCore 的 LedgerTransaction；记账规则不在这里，这里只存取。
@Model
public final class Transaction {
    /// 行指纹（导入来源）或 UUID，应用层保证唯一，不靠 CloudKit。
    public var id: String = UUID().uuidString
    /// TransactionKind.rawValue。
    public var kind: String = TransactionKind.expense.rawValue
    public var amount: Cents = 0
    public var fee: Cents = 0
    public var date: Date = Date.now
    /// 账单生效日期；与 date 一致（含之前）的为正常账单，晚于「现在」的是待还账单（分期排期），
    /// 不进余额重放和统计。CloudKit 兼容：有默认值。
    public var effectiveDate: Date = Date(timeIntervalSince1970: 0)
    /// 时间先后顺序，0 为最早。同一分钟内的账单靠它排序。
    public var sequence: Int = 0
    public var category: String = ""
    public var subcategory: String = ""
    public var note: String = ""
    public var tags: [String] = []
    public var account: Account? = nil
    public var toAccount: Account? = nil
    public var excludedFromStats: Bool = false
    public var excludedFromBudget: Bool = false
    public var reimbursable: Bool = false
    /// 已退款金额；nil 表示没有退款（用 -1 表示「未知」，CloudKit 不保证新字段存在）。
    public var refundedAmount: Cents = -1
    public var book: String = ""
    public var reimbursementClaimID: String = ""
    public var loanSourceID: String = ""
    public var loanRecoveryWasIncome: Bool = false
    public var installmentPurchaseID: String = ""
    public var installmentPaymentID: String?
    public var installmentBilledDate: Date?
    /// 单独用于信用卡账单归属。空值按原消费和生效日期计算。
    public var cardPostingDate: Date?
    public var advanceAmount: Cents?
    public var advanceWaived: Cents?
    public var advanceSourceID: String?
    public var advanceWasIncome: Bool?
    public var pendingOrderID: String?
    public var pendingOrderWasExpense: Bool?
    public var originalCurrency: String?
    public var originalCurrencyAmount: String?
    public var referenceCNYRate: String?
    public var referenceRateDay: String?

    public init(
        id: String, kind: TransactionKind, amount: Cents, fee: Cents = 0, date: Date, sequence: Int,
        effectiveDate: Date? = nil,
        category: String? = nil, subcategory: String? = nil, note: String = "", tags: [String] = [],
        account: Account? = nil, toAccount: Account? = nil,
        excludedFromStats: Bool = false, excludedFromBudget: Bool = false, reimbursable: Bool = false,
        refundedAmount: Cents? = nil, book: String? = nil
    ) {
        self.id = id
        self.kind = kind.rawValue
        self.amount = amount
        self.fee = fee
        self.date = date
        // nil 表示「随 date 即刻生效」；分期排期还款传入未来的日期。
        self.effectiveDate = effectiveDate ?? date
        self.sequence = sequence
        self.category = category ?? ""
        self.subcategory = subcategory ?? ""
        self.note = note
        self.tags = tags
        self.account = account
        self.toAccount = toAccount
        self.excludedFromStats = excludedFromStats
        self.excludedFromBudget = excludedFromBudget
        self.reimbursable = reimbursable
        self.refundedAmount = refundedAmount ?? -1
        self.book = book ?? ""
    }
}

extension Transaction {
    public var foreignExpense: ForeignExpense? {
        get {
            let locale = Locale(identifier: "en_US_POSIX")
            guard let originalCurrency, let originalCurrencyAmount,
                  let amount = Decimal(string: originalCurrencyAmount, locale: locale) else { return nil }
            return ForeignExpense(currency: originalCurrency, amount: amount,
                                 cnyPerUnit: referenceCNYRate.flatMap { Decimal(string: $0, locale: locale) },
                                 rateDate: referenceRateDay)
        }
        set {
            originalCurrency = newValue?.currency
            originalCurrencyAmount = newValue.map { NSDecimalNumber(decimal: $0.amount).stringValue }
            referenceCNYRate = newValue?.cnyPerUnit.map { NSDecimalNumber(decimal: $0).stringValue }
            referenceRateDay = newValue?.rateDate
        }
    }

    public var transactionKind: TransactionKind {
        get { TransactionKind(rawValue: kind) ?? .expense }
        set { kind = newValue.rawValue }
    }

    public var refunded: Cents? {
        get { refundedAmount < 0 ? nil : refundedAmount }
        set { refundedAmount = newValue ?? -1 }
    }

    /// 转成纯值类型，供 LedgerReplay / LedgerStats 使用。distantPast 语义是「即刻生效」（老数据）。
    public func toValue() -> LedgerTransaction {
        LedgerTransaction(
            id: id, kind: transactionKind, amount: amount, fee: fee, date: date, sequence: sequence,
            effectiveDate: effectiveDate == Date(timeIntervalSince1970: 0) ? date : effectiveDate,
            category: category.isEmpty ? nil : category, subcategory: subcategory.isEmpty ? nil : subcategory,
            note: note, tags: tags,
            account: account?.name, toAccount: toAccount?.name,
            excludedFromStats: excludedFromStats, excludedFromBudget: excludedFromBudget,
            reimbursable: reimbursable, refundedAmount: refunded,
            book: book.isEmpty ? nil : book,
            reimbursementClaimID: reimbursementClaimID.isEmpty ? nil : reimbursementClaimID,
            loanSourceID: loanSourceID.isEmpty ? nil : loanSourceID,
            loanRecoveryWasIncome: loanRecoveryWasIncome ? true : nil,
            installmentPurchaseID: installmentPurchaseID.isEmpty ? nil : installmentPurchaseID,
            foreignExpense: foreignExpense, installmentPaymentID: installmentPaymentID,
            installmentBilledDate: installmentBilledDate,
            advanceAmount: advanceAmount, advanceWaived: advanceWaived,
            advanceSourceID: advanceSourceID, advanceWasIncome: advanceWasIncome,
            pendingOrderID: pendingOrderID, pendingOrderWasExpense: pendingOrderWasExpense,
            cardPostingDate: cardPostingDate
        )
    }
}
