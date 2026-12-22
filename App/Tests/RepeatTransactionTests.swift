import LedgerCore
import LedgerStore
import XCTest

final class RepeatTransactionTests: XCTestCase {
    private let today = Date(timeIntervalSince1970: 1_800_000_000)
    private let account = AccountState(name: "现金", isLiability: false, excludedFromNetWorth: false)

    func testRepeatingPreloadsRequestedFieldsAndUsesNewEntryDefaults() {
        let old = LedgerTransaction(id: "old", kind: .expense, amount: 1980, fee: 25,
                                    date: today.addingTimeInterval(-86400), sequence: 0,
                                    category: "餐饮", subcategory: "午餐", note: "午餐", tags: ["报销"],
                                    account: account.name, excludedFromStats: true, excludedFromBudget: true,
                                    reimbursable: true, refundedAmount: 100)
        let draft = TransactionEntryPolicy.repeatDraft(from: old, accounts: [account], now: today)
        XCTAssertEqual(draft, TransactionDraft(kind: .expense, amount: 1980, date: today,
                                              category: "餐饮", subcategory: "午餐", note: "午餐", account: account.name))
    }

    func testTransferKeepsActiveSidesAndPromptsForAnUnavailableAccount() {
        let card = AccountState(name: "测试卡", isLiability: true, excludedFromNetWorth: false)
        var retired = card
        retired.isInactive = true
        let old = LedgerTransaction(id: "transfer", kind: .repayment, amount: 100, date: today,
                                    sequence: 0, account: account.name, toAccount: card.name)
        let complete = TransactionEntryPolicy.repeatDraft(from: old, accounts: [account, card], now: today)
        XCTAssertEqual(complete.toAccount, card.name)
        let needsAccount = TransactionEntryPolicy.repeatDraft(from: old, accounts: [account, retired], now: today)
        XCTAssertEqual(needsAccount.account, account.name)
        XCTAssertNil(needsAccount.toAccount)
        XCTAssertNotNil(TransactionEntryPolicy.accountHint(kind: needsAccount.kind, account: needsAccount.account,
                                                           toAccount: needsAccount.toAccount, original: nil))
        XCTAssertEqual(TransactionKind.allCases.filter { !TransactionEntryPolicy.canRepeat($0) },
                       [.refund, .openingBalance, .adjustment, .reimbursement, .loanRecovery, .advanceRecovery])
    }
}
