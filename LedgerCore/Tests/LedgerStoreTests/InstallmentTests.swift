import Foundation
import LedgerCore
import SwiftData
import Testing

@testable import LedgerStore

private let installmentFixture = """
收支类型,账单类型,金额,手续费,不计收支,不计预算,分类,子分类,记账日期,备注信息,标签,报销状态,退款状态,退款金额,账本名称,账户名称,转入账户名称,借款账户名称
其他,转账,500,,否,否,内部转账,,2026-3-1 8:00,【资产初始化】初期余额-500.0,,否,否,,,信用卡,
其他,转账,1000,,否,否,内部转账,,2026-3-1 8:00,【资产初始化】初期余额1000.0,,否,否,,,,储蓄卡,
收入,普通收支,8000,,否,否,职业收入,薪资,2026-3-1 9:00,,,否,否,,,储蓄卡,,
"""

private func makeContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    return try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self, configurations: configuration
    )
}

private var beijingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = XiaoqingImporter.exportTimeZone
    return calendar
}

@Suite struct InstallmentTests {
    @Test func generatesPurchaseAndScheduledRepayments() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        try LibraryService().importResult(
            try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container
        )

        // 3-10 用信用卡分 3 期买 1000 元，每期手续费 5 元，从储蓄卡还。
        let date = beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        let draft = TransactionDraft(
            kind: .expense, amount: 100_000, date: date, category: "购物", note: "手机",
            account: "信用卡"
        )
        let created = try EditingService().addInstallment(
            draft, installment: .init(periodCount: 3, feePerPeriod: 500, repaymentAccount: "储蓄卡"), into: context
        )

        // 1 笔全额支出 + 3 笔排期还款。
        #expect(created.count == 4)
        #expect(created[0].transactionKind == .expense)
        #expect(created[0].amount == 100_000)
        #expect(created[0].effectiveDate == created[0].date)  // 购买即刻生效

        let repayments = created.dropFirst()
        #expect(repayments.allSatisfy { $0.transactionKind == .repayment })
        #expect(repayments.allSatisfy { $0.installmentPurchaseID == created[0].id })
        // 每期本金 333.34 / 333.33 / 333.33（1000/3 = 333.33 余 1 分补首期）+ 手续费 5。
        #expect(repayments.map(\.amount) == [33_334, 33_333, 33_333])
        #expect(repayments.allSatisfy { $0.fee == 500 })
        // 还款日：4-10、5-10、6-10。
        let dueDates = repayments.map { beijingCalendar.dateComponents([.year, .month, .day], from: $0.effectiveDate) }
        #expect(dueDates.map(\.month) == [4, 5, 6])
        #expect(dueDates.allSatisfy { $0.day == 10 })

        let backup = BackupService()
        let document = try BackupCodec.decode(BackupCodec.encode(backup.exportDocument(from: context)))
        let restored = ModelContext(try makeContainer())
        try backup.restore(document, into: restored)
        let bills = try LibraryService().loadTransactions(from: restored)
        let plan = try #require(InstallmentLedger.plans(bills).first)
        #expect(plan.purchase.id == created[0].id)
        #expect(plan.pending(asOf: plan.repayments[0].effectiveDate).count == 2)
        #expect(InstallmentLedger.legacyRepayments(bills).isEmpty)

        try EditingService().deleteTransaction(plan.id, into: restored)
        let detached = try LibraryService().loadTransactions(from: restored)
        #expect(InstallmentLedger.plans(detached).isEmpty)
        #expect(InstallmentLedger.legacyRepayments(detached).count == 3)
    }

    @Test func pendingRepaymentsStayOutOfBalanceAndStats() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        try LibraryService().importResult(
            try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container
        )
        let date = beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let draft = TransactionDraft(kind: .expense, amount: 100_000, date: date, category: "购物", account: "信用卡")
        _ = try EditingService().addInstallment(
            draft, installment: .init(periodCount: 3, feePerPeriod: 0, repaymentAccount: "储蓄卡"), into: context
        )

        // 假设「现在」是 3-11：只有购买生效。
        let now = beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: 11))!
        let all = try LibraryService().loadTransactions(from: context)
        let effective = LedgerTransaction.effectiveOnly(all, asOf: now)
        #expect(effective.count == 4)  // 3 笔导入 + 1 笔购买
        let report = LedgerReplay.run(transactions: effective)
        // 信用卡：-500 - 1000 = -1500（额度全额占用）；储蓄卡 9000。
        #expect(report.balances["信用卡"] == -150_000)
        #expect(report.balances["储蓄卡"] == 900_000)

        // 「现在」推进到 4-10 之后：首期还款生效。
        let afterFirst = beijingCalendar.date(from: DateComponents(year: 2026, month: 4, day: 11))!
        let effectiveLater = LedgerTransaction.effectiveOnly(all, asOf: afterFirst)
        let reportLater = LedgerReplay.run(transactions: effectiveLater)
        #expect(reportLater.balances["信用卡"] == -150_000 + 33_334)
        #expect(reportLater.balances["储蓄卡"] == 900_000 - 33_334)

        // 月支出：3 月含全额 1000；4 月只含手续费（此处 0），还款本金不计。
        let march = LedgerStats.monthly(effectiveLater, calendar: beijingCalendar).first { $0.month == 3 }
        let april = LedgerStats.monthly(effectiveLater, calendar: beijingCalendar).first { $0.month == 4 }
        #expect(march?.expense == 100_000)
        #expect(april?.expense == 0)
    }

    @Test func rejectsInstallmentOnAssetAccountOrBadRepaymentAccount() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        try LibraryService().importResult(
            try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container
        )
        let date = beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!

        #expect(throws: EditingService.InstallmentError.notALiabilityAccount("储蓄卡")) {
            try EditingService().addInstallment(
                TransactionDraft(kind: .expense, amount: 1_000, date: date, account: "储蓄卡"),
                installment: .init(periodCount: 3, feePerPeriod: 0, repaymentAccount: "信用卡"), into: context
            )
        }
        #expect(throws: EditingService.InstallmentError.invalidRepaymentAccount("信用卡")) {
            try EditingService().addInstallment(
                TransactionDraft(kind: .expense, amount: 1_000, date: date, account: "信用卡"),
                installment: .init(periodCount: 3, feePerPeriod: 0, repaymentAccount: "信用卡"), into: context
            )
        }
    }

    @Test func linkedPurchaseAndPaymentDatesCanBeCorrectedAcrossMonths() throws {
        let context = ModelContext(try makeContainer())
        let editing = EditingService()
        let library = LibraryService()
        try library.importResult(try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: context)
        func date(_ month: Int, _ day: Int) -> Date {
            beijingCalendar.date(from: DateComponents(year: 2026, month: month, day: day))!
        }
        var purchase = TransactionDraft(kind: .expense, amount: 90_000, date: date(4, 5), account: "信用卡")
        let rows = try editing.addInstallment(purchase, installment: .init(periodCount: 3, feePerPeriod: 0), into: context)
        var payment = TransactionDraft(kind: .repayment, amount: 30_000, fee: 100, date: date(5, 10),
                                       account: "储蓄卡", toAccount: "信用卡")
        let paymentID = try editing.addTransaction(payment, into: context).id
        try editing.linkInstallmentPayment(rows[1].id, to: paymentID, asOf: date(5, 15), into: context)

        purchase.date = date(3, 28)
        try editing.updateTransaction(rows[0].id, with: purchase, asOf: date(5, 15), into: context)
        payment.date = date(4, 30)
        try editing.updateTransaction(paymentID, with: payment, asOf: date(5, 15), into: context)
        let updated = try library.loadTransactions(from: context)
        let plan = try #require(InstallmentLedger.plans(updated).first)
        #expect(plan.purchase.date == date(3, 28))
        #expect(plan.purchase.effectiveDate == date(3, 28))
        #expect(plan.repayments[0].date == date(5, 5))
        #expect(plan.repayments[0].installmentPaymentID == paymentID)
        #expect(updated.first(where: { $0.id == paymentID })?.effectiveDate == date(4, 30))
        let summary = LedgerStats.monthly(LedgerTransaction.effectiveOnly(updated, asOf: date(5, 15)),
                                          calendar: beijingCalendar)
        #expect(summary.first(where: { $0.month == 3 })?.expense == 90_000)
        #expect(summary.first(where: { $0.month == 4 })?.expense == 100)

        purchase.date = date(5, 1)
        #expect(throws: EditingService.InstallmentError.invalidPurchaseDate) {
            try editing.updateTransaction(rows[0].id, with: purchase, asOf: date(5, 15), into: context)
        }
        for invalid in [date(3, 27), date(5, 16)] {
            payment.date = invalid
            #expect(throws: EditingService.InstallmentError.invalidLinkedPaymentDate) {
                try editing.updateTransaction(paymentID, with: payment, asOf: date(5, 15), into: context)
            }
        }
        #expect(try library.loadTransactions(from: context) == updated)
    }

    @Test func unassignedPeriodsWaitPastDueAndSharePostedCardPayment() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let library = LibraryService()
        let editing = EditingService()
        try library.importResult(try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container)
        try editing.addAccount(name: "现金", isLiability: false, into: context)
        let purchaseDate = beijingCalendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let now = beijingCalendar.date(from: DateComponents(year: 2026, month: 7, day: 1))!
        let draft = TransactionDraft(kind: .expense, amount: 100_000, date: purchaseDate, account: "信用卡")
        let created = try editing.addInstallment(draft, installment: .init(periodCount: 3, feePerPeriod: 500), into: context)
        let backup = try BackupCodec.decode(BackupCodec.encode(BackupService().exportDocument(from: context)))
        let restored = ModelContext(try makeContainer())
        try BackupService().restore(backup, into: restored)
        let original = try library.loadTransactions(from: restored)
        let plan = try #require(InstallmentLedger.plans(original).first)
        #expect(plan.pending(asOf: now).count == 3)
        #expect(plan.repayments.allSatisfy { $0.account == nil })
        #expect(LedgerReplay.run(transactions: LedgerTransaction.effectiveOnly(original, asOf: now)).balances["信用卡"] == -150_000)

        let first = plan.repayments[0].id
        let second = plan.repayments[1].id
        let payment = try editing.addTransaction(.init(kind: .repayment, amount: 70_000, fee: 200, date: now,
                                                        account: "储蓄卡", toAccount: "信用卡"), into: restored)
        let before = try library.loadTransactions(from: restored)
        try editing.linkInstallmentPayment(first, to: payment.id, asOf: now, into: restored)
        try editing.linkInstallmentPayment(second, to: payment.id, asOf: now, into: restored)
        #expect(throws: EditingService.InstallmentError.linkedBill) {
            try editing.linkInstallmentPayment(first, to: payment.id, asOf: now, into: restored)
        }
        #expect(throws: EditingService.InstallmentError.ineligiblePayment) {
            try editing.linkInstallmentPayment(plan.repayments[2].id, to: payment.id, asOf: now, into: restored)
        }
        let updated = try library.loadTransactions(from: restored)
        #expect(updated.count == before.count)
        let effective = LedgerTransaction.effectiveOnly(updated, asOf: now)
        #expect(effective == LedgerTransaction.effectiveOnly(before, asOf: now))
        let balances = LedgerReplay.run(transactions: effective).balances
        #expect(balances["信用卡"] == -80_000)
        #expect(balances["储蓄卡"] == 829_800)
        let july = LedgerStats.monthly(effective, calendar: beijingCalendar).first { $0.month == 7 }
        #expect(july?.expense == 200)
        #expect(InstallmentLedger.plans(updated).first?.pending(asOf: now).count == 1)

        let linked = try BackupCodec.decode(BackupCodec.encode(BackupService().exportDocument(from: restored)))
        try BackupService().replaceLibrary(with: linked, in: restored)
        #expect(try library.loadTransactions(from: restored) == updated)
        try editing.unlinkInstallmentPayment(first, into: restored)
        #expect(InstallmentLedger.plans(try library.loadTransactions(from: restored)).first?.pending(asOf: now).count == 2)
        try editing.deleteTransaction(payment.id, into: restored)
        #expect(InstallmentLedger.plans(try library.loadTransactions(from: restored)).first?.pending(asOf: now).count == 3)
        try editing.deleteTransaction(created[0].id, into: restored)
        #expect(InstallmentLedger.plans(try library.loadTransactions(from: restored)).isEmpty)
    }

    @Test func manualAndBatchBillingValidateDatesAndPersistAcrossBackup() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let library = LibraryService()
        let editing = EditingService()
        try library.importResult(try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container)

        let oct20 = beijingCalendar.date(from: DateComponents(year: 2026, month: 10, day: 20, hour: 12))!
        let nov09 = beijingCalendar.date(from: DateComponents(year: 2026, month: 11, day: 9))!
        let oct19 = beijingCalendar.date(from: DateComponents(year: 2026, month: 10, day: 19))!

        let firstPlan = try editing.addInstallment(
            TransactionDraft(kind: .expense, amount: 60_000, date: oct20, note: "分期A", account: "信用卡"),
            installment: .init(periodCount: 3, feePerPeriod: 0), into: context
        )
        #expect(firstPlan[1].installmentBilledDate == beijingCalendar.startOfDay(for: oct20))
        #expect(firstPlan[2].installmentBilledDate == nil)

        let secondPlan = try editing.addInstallment(
            TransactionDraft(kind: .expense, amount: 30_000, date: oct20, note: "分期B", account: "信用卡"),
            installment: .init(periodCount: 2, feePerPeriod: 0, billFirstPeriodImmediately: false), into: context
        )
        #expect(secondPlan[1].installmentBilledDate == nil)

        // Batch candidates pick the earliest unbilled period for each plan on 信用卡.
        let candidates = InstallmentLedger.nextUnbilledPeriods(
            for: "信用卡", in: try library.loadTransactions(from: context)
        )
        #expect(candidates.map(\.id) == [secondPlan[1].id, firstPlan[2].id])

        // Rejects date earlier than purchase day atomically across batch.
        #expect(throws: EditingService.InstallmentError.invalidBilledDate) {
            try editing.billInstallmentPeriods([firstPlan[2].id, secondPlan[1].id], on: oct19, into: context)
        }
        #expect(try library.loadTransactions(from: context).first { $0.id == firstPlan[2].id }?.installmentBilledDate == nil)

        try editing.billInstallmentPeriods([firstPlan[2].id, secondPlan[1].id], on: nov09, into: context)
        let afterBatch = try library.loadTransactions(from: context)
        #expect(afterBatch.first { $0.id == firstPlan[2].id }?.installmentBilledDate == nov09)
        #expect(afterBatch.first { $0.id == secondPlan[1].id }?.installmentBilledDate == nov09)

        // Round-trips through v12 backup.
        let doc = try BackupCodec.decode(BackupCodec.encode(BackupService().exportDocument(from: context)))
        #expect(doc.version == BackupDocument.currentVersion)
        let restored = ModelContext(try makeContainer())
        try BackupService().replaceLibrary(with: doc, in: restored)
        #expect(try library.loadTransactions(from: restored) == afterBatch)

        // Can clear billed date when needed.
        try editing.setInstallmentBilledDate(firstPlan[2].id, date: nil, into: restored)
        #expect(try library.loadTransactions(from: restored).first { $0.id == firstPlan[2].id }?.installmentBilledDate == nil)
    }

    @Test func editingInstallmentPeriodAmountUpdatesSelectedAndOptionalSubsequentUnbilled() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let library = LibraryService()
        let editing = EditingService()
        try library.importResult(try XiaoqingImporter().importCSV(installmentFixture), confirmations: [], into: container)
        context.insert(Account(name: "还款借记卡", isLiability: false, sortOrder: 99))
        try context.save()

        let oct20 = beijingCalendar.date(from: DateComponents(year: 2026, month: 10, day: 20, hour: 12))!
        let nov09 = beijingCalendar.date(from: DateComponents(year: 2026, month: 11, day: 9))!

        let created = try editing.addInstallment(
            TransactionDraft(kind: .expense, amount: 80_000, date: oct20, note: "测试改额", account: "信用卡"),
            installment: .init(periodCount: 4, feePerPeriod: 0), into: context
        )
        let purchaseID = created[0].id
        let p1 = created[1].id
        let p2 = created[2].id
        let p3 = created[3].id
        let p4 = created[4].id

        // Rejects negative principal, negative total, or non-schedule target.
        #expect(throws: EditingService.InstallmentError.invalidPeriodAmount) {
            try editing.updateInstallmentPeriodAmount(p2, amount: -100, fee: 0, into: context)
        }
        #expect(throws: EditingService.InstallmentError.invalidPeriodAmount) {
            try editing.updateInstallmentPeriodAmount(p2, amount: 1_000, fee: -2_000, into: context)
        }
        #expect(throws: EditingService.InstallmentError.linkedBill) {
            try editing.updateInstallmentPeriodAmount(purchaseID, amount: 1_000, fee: 0, into: context)
        }

        // Linked payment capacity is enforced when updating a linked period.
        let payment = try editing.addTransaction(
            TransactionDraft(kind: .repayment, amount: 25_000, date: oct20, note: "还款", account: "还款借记卡", toAccount: "信用卡"),
            into: context
        )
        try editing.linkInstallmentPayment(p1, to: payment.id, asOf: nov09, into: context)
        #expect(throws: EditingService.InstallmentError.linkedPayment) {
            try editing.updateInstallmentPeriodAmount(p1, amount: 25_000, fee: 100, into: context)
        }
        try editing.updateInstallmentPeriodAmount(p1, amount: 22_000, fee: 2_000, into: context)

        // Mark period 3 billed so subsequent sync skips it while still updating period 4.
        try editing.setInstallmentBilledDate(p3, date: nov09, into: context)
        try editing.updateInstallmentPeriodAmount(p2, amount: 18_500, fee: 350, applyToSubsequentUnbilled: true, into: context)

        let bills = try library.loadTransactions(from: context)
        let byID = Dictionary(uniqueKeysWithValues: bills.map { ($0.id, $0) })
        // Original purchase amount stays untouched.
        #expect(byID[purchaseID]?.amount == 80_000)
        // Earlier linked period keeps its own edited values.
        #expect(byID[p1]?.amount == 22_000)
        #expect(byID[p1]?.fee == 2_000)
        // Edited period 2 updates without altering billed state.
        #expect(byID[p2]?.amount == 18_500)
        #expect(byID[p2]?.fee == 350)
        #expect(byID[p2]?.installmentBilledDate == nil)
        // Billed period 3 is skipped by subsequent sync.
        #expect(byID[p3]?.amount == 20_000)
        #expect(byID[p3]?.fee == 0)
        // Unbilled & unlinked period 4 receives synced values.
        #expect(byID[p4]?.amount == 18_500)
        #expect(byID[p4]?.fee == 350)
        #expect(byID[p4]?.installmentBilledDate == nil)
    }
}
