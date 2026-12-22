import Foundation

public enum TransactionKind: String, Sendable, Codable, CaseIterable {
    /// 普通支出
    case expense
    /// 普通收入
    case income
    /// 账户间转账
    case transfer
    /// 信用账户还款（转账的一种，不计入收支）
    case repayment
    /// 退款（资金流入，对应某笔已退款的支出）
    case refund
    /// 借出
    case lend
    /// 借入
    case borrow
    /// 账户初始余额
    case openingBalance
    /// 手动修改账户余额产生的调整
    case adjustment
    /// 公司或其他报销方实际打入账户的款项。
    case reimbursement
    /// 收回已借出的本金。
    case loanRecovery
    case advanceRecovery

    /// 是否按「转出账户 → 转入账户」记账。
    public var isTransferLike: Bool {
        switch self {
        case .transfer, .repayment, .openingBalance, .adjustment: true
        case .expense, .income, .refund, .lend, .borrow, .reimbursement, .loanRecovery, .advanceRecovery: false
        }
    }

    /// 非转账类账单的资金方向：true 为流出。
    public var isOutflow: Bool {
        self == .expense || self == .lend
    }

    /// 可在记一笔中单独填写付款方的手续费、优惠或实际扣款。
    public var supportsPaymentAdjustment: Bool {
        isOutflow || self == .transfer || self == .repayment
    }

    /// 是否计入收支统计（报表、预算）。
    public var countsAsIncomeOrExpense: Bool {
        self == .expense || self == .income
    }
}

public struct LedgerTransaction: Sendable, Equatable, Identifiable, Codable {
    /// 由来源行内容生成的稳定指纹，重复导入时用于去重。
    public var id: String
    public var kind: TransactionKind
    /// 账单金额（原价），恒为非负。
    public var amount: Cents
    /// 手续费，带符号：正数为多付的手续费，负数为优惠。实付 = amount + fee。
    public var fee: Cents
    public var date: Date
    /// 生效日期；晚于 date 的部分是排期（分期待还）。等于 date 表示普通账单。
    public var effectiveDate: Date
    /// 时间先后顺序，0 为最早。同一分钟内的账单靠它排序。
    public var sequence: Int
    public var category: String?
    public var subcategory: String?
    public var note: String
    public var tags: [String]
    /// 收支账户；转账类账单中为转出账户。
    public var account: String?
    /// 转账类账单的转入账户。
    public var toAccount: String?
    public var excludedFromStats: Bool
    public var excludedFromBudget: Bool
    public var reimbursable: Bool
    /// 这笔支出已退款的金额；未退款为 nil。
    public var refundedAmount: Cents?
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
    /// 手动指定的信用卡计入日。仅决定账单周期，不参与余额重放或自然月统计。
    public var cardPostingDate: Date?
    /// 从同组已生效到账账单计算的分摊额。
    public var reimbursedAmount: Cents?
    public var book: String?

    public init(
        id: String, kind: TransactionKind, amount: Cents, fee: Cents = 0, date: Date, sequence: Int,
        effectiveDate: Date? = nil,
        category: String? = nil, subcategory: String? = nil, note: String = "", tags: [String] = [],
        account: String? = nil, toAccount: String? = nil,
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
        self.kind = kind
        self.amount = amount
        self.fee = fee
        self.date = date
        self.effectiveDate = effectiveDate ?? date
        self.sequence = sequence
        self.category = category
        self.subcategory = subcategory
        self.note = note
        self.tags = tags
        self.account = account
        self.toAccount = toAccount
        self.excludedFromStats = excludedFromStats
        self.excludedFromBudget = excludedFromBudget
        self.reimbursable = reimbursable
        self.refundedAmount = refundedAmount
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
        self.book = book
    }

    /// 默认按原交易与生效时间中较晚者确定归属。还款、转账仍使用原日期。
    public var cardPeriodDate: Date {
        if kind == .expense || kind == .refund, let cardPostingDate { return cardPostingDate }
        return max(date, effectiveDate)
    }

    /// 实际支付金额。
    public var paidAmount: Cents { amount + fee }

    public var netExpense: Cents {
        paidAmount - (refundedAmount ?? 0) - (reimbursedAmount ?? 0) - (advanceAmount ?? 0) + (advanceWaived ?? 0)
    }

    /// 免收可撤销，商家退款不能占用原垫付本金。
    public var refundableAmount: Cents {
        let remaining = amount - (refundedAmount ?? 0)
        return advanceAmount == nil ? remaining : min(remaining, netExpense - (advanceWaived ?? 0))
    }

    /// 缺少付款账户的关联排期在登记还款之前一直待还。
    public var awaitsInstallmentPayment: Bool {
        isInstallmentSchedule && installmentPaymentID == nil
    }

    /// 排期只跟踪期数，实际资金变动由关联的信用卡还款记录承担。
    public var isInstallmentSchedule: Bool {
        kind == .repayment && installmentPurchaseID != nil && account == nil
    }

    public var isBilledInstallment: Bool {
        isInstallmentSchedule && (installmentBilledDate != nil || installmentPaymentID != nil)
    }

    public var isPending: Bool { isPending(asOf: .now) }

    public func isPending(asOf now: Date) -> Bool { awaitsInstallmentPayment || (!isInstallmentSchedule && effectiveDate > now) }

    /// 只保留已生效的账单（余额重放、统计的统一入口）。
    public static func effectiveOnly(_ transactions: [LedgerTransaction], asOf now: Date = .now) -> [LedgerTransaction] {
        ReimbursementLedger.applyingReceipts(to: transactions.filter { !$0.isInstallmentSchedule && !$0.isPending(asOf: now) })
    }

    /// 这笔账单对各账户余额的影响。
    /// 手续费/优惠只作用在付款一方：转入方始终收到 `amount`。
    public var balanceDeltas: [(account: String, delta: Cents)] {
        guard !isInstallmentSchedule else { return [] }
        var deltas: [(account: String, delta: Cents)] = []
        if kind.isTransferLike {
            if let account { deltas.append((account, -paidAmount)) }
            if let toAccount { deltas.append((toAccount, amount)) }
        } else if let account {
            deltas.append((account, kind.isOutflow ? -paidAmount : amount))
        }
        return deltas
    }
}

public enum CategoryFlow: String, Sendable, Codable {
    case expense, income
}

public struct ImportedCategory: Sendable, Equatable {
    public var flow: CategoryFlow
    public var name: String
    /// 子分类，按使用次数从多到少。
    public var subcategories: [String]
    public var usageCount: Int
}

public struct ImportedAccount: Sendable, Equatable {
    public var name: String
    /// 来自「资产初始化」账单；负数表示初始欠款。
    public var openingBalance: Cents?
    /// 推断值：初始余额为负，或曾作为还款的转入账户。导出文件里没有账户类型。
    public var isLiability: Bool
    /// 余额照常记录，但不计入净资产。导出文件里没有这个设置，由导入时指定。
    public var excludedFromNetWorth: Bool
    public var transactionCount: Int
}
