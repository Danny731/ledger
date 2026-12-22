#if UI_TESTING
import Foundation
import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 仅独立 UI 测试宿主编译：独立 bundle + 内存库，绝不打开用户账簿。
@MainActor
enum UITestSupport {
    static func container() -> ModelContainer {
        let schema = Schema([Account.self, Category.self, Subcategory.self, Transaction.self,
                             Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self])
        let container = try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        UserDefaults.standard.removeObject(forKey: "lastTransactionAccount")
        if !ProcessInfo.processInfo.arguments.contains("--ledger-restore-quick-draft") {
            UserDefaults.standard.removeObject(forKey: RootView.quickDraftKey)
        }
        if ProcessInfo.processInfo.arguments.contains("--fx-reset-currencies") {
            UserDefaults.standard.set("USD,JPY", forKey: "exchangeVisibleCurrencies")
            UserDefaults.standard.set("USD", forKey: "exchangeSourceCurrency")
        }
        if ProcessInfo.processInfo.arguments.contains("--fx-empty-cache") {
            UserDefaults.standard.removeObject(forKey: "exchangeRateSnapshot")
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-empty") { return container }
        let account = Account(name: "测试现金")
        context.insert(account)
        context.insert(Account(name: "测试卡", isLiability: true))
        if ProcessInfo.processInfo.arguments.contains("--ledger-filter-grid") {
            let day = LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 10))!
            func bill(_ id: String, _ kind: TransactionKind, _ category: String?, _ child: String? = nil) {
                context.insert(Transaction(id: "grid-\(id)", kind: kind, amount: 1200, date: day, sequence: 0,
                                           category: category, subcategory: child, account: account))
            }
            for preset in ExpenseCatalog.presets {
                bill(preset.name, .expense, preset.name)
                for child in preset.children { bill(preset.name + child, .expense, preset.name, child) }
            }
            bill("old", .expense, "购物", "日常")
            bill("none", .expense, nil)
            bill("salary", .income, "职业收入", "薪资")
            bill("interest", .income, "投资回报", "利息")
            bill("other", .income, "其他收益")
            bill("transfer", .transfer, "内部转账")
            bill("pay", .repayment, "还款")
            bill("lend", .lend, "借出")
            try! context.save()
            return container
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-only-negative") {
            context.insert(Transaction(id: "negative", kind: .expense, amount: 100, fee: -150,
                date: LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 12))!, sequence: 0,
                category: "测试冲减", note: "测试冲减支出", account: account))
            try! context.save()
            return container
        }
        let category = Category(flow: .expense, name: "测试餐饮")
        // 默认使用精简的自定义目录。迁移测试使用尚未初始化的旧目录。
        category.expensePresetsInstalled = !ProcessInfo.processInfo.arguments.contains("--ledger-expense-presets")
        let sub = Subcategory(name: "测试午餐")
        sub.category = category
        category.subcategories = [sub]
        context.insert(category)
        context.insert(Category(flow: .expense, name: "测试交通"))
        context.insert(Category(flow: .income, name: "测试收入"))
        for month in [10, 11] {
            context.insert(Transaction(id: "fixture-\(month)", kind: .expense, amount: 123456,
                fee: 25, date: LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: month, day: 12, hour: 9))!,
                sequence: month, category: "测试餐饮", subcategory: "测试午餐", note: "测试账单\(month)",
                tags: ["测试标签"], account: account,
                reimbursable: ProcessInfo.processInfo.arguments.contains("--ledger-reimbursement")))
        }
        let inactive = Account(name: "测试停用")
        inactive.isInactive = true
        context.insert(inactive)
        let excluded = Account(name: "测试排除", excludedFromNetWorth: true)
        if ProcessInfo.processInfo.arguments.contains("--ledger-account-cards") {
            excluded.bankName = "招商银行"
        }
        context.insert(excluded)
        let day12 = LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 10))!
        if ProcessInfo.processInfo.arguments.contains("--ledger-card-posting") {
            let card = try! context.fetch(FetchDescriptor<Account>()).first { $0.name == "测试卡" }!
            card.creditStatementDay = 12
            context.insert(Transaction(id: "late-a", kind: .expense, amount: 8_500, date: day12, sequence: 320,
                                       note: "测试超市", account: card, refundedAmount: 100))
            context.insert(Transaction(id: "late-b", kind: .expense, amount: 2_100, date: day12, sequence: 321,
                                       note: "测试饮料", account: card))
            context.insert(Transaction(id: "late-refund", kind: .refund, amount: 100, date: day12, sequence: 322,
                                       note: "测试退款", account: card))
            context.insert(Transaction(id: "regular", kind: .expense, amount: 6_000,
                                       date: day12.addingTimeInterval(2 * 86_400), sequence: 323, account: card))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-card-statement") {
            let card = try! context.fetch(FetchDescriptor<Account>()).first { $0.name == "测试卡" }!
            context.insert(Transaction(id: "statement-expense", kind: .expense, amount: 300_000,
                                       date: day12, sequence: 250, account: card))
            context.insert(Transaction(id: "statement-payment", kind: .repayment, amount: 5000, fee: 300,
                                       date: day12.addingTimeInterval(86_400), sequence: 251,
                                       account: account, toAccount: card))
            context.insert(Transaction(id: "statement-unbilled", kind: .expense, amount: 12_345,
                                       date: day12.addingTimeInterval(2 * 86_400), sequence: 252, account: card))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-many-report-categories") {
            let entries = [
                ("测试很长的子分类名称用于验证辅助功能字号下可以完整换行", 6000),
                ("测试二", 5000), ("测试三", 4000), ("测试四", 3500),
                ("测试五", 2500), ("测试六", 1000), ("测试微小分类", 1)
            ]
            for (index, entry) in entries.enumerated() {
                context.insert(Transaction(id: "legend-\(index)", kind: .expense, amount: entry.1,
                                           date: day12, sequence: 240 + index, category: category.name,
                                           subcategory: entry.0, note: entry.0, account: account))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-trend-ranges") {
            for (index, month) in [(2025, 11), (2025, 12), (2026, 5), (2026, 6)].enumerated() {
                let date = LedgerFormat.calendar.date(from: DateComponents(year: month.0, month: month.1, day: 12))!
                context.insert(Transaction(id: "trend-\(index)", kind: .income, amount: (index + 1) * 10_000,
                                           date: date, sequence: 100 + index, account: account))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-subcategory-filter") {
            context.insert(Transaction(id: "fixture-other-meal", kind: .expense, amount: 1800, date: day12,
                                       sequence: 80, category: "测试餐饮", subcategory: "测试晚餐", tags: ["测试标签"],
                                       account: account))
            context.insert(Transaction(id: "fixture-snack", kind: .expense, amount: 500, date: day12,
                                       sequence: 81, category: "测试餐饮", subcategory: "测试零食", tags: ["测试标签"],
                                       account: account))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-installments") {
            let purchaseDate = LedgerFormat.calendar.date(byAdding: .month, value: -1, to: day12)!
            let draft = TransactionDraft(kind: .expense, amount: 63_000, date: purchaseDate, note: "测试分期购买", account: "测试卡")
            let periods = try! EditingService().addInstallment(
                draft, installment: .init(periodCount: 3, feePerPeriod: 500, repaymentAccount: account.name), into: context
            )
            for period in periods.dropFirst(2) { period.account = nil }
            if ProcessInfo.processInfo.arguments.contains("--ledger-installment-link-payment") {
                let card = periods[0].account
                context.insert(Transaction(id: "combined-card-payment", kind: .repayment, amount: 43_000,
                                           date: day12, sequence: 190, note: "测试信用卡统一还款", account: account, toAccount: card))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-bill-periods") {
            for (index, record) in [(2026, 10, 31, 2300), (2026, 11, 1, 3400), (2026, 11, 2, 4500), (2025, 12, 31, 700)].enumerated() {
                let date = LedgerFormat.calendar.date(from: DateComponents(year: record.0, month: record.1, day: record.2))!
                context.insert(Transaction(id: "period-\(index)", kind: .income, amount: record.3,
                                           date: date, sequence: 200 + index, account: account))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-advances") {
            context.insert(Transaction(id: "shared", kind: .expense, amount: 40_000, date: day12,
                                       sequence: 251, category: "测试餐饮", note: "测试聚餐", account: account))
            context.insert(Transaction(id: "shared-income", kind: .income, amount: 10_000, date: day12,
                                       sequence: 252, note: "测试转回", account: account))
            context.insert(Transaction(id: "open-loan", kind: .lend, amount: 42_000, date: day12,
                                       sequence: 253, account: account))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-loans") {
            let earlier = LedgerFormat.calendar.date(byAdding: .month, value: -1, to: day12)!
            context.insert(Transaction(id: "test-loan", kind: .lend, amount: 420_000, fee: 500, date: earlier,
                                       sequence: 60, note: "测试借出", account: account))
            context.insert(Transaction(id: "test-loan-income", kind: .income, amount: 240_000, date: day12,
                                       sequence: 61, note: "测试旧收回", account: account))
        }
        context.insert(Transaction(id: "income-11", kind: .income, amount: 200000, date: day12, sequence: 20,
                                   category: "测试收入", note: "测试收入11", account: account))
        context.insert(Transaction(id: "income-10", kind: .income, amount: 100000,
                                   date: LedgerFormat.calendar.date(byAdding: .month, value: -1, to: day12)!,
                                   sequence: 21, note: "测试收入10", account: account))
        context.insert(Transaction(id: "traffic", kind: .expense, amount: 5000, date: day12, sequence: 22,
                                   category: "测试交通", subcategory: "测试午餐", note: "测试交通支出", account: account))
        context.insert(Transaction(id: "uncategorized", kind: .expense, amount: 2000, date: day12, sequence: 23,
                                   note: "测试未分类支出", account: account))
        context.insert(Transaction(id: "excluded", kind: .expense, amount: 999, date: day12, sequence: 24,
                                   category: "测试餐饮", note: "测试不计收支", account: account, excludedFromStats: true))
        context.insert(Transaction(id: "refunded", kind: .expense, amount: 1000, fee: -20,
                                   date: day12.addingTimeInterval(86400), sequence: 25,
                                   category: "测试餐饮", note: "测试部分退款", account: account, refundedAmount: 200))
        context.insert(Transaction(id: "inactive-balance", kind: .openingBalance, amount: 60000, date: day12,
                                   sequence: 26, note: "测试停用余额", toAccount: inactive))
        context.insert(Transaction(id: "excluded-balance", kind: .openingBalance, amount: 80000, date: day12,
                                   sequence: 27, note: "测试排除余额", toAccount: excluded))
        if ProcessInfo.processInfo.arguments.contains("--ledger-review") {
            let future = LedgerFormat.calendar.date(from: DateComponents(year: 2100, month: 1, day: 1))!
            context.insert(Transaction(id: "historical-refund", kind: .refund, amount: 200, fee: 5, date: day12, sequence: 30,
                                       note: "测试历史退款", account: inactive))
            context.insert(Transaction(id: "fee-transfer", kind: .transfer, amount: 1000, fee: 100, date: day12, sequence: 31,
                                       note: "测试转账手续费", account: account, toAccount: inactive))
            context.insert(Transaction(id: "fee-repayment", kind: .repayment, amount: 1000, fee: -20, date: day12, sequence: 32,
                                       note: "测试还款优惠", account: account, toAccount: inactive))
            context.insert(Transaction(id: "future-month", kind: .repayment, amount: 1000, date: future, sequence: 33,
                                       note: "测试未来排期", account: account, toAccount: inactive))
            context.insert(Transaction(id: "pending-current", kind: .expense, amount: 5000, date: day12, sequence: 34,
                                       effectiveDate: future, category: "测试餐饮", note: "测试未生效支出", account: account))
            context.insert(Transaction(id: "paid-schedule", kind: .repayment, amount: 1000,
                                       date: day12.addingTimeInterval(86400 * 2), sequence: 35,
                                       effectiveDate: day12.addingTimeInterval(86400 * 3), note: "测试已生效排期", account: account, toAccount: inactive))
            context.insert(Budget(category: "", amount: 131341))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-home") {
            let calendar = LedgerFormat.calendar
            let today = calendar.startOfDay(for: LedgerClock.now)
            let incomeDate = calendar.date(byAdding: .hour, value: 9, to: today)!
            let earliest = calendar.date(byAdding: .day, value: -2, to: today)!
            let older = earliest.addingTimeInterval(-1)
            context.insert(Transaction(id: "home-today", kind: .income, amount: 2500, date: incomeDate,
                                       sequence: 40, note: "测试今日收入", account: account))
            context.insert(Transaction(id: "home-two-days-ago", kind: .expense, amount: 500, date: earliest,
                                       sequence: 41, note: "测试两天前支出", account: account))
            context.insert(Transaction(id: "home-too-old", kind: .expense, amount: 300, date: older,
                                       sequence: 42, note: "测试三天前支出", account: account))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-negative") {
            context.insert(Transaction(id: "negative", kind: .expense, amount: 100, fee: -50, date: day12, sequence: 36,
                                       category: "测试冲减", note: "测试冲减支出", account: account, refundedAmount: 100))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-pending-orders") {
            let expected = LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 12, day: 10))!
            context.insert(PendingOrder(
                id: "po-tokyo",
                title: "东京民宿",
                totalAmount: 200_000,
                expectedDate: expected,
                category: "测试交通",
                account: "测试现金",
                note: "入住前扣款",
                createdAt: day12
            ))
            context.insert(Transaction(
                id: "po-existing-expense",
                kind: .expense,
                amount: 50_000,
                date: day12,
                sequence: 60,
                category: "测试餐饮",
                note: "Airbnb 首笔定金",
                account: account
            ))
        }
        if ProcessInfo.processInfo.arguments.contains("--ledger-stress") {
            let longAccount = Account(name: "测试超长账户名称用于检查换行和完整显示", sortOrder: -1)
            context.insert(longAccount)
            context.insert(Transaction(id: "stress", kind: .expense, amount: 987654321,
                date: LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 16))!, sequence: 50,
                effectiveDate: LedgerFormat.calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!,
                category: "测试餐饮", note: "测试很长的账单备注用于检查大字体换行和完整显示",
                tags: ["这是一个很长的标签", "另一个用于换行的标签"], account: longAccount,
                excludedFromStats: true, reimbursable: true, refundedAmount: 12345))
            context.insert(Budget(category: "", amount: 987654321))
            context.insert(Budget(category: "测试餐饮", amount: 1000))
            context.insert(ShoppingItem(name: "测试很长的购物清单名称用于检查完整显示", estimatedAmount: 987654321,
                                        note: "测试购物清单的多行备注"))
        }
        try! context.save()
        UserDefaults.standard.removeObject(forKey: "lastTransactionAccount")
        return container
    }
}

/// 仅测试宿主使用，可重复验证外观矩阵，不修改系统或正式应用的偏好。
struct LedgerTestAppearance: ViewModifier {
    private let args = ProcessInfo.processInfo.arguments
    func body(content: Content) -> some View {
        sized(content)
            .preferredColorScheme(args.contains("--ledger-dark") ? .dark : .light)
    }
    @ViewBuilder private func sized(_ content: Content) -> some View {
        if args.contains("--ledger-ax5") { content.dynamicTypeSize(.accessibility5) }
        else if args.contains("--ledger-xxxl") { content.dynamicTypeSize(.xxxLarge) }
        else { content }
    }
}
#endif
