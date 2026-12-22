import Foundation
import LedgerCore
import SwiftData
import Testing

@testable import LedgerStore

private func makeContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    return try ModelContainer(
        for: Account.self, Category.self, Subcategory.self, Transaction.self, Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self,
        configurations: configuration
    )
}

@Suite struct PaymentImportTests {
    private func bill(_ id: String, kind: TransactionKind = .expense, amount: Cents, method: String = "余额", category: String = "餐饮美食") -> PaymentBill {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return PaymentBill(
            id: id, source: .alipay, kind: kind, amount: amount,
            date: calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!,
            counterparty: "快餐店", item: "午餐", sourceCategory: category, paymentMethod: method
        )
    }

    @Test func importsWithMappingAndDedupesByOrderID() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "支付宝"))
        context.insert(Account(name: "中国银行借记卡"))

        let service = EditingService()
        let bills = [
            bill("alipay-1", amount: 2_500, method: "余额"),
            bill("alipay-2", amount: 6_800, method: "中国银行(1234)"),
            bill("alipay-3", kind: .income, amount: 800_000, method: "余额", category: "工资"),
        ]
        let mapping = ["余额": "支付宝", "中国银行(1234)": "中国银行借记卡"]

        let first = try service.importPaymentBills(bills, paymentMethodToAccount: mapping, into: context)
        #expect(first.imported == 3)
        #expect(first.duplicates == 0)

        let transactions = try LibraryService().loadTransactions(from: context)
        #expect(transactions.count == 3)
        // 备注是「交易对方 · 商品」。
        #expect(transactions.first { $0.id == "alipay-1" }?.note == "快餐店 · 午餐")
        // 平台分类顺手建为应用分类。
        let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
        #expect(Set(categories.map(\.name)) == ["餐饮美食", "工资"])
        #expect(categories.first { $0.name == "工资" }?.flow == CategoryFlow.income.rawValue)

        // 再导一次同批：全部按重复跳过。
        let second = try service.importPaymentBills(bills, paymentMethodToAccount: mapping, into: context)
        #expect(second.imported == 0)
        #expect(second.duplicates == 3)
        #expect(try LibraryService().loadTransactions(from: context).count == 3)
    }

    @Test func unmappedMethodFallsBackToPlatformAccount() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(Account(name: "支付宝"))
        context.insert(Account(name: "微信钱包"))

        _ = try EditingService().importPaymentBills(
            [bill("alipay-x", amount: 1_000, method: "花呗")],
            paymentMethodToAccount: [:], into: context
        )
        let transactions = try LibraryService().loadTransactions(from: context)
        #expect(transactions.first?.account == "支付宝")
    }
}
