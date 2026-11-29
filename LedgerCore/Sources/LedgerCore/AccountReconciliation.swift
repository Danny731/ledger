/// 账户的余额按账簿符号表示，负数为欠款。差额为实际余额减去账面余额。
public struct AccountReconciliation: Equatable, Sendable {
    public let bookBalance: Cents
    public let actualBalance: Cents
    public let difference: Cents

    public init?(bookBalance: Cents, actualBalance: Cents) {
        let (difference, overflow) = actualBalance.subtractingReportingOverflow(bookBalance)
        // 单边账单用非负的 Int 金额记录差额的绝对值。
        guard !overflow, difference != .min else { return nil }
        self.bookBalance = bookBalance
        self.actualBalance = actualBalance
        self.difference = difference
    }
}
