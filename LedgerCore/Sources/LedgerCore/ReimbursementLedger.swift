import Foundation

/// 同一报销单内按原支出时间依次冲减，每笔最多冲减扣除退款后的实付。
public enum ReimbursementLedger {
    public static func applyingReceipts(to transactions: [LedgerTransaction]) -> [LedgerTransaction] {
        let amounts = receivedByClaim(transactions)
        guard !amounts.isEmpty else { return transactions }
        var remaining = amounts
        let expenses = transactions.indices.filter {
            let bill = transactions[$0]
            return bill.kind == .expense && bill.reimbursementClaimID != nil
        }.sorted {
            let lhs = transactions[$0], rhs = transactions[$1]
            return (lhs.date, lhs.sequence, lhs.id) < (rhs.date, rhs.sequence, rhs.id)
        }
        var result = transactions
        for index in expenses {
            let bill = transactions[index]
            guard let claimID = bill.reimbursementClaimID, let available = remaining[claimID] else { continue }
            let applied = min(available, max(0, bill.paidAmount - (bill.refundedAmount ?? 0)))
            result[index].reimbursedAmount = applied
            remaining[claimID] = available - applied
        }
        return result
    }

    public static func receivedByClaim(_ transactions: [LedgerTransaction]) -> [String: Cents] {
        var amounts: [String: Cents] = [:]
        for bill in transactions where bill.kind == .reimbursement {
            if let claimID = bill.reimbursementClaimID { amounts[claimID, default: 0] += bill.amount }
        }
        return amounts
    }
}
