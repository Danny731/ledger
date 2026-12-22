import Foundation

public struct CheckpointResult: Sendable, Equatable {
    public var checkpoint: BalanceCheckpoint
    public var actualBefore: Cents
    public var actualAfter: Cents

    public var passed: Bool {
        actualBefore == checkpoint.expectedBefore && actualAfter == checkpoint.expectedAfter
    }
}

public struct ReplayReport: Sendable, Equatable {
    public var balances: [String: Cents]
    public var checkpoints: [CheckpointResult]
    /// 不计入净资产的账户。它们的余额仍在 `balances` 里。
    public var excludedFromNetWorth: Set<String> = []

    public var loanReceivable: Cents = 0
    public var advanceReceivable: Cents = 0
    public var receivable: Cents { loanReceivable + advanceReceivable }

    /// 待收款作为独立资产，不能再写入付款账户。
    public var netWorth: Cents {
        balances.filter { !excludedFromNetWorth.contains($0.key) }.values.reduce(0, +) + receivable
    }

    /// 不计入净资产的账户余额之和。
    public var excludedBalance: Cents {
        balances.filter { excludedFromNetWorth.contains($0.key) }.values.reduce(0, +)
    }

    public var allCheckpointsPassed: Bool { checkpoints.allSatisfy(\.passed) }
}

/// 按时间顺序重放全部账单，得到各账户余额，并与余额快照对账。
/// 顺序：先按时间，同一时间靠 sequence 区分先后（新记的账单序号取全局最大 + 1，
/// 追溯补记的账单按它自己的时间插入，序号只作同时间的稳定次序）。
public enum LedgerReplay {
    public static func run(
        transactions: [LedgerTransaction], checkpoints: [BalanceCheckpoint] = [], excludedFromNetWorth: Set<String> = [],
        asOf now: Date = .distantFuture
    ) -> ReplayReport {
        let pending = Dictionary(grouping: checkpoints, by: \.sequence)
        var balances: [String: Cents] = [:]
        var results: [CheckpointResult] = []

        for transaction in transactions.sorted(by: { ($0.date, $0.sequence) < ($1.date, $1.sequence) }) {
            guard transaction.effectiveDate <= now else { continue }
            let due = pending[transaction.sequence] ?? []
            let before = due.map { balances[$0.account, default: 0] }

            for (account, delta) in transaction.balanceDeltas {
                balances[account, default: 0] += delta
            }

            for (checkpoint, actualBefore) in zip(due, before) {
                results.append(.init(checkpoint: checkpoint, actualBefore: actualBefore, actualAfter: balances[checkpoint.account, default: 0]))
            }
        }
        let loans = LoanLedger.statements(transactions, asOf: now)
        let advances = AdvanceLedger.statements(transactions, asOf: now)
        return ReplayReport(balances: balances, checkpoints: results, excludedFromNetWorth: excludedFromNetWorth,
                            loanReceivable: loans.reduce(0) { $0 + $1.outstanding },
                            advanceReceivable: advances.reduce(0) { $0 + $1.outstanding })
    }
}
