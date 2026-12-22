import Foundation
import LedgerCore
import SwiftData
import Testing
@testable import LedgerStore

@Suite @MainActor struct PendingOrderTests {
    private let account = "待付测试卡"
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private func day(_ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
    }

    private func database() throws -> ModelContainer {
        try ModelContainer(
            for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self,
            RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    @Test func createPayLinkCloseReopenCancelAndBackupRoundTrip() throws {
        let context = ModelContext(try database())
        let editing = EditingService()
        try editing.addAccount(name: account, isLiability: false, into: context)
        try editing.addCategory(named: "旅行", flow: .expense, subcategory: "住宿", into: context)
        _ = try editing.addTransaction(
            .init(kind: .openingBalance, amount: 500_000, date: try day(10, 1), toAccount: account),
            into: context
        )
        let existingBill = try editing.addTransaction(
            .init(kind: .expense, amount: 40_000, date: try day(11, 2), category: "旅行", subcategory: "住宿",
                  note: "Airbnb 定金", account: account),
            into: context
        )

        let service = PendingOrderService()
        let library = LibraryService()
        let createdAt = try day(11, 1)
        let orderID = try service.create(
            PendingOrderService.Draft(
                title: "京都 Airbnb",
                totalAmount: 200_000,
                expectedDate: try day(12, 5),
                category: "旅行",
                subcategory: "住宿",
                account: account,
                note: "入住前扣尾款"
            ),
            asOf: createdAt,
            in: context
        )

        // 新建待付订单不影响账户余额与支出。
        var bills = try library.loadTransactions(from: context)
        #expect(LedgerReplay.run(transactions: bills, asOf: createdAt).balances[account] == 500_000)

        // 关联已有支出：不重复生成账单，待付减少。
        try service.linkExpense(existingBill.id, to: orderID, asOf: try day(11, 3), in: context)
        bills = try library.loadTransactions(from: context)
        var statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.paid == 40_000 && statement.remaining == 160_000 && statement.isPartiallyPaid)
        #expect(LedgerReplay.run(transactions: bills, asOf: try day(11, 3)).balances[account] == 460_000)

        // 编辑订单金额与预计日期。
        try service.update(
            orderID,
            with: PendingOrderService.Draft(
                title: "京都 Airbnb（含清洁费）",
                totalAmount: 220_000,
                expectedDate: try day(12, 6),
                category: "旅行",
                subcategory: "住宿",
                account: account,
                note: "含清洁费"
            ),
            in: context
        )
        statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.remaining == 180_000)

        // 登记第二笔付款（部分付款），默认继承分类与账户。
        let secondPaymentID = try service.recordPayment(
            orderID: orderID, amount: 150_000, account: account, date: try day(11, 10),
            asOf: try day(11, 10), in: context
        )
        bills = try library.loadTransactions(from: context)
        let secondBill = try #require(bills.first { $0.id == secondPaymentID })
        #expect(secondBill.category == "旅行" && secondBill.subcategory == "住宿")
        #expect(secondBill.note == "京都 Airbnb（含清洁费）")
        statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.paid == 190_000 && statement.remaining == 30_000)

        // 关联账单保护：禁止直接通过 EditingService 删除，允许编辑。
        #expect(throws: PendingOrderService.Problem.linkedBill) {
            try editing.deleteTransaction(secondPaymentID, into: context)
        }
        try editing.updateTransaction(
            secondPaymentID,
            with: .init(kind: .expense, amount: 155_000, date: try day(11, 10), category: "旅行",
                        subcategory: "住宿", note: "实际尾款", account: account),
            asOf: try day(11, 10),
            into: context
        )

        // 按已付结清并重开。
        try service.close(orderID, asOf: try day(11, 12), in: context)
        bills = try library.loadTransactions(from: context)
        statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.status == .settled && statement.remaining == 0 && statement.isManuallyClosed)

        // 备份 v15 往返与损坏拦截。
        let backups = BackupService()
        let encoded = try BackupCodec.encode(try backups.exportDocument(from: context))
        let decoded = try BackupCodec.decode(encoded)
        #expect(decoded.version == BackupDocument.currentVersion)
        #expect(decoded.pendingOrders.count == 1)
        let restored = ModelContext(try database())
        try backups.restore(decoded, into: restored)
        #expect(try service.statements(transactions: try library.loadTransactions(from: restored), in: restored) == [statement])

        var broken = decoded
        broken.pendingOrders = []
        #expect(throws: BackupService.BackupError.invalidBackup("待付订单或关联付款无效")) {
            try backups.replaceLibrary(with: broken, in: restored)
        }
        try backups.wipeLibrary(in: restored)
        #expect(try LibraryService.isEmpty(in: restored))

        // 重开并测试解除关联 vs 删除付款。
        try service.reopen(orderID, in: context)
        #expect(throws: PendingOrderService.Problem.hasLinkedPayments) {
            try service.cancel(orderID, asOf: try day(11, 13), in: context)
        }
        #expect(throws: PendingOrderService.Problem.hasLinkedPayments) {
            try service.delete(orderID, in: context)
        }

        // 解除 originally-existing 支出关联：支出本身保留。
        try service.removePayment(existingBill.id, from: orderID, in: context)
        bills = try library.loadTransactions(from: context)
        #expect(bills.contains { $0.id == existingBill.id && $0.pendingOrderID == nil })

        // 删除订单内新登记的付款：账单被删除。
        try service.removePayment(secondPaymentID, from: orderID, in: context)
        bills = try library.loadTransactions(from: context)
        #expect(!bills.contains { $0.id == secondPaymentID })

        // 无付款后可取消，也可恢复再删除。
        try service.cancel(orderID, asOf: try day(11, 14), in: context)
        statement = try #require(try service.statements(transactions: bills, in: context).first)
        #expect(statement.isCancelled)
        try service.reopen(orderID, in: context)
        try service.delete(orderID, in: context)
        #expect(try service.statements(transactions: bills, in: context).isEmpty)
    }

    @Test func failedWritesRollbackAndCategoryAccountRenamesSyncToPendingOrders() throws {
        enum Failure: Error { case save }
        let context = ModelContext(try database())
        let editing = EditingService()
        try editing.addAccount(name: "招商卡", isLiability: false, into: context)
        try editing.addCategory(named: "旅行", flow: .expense, subcategory: "门票", into: context)
        try editing.addCategory(named: "日常", flow: .expense, into: context)

        let failing = PendingOrderService(saveChanges: { _ in throw Failure.save })
        #expect(throws: Failure.save) {
            try failing.create(.init(title: "未落盘", totalAmount: 10_000), asOf: try day(11, 1), in: context)
        }
        let emptyContext = ModelContext(try database())
        #expect(try LibraryService.isEmpty(in: emptyContext))
        #expect(try context.fetchCount(FetchDescriptor<PendingOrder>()) == 0)

        let service = PendingOrderService()
        let id = try service.create(
            .init(title: "乐园门票", totalAmount: 50_000, category: "旅行", subcategory: "门票", account: "招商卡"),
            asOf: try day(11, 1), in: context
        )

        try editing.renameAccount("招商卡", to: "招行储蓄卡", into: context)
        try editing.saveSubcategory(original: "门票", name: "景点门票", symbol: nil, in: "旅行", flow: .expense, into: context)
        var order = try #require(try service.statements(transactions: [], in: context).first { $0.id == id }?.order)
        #expect(order.account == "招行储蓄卡" && order.subcategory == "景点门票")

        try editing.deleteCategory(named: "旅行", flow: .expense, movingBillsTo: "日常", into: context)
        order = try #require(try service.statements(transactions: [], in: context).first { $0.id == id }?.order)
        #expect(order.category == "日常" && order.subcategory == nil)
    }

    @Test func legacyV14BackupWithoutPendingOrdersStillDecodes() throws {
        let json = """
        {
          "format": "ledger-backup",
          "version": 14,
          "createdAt": "2026-11-10T04:00:00.000Z",
          "accounts": [{"id": "acct-0", "name": "现金", "isLiability": false, "excludedFromNetWorth": false, "isInactive": false, "sortOrder": 0, "createdAt": "2026-11-10T04:00:00.000Z"}],
          "categories": [],
          "transactions": []
        }
        """.data(using: .utf8)!
        let document = try BackupCodec.decode(json)
        #expect(document.version == 14 && document.pendingOrders.isEmpty)
        let context = ModelContext(try database())
        try BackupService().restore(document, into: context)
        #expect(try context.fetchCount(FetchDescriptor<Account>()) == 1)
    }
}
