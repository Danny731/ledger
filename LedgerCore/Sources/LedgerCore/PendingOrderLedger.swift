import Foundation

/// 待付订单的值对象：已成立、但实际付款尚未全部完成的消费预约/订单。
public struct PendingOrderRecord: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let totalAmount: Cents
    public let expectedDate: Date?
    public let category: String?
    public let subcategory: String?
    public let account: String?
    public let note: String
    public let createdAt: Date
    public let closedAt: Date?
    public let cancelledAt: Date?

    public init(
        id: String,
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
        self.category = category
        self.subcategory = subcategory
        self.account = account
        self.note = note
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.cancelledAt = cancelledAt
    }
}

public enum PendingOrderStatus: String, Sendable, Equatable {
    case pending, settled, cancelled
}

public struct PendingOrderStatement: Identifiable, Sendable, Equatable {
    public var id: String { order.id }
    public let order: PendingOrderRecord
    public let payments: [LedgerTransaction]

    public init(order: PendingOrderRecord, payments: [LedgerTransaction]) {
        self.order = order
        self.payments = payments
    }

    public var paid: Cents {
        payments.reduce(0) { $0 + PendingOrderLedger.paymentAmount($1) }
    }

    public var status: PendingOrderStatus {
        if order.cancelledAt != nil { return .cancelled }
        if order.closedAt != nil || paid >= order.totalAmount { return .settled }
        return .pending
    }

    public var remaining: Cents {
        status == .pending ? max(0, order.totalAmount - paid) : 0
    }

    public var isPartiallyPaid: Bool { status == .pending && paid > 0 }
    public var isSettled: Bool { status == .settled }
    public var isCancelled: Bool { status == .cancelled }
    public var isManuallyClosed: Bool { order.closedAt != nil && order.cancelledAt == nil }
}

/// 待付订单核心计算口径（方案 A）：未付订单仅做独立记录与提醒，不进余额、支出与净资产。
public enum PendingOrderLedger {
    public static func paymentAmount(_ transaction: LedgerTransaction) -> Cents {
        max(0, transaction.paidAmount - (transaction.refundedAmount ?? 0))
    }

    public static func statements(orders: [PendingOrderRecord], transactions: [LedgerTransaction]) -> [PendingOrderStatement] {
        let grouped = Dictionary(grouping: transactions.compactMap { bill -> (id: String, bill: LedgerTransaction)? in
            guard bill.kind == .expense, let orderID = bill.pendingOrderID else { return nil }
            return (orderID, bill)
        }, by: \.id)

        let built = orders.map { order in
            let payments = grouped[order.id, default: []].map(\.bill).sorted {
                ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id)
            }
            return PendingOrderStatement(order: order, payments: payments)
        }

        return built.sorted(by: sortOrder)
    }

    public static func totalPending(_ statements: [PendingOrderStatement]) -> Cents {
        statements.reduce(0) { $0 + $1.remaining }
    }

    public static func eligibleExpenses(_ bills: [LedgerTransaction], asOf now: Date) -> [LedgerTransaction] {
        bills.filter {
            $0.kind == .expense
                && $0.account != nil
                && $0.pendingOrderID == nil
                && $0.date <= now
                && !$0.isPending(asOf: now)
                && paymentAmount($0) > 0
        }.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
    }

    private static func sortOrder(_ lhs: PendingOrderStatement, _ rhs: PendingOrderStatement) -> Bool {
        let rank: (PendingOrderStatus) -> Int = { status in
            switch status {
            case .pending: 0
            case .settled: 1
            case .cancelled: 2
            }
        }
        let lr = rank(lhs.status)
        let rr = rank(rhs.status)
        if lr != rr { return lr < rr }

        if lhs.status == .pending {
            switch (lhs.order.expectedDate, rhs.order.expectedDate) {
            case let (ld?, rd?):
                if ld != rd { return ld < rd }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            if lhs.order.createdAt != rhs.order.createdAt {
                return lhs.order.createdAt > rhs.order.createdAt
            }
            return lhs.id < rhs.id
        }

        let lhsAnchor = lhs.order.closedAt ?? lhs.order.cancelledAt ?? lhs.payments.first?.date ?? lhs.order.createdAt
        let rhsAnchor = rhs.order.closedAt ?? rhs.order.cancelledAt ?? rhs.payments.first?.date ?? rhs.order.createdAt
        if lhsAnchor != rhsAnchor { return lhsAnchor > rhsAnchor }
        return lhs.id < rhs.id
    }
}
