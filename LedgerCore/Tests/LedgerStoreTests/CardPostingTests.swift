import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct CardPostingTests {
    private let service = CardPostingService()
    private let edit = EditingService()
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private func day(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }
    private var now: Date { day(4, 8, 12) }

    private func database() throws -> ModelContext {
        let container = try ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self,
                                           Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self,
                                           PendingOrder.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let db = ModelContext(container)
        let card = Account(name: "卡", isLiability: true)
        card.creditStatementDay = 7
        db.insert(card)
        db.insert(Account(name: "现金"))
        db.insert(Transaction(id: "meal", kind: .expense, amount: 6_000, date: day(3, 7, 20),
                              sequence: 1, category: "餐饮", account: card, refundedAmount: 250))
        db.insert(Transaction(id: "return", kind: .refund, amount: 250, date: day(3, 7, 22),
                              sequence: 2, account: card))
        db.insert(Transaction(id: "travel", kind: .expense, amount: 2_000, date: day(4, 6, 17),
                              sequence: 3, effectiveDate: day(4, 7, 10), account: card))
        try db.save()
        return db
    }

    private func reload(_ db: ModelContext) throws -> [LedgerTransaction] {
        try LibraryService().loadTransactions(from: db.container)
    }

    @Test func nextUsesEachOriginalPeriodAndCanRevertOneOrAll() throws {
        let db = try database()
        let before = try reload(db)
        let ids = Set(before.map(\.id))
        try service.apply(ids, account: "卡", target: .next, asOf: now, in: db)
        let adjusted = try reload(db)
        #expect(adjusted.map(\.cardPostingDate) == [day(3, 8), day(3, 8), day(4, 8)])
        #expect(adjusted.map(\.date) == before.map(\.date))
        #expect(adjusted.map(\.effectiveDate) == before.map(\.effectiveDate))
        #expect(LedgerStats.monthly(adjusted, calendar: calendar) == LedgerStats.monthly(before, calendar: calendar))
        #expect(LedgerReplay.run(transactions: adjusted, asOf: now) == LedgerReplay.run(transactions: before, asOf: now))
        try service.apply(ids, account: "卡", target: .next, asOf: now, in: db)
        #expect(try reload(db) == adjusted)
        try service.apply(["return"], account: "卡", target: .automatic, asOf: now, in: db)
        let partial = try reload(db)
        #expect(partial.map(\.cardPostingDate) == [day(3, 8), nil, day(4, 8)])
        try service.apply(ids, account: "卡", target: .automatic, asOf: now, in: db)
        #expect(try reload(db) == before)
    }

    @Test func postedDaysUseBeijingMidnightAndValidateAllBeforeWriting() throws {
        let db = try database()
        let before = try reload(db)
        #expect(throws: CardPostingService.Problem.invalidDate) {
            try service.apply(["meal", "travel"], account: "卡", target: .posted(day(4, 6, 23)), asOf: now, in: db)
        }
        #expect(!db.hasChanges)
        #expect(try reload(db) == before)
        try service.apply(["travel"], account: "卡", target: .posted(day(4, 7, 1)), asOf: now, in: db)
        let posted = try reload(db)
        #expect(posted.last?.cardPostingDate == day(4, 7))
        let target = CardPostingService.Target.posted(day(5, 2, 21))
        let preview = try target.postingDate(for: before[2], dayOfMonth: 7, calendar: calendar)
        try service.apply(["travel"], account: "卡", target: target, asOf: now, in: db)
        #expect(preview == day(5, 2))
        #expect(try reload(db).last?.cardPostingDate == preview)
        #expect(try reload(db).last?.isPending(asOf: now) == false)
    }

    @Test func ineligibleRowsAndMissingIDsDoNotPartiallyUpdate() throws {
        let db = try database()
        let card = try #require(try db.fetch(FetchDescriptor<Account>()).first { $0.name == "卡" })
        let other = Account(name: "另一张卡", isLiability: true)
        other.creditStatementDay = 7
        db.insert(other)
        db.insert(Transaction(id: "other", kind: .expense, amount: 150, date: now, sequence: 4, account: other))
        db.insert(Transaction(id: "later", kind: .expense, amount: 200, date: now, sequence: 5,
                              effectiveDate: day(4, 9), account: card))
        db.insert(Transaction(id: "income", kind: .income, amount: 500, date: now, sequence: 6, account: card))
        db.insert(Transaction(id: "pay", kind: .repayment, amount: 500, date: now, sequence: 7, toAccount: card))
        try db.save()
        let plan = try edit.addInstallment(.init(kind: .expense, amount: 500, date: now, account: "卡"),
                                           installment: .init(periodCount: 2, feePerPeriod: 0), into: db)
        let before = try reload(db)
        #expect(CardPostingService.eligible(before, account: "卡", asOf: now).map(\.id) == ["travel", "return", "meal"])
        for id in ["other", "later", "income", "pay", "missing", plan[0].id, plan[1].id] {
            #expect(throws: CardPostingService.Problem.invalidSelection) {
                try service.apply(["meal", id], account: "卡", target: .next, asOf: now, in: db)
            }
        }
        #expect(throws: CardPostingService.Problem.invalidSelection) {
            try service.apply([], account: "卡", target: .next, asOf: now, in: db)
        }
        #expect(!db.hasChanges)
        #expect(try reload(db) == before)
    }

    @Test func rejectsNonLiabilityOrMissingStatementDay() throws {
        let db = try database()
        try edit.setCreditStatementDay(nil, for: "卡", into: db)
        #expect(throws: CardPostingService.Problem.invalidCard) {
            try service.apply(["meal"], account: "卡", target: .next, asOf: now, in: db)
        }
        try edit.setCreditStatementDay(7, for: "卡", into: db)
        try edit.setAccount("卡", isLiability: false, into: db)
        #expect(throws: CardPostingService.Problem.invalidCard) {
            try service.apply(["meal"], account: "卡", target: .next, asOf: now, in: db)
        }
        #expect(try reload(db).allSatisfy { $0.cardPostingDate == nil })
    }

    @Test func failedSaveRollsBackBatchIncludingPreviousOverride() throws {
        enum Failure: Error { case save }
        let db = try database()
        try service.apply(["meal"], account: "卡", target: .next, asOf: now, in: db)
        let before = try reload(db)
        db.autosaveEnabled = true
        let failing = CardPostingService(saveChanges: { _ in throw Failure.save })
        #expect(throws: Failure.self) {
            try failing.apply(["meal", "return"], account: "卡", target: .posted(day(4, 2)), asOf: now, in: db)
        }
        #expect(db.autosaveEnabled && !db.hasChanges)
        #expect(try LibraryService().loadTransactions(from: db) == before)
        #expect(try reload(db) == before)
    }

    @Test func editingNotePreservesPostingButChangingKindAccountOrDateClearsIt() throws {
        let db = try database()
        try service.apply(["meal", "return", "travel"], account: "卡", target: .next, asOf: now, in: db)
        let bills = try reload(db)
        var meal = TransactionDraft(from: bills[0])
        meal.note = "补充说明"
        try edit.updateTransaction("meal", with: meal, asOf: now, into: db)
        #expect(try reload(db).first?.cardPostingDate == day(3, 8))
        meal.date = day(3, 2)
        try edit.updateTransaction("meal", with: meal, asOf: now, into: db)
        var refund = TransactionDraft(from: bills[1])
        refund.kind = .income
        try edit.updateTransaction("return", with: refund, asOf: now, into: db)
        var travel = TransactionDraft(from: bills[2])
        travel.account = "现金"
        try edit.updateTransaction("travel", with: travel, asOf: now, into: db)
        #expect(try reload(db).allSatisfy { $0.cardPostingDate == nil })
    }
}
