import XCTest
import UIKit
import LedgerCore
import LedgerStore

final class PresentationTests: XCTestCase {
    func testPaymentAdjustmentKeepsTheEnteredBasis() throws {
        let discount = try XCTUnwrap(PaymentAdjustment(method: .discount, value: 500))
        let fee = try XCTUnwrap(PaymentAdjustment(method: .fee, value: 500))
        let actual = try XCTUnwrap(PaymentAdjustment(method: .debit, value: 99_500))
        XCTAssertEqual(discount.fee(for: 100_000), -500)
        XCTAssertEqual(discount.fee(for: 99_000), -500)
        XCTAssertEqual(fee.fee(for: 99_000), 500)
        XCTAssertEqual(actual.fee(for: 100_000), -500)
        XCTAssertEqual(actual.fee(for: 99_500), 0)
        XCTAssertEqual(actual.fee(for: 99_000), 500)
        XCTAssertEqual(PaymentAdjustment.debit(amount: 99_000, fee: 500), 99_500)
        XCTAssertEqual(try JSONDecoder().decode(PaymentAdjustment.self, from: JSONEncoder().encode(actual)), actual)
    }

    func testPaymentAdjustmentCentsAndLimits() {
        XCTAssertEqual(PaymentAdjustment.debit(29_998).fee(for: 30_000), -2)
        XCTAssertEqual(PaymentAdjustment.debit(0).fee(for: 100), -100)
        XCTAssertNil(PaymentAdjustment.debit(amount: .max, fee: 1))
        XCTAssertNil(PaymentAdjustment(method: .discount, value: -5))
        XCTAssertEqual(PaymentAdjustment.description(fee: -2), "优惠 ¥0.02")
        XCTAssertEqual(PaymentAdjustment.description(fee: 15), "手续费 ¥0.15")
    }

    @MainActor func testEveryExpensePresetHasADistinctAvailableSymbol() {
        let children = ExpenseCatalog.presets.flatMap(\.children)
        XCTAssertEqual(ExpenseCatalog.presets.count, 11)
        XCTAssertEqual(children.count, 39)
        XCTAssertEqual(Set(children), Set(TransactionCategorySymbol.children.keys))
        XCTAssertEqual(Set(children.map(TransactionCategorySymbol.icon)).count, children.count)
        for name in children + ExpenseCatalog.presets.map(\.name) {
            let icon = TransactionCategorySymbol.icon(for: name)
            XCTAssertNotEqual(icon, "tag", name)
            XCTAssertNotNil(UIImage(systemName: icon), "\(name) \(icon)")
        }
    }

    func testBudgetAvailabilityAtLimitAndAfterCredits() {
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: 150_000, spent: 120_000), "还可用 300.00")
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: 150_000, spent: 150_000), "还可用 0.00")
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: 150_000, spent: 151_234), "已超支 12.34")
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: 0, spent: 151_234), "不限额")
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: 150_000, spent: -50), "还可用 1,500.50")
        XCTAssertEqual(LedgerFormat.budgetAvailability(budget: .max, spent: .min), "还可用 184,467,440,737,095,516.15")
    }

    func testTrendRangesUseCalendarMonthsAcrossYearsAndRetainSparseHistory() {
        let calendar = LedgerFormat.calendar
        let now = ISO8601DateFormatter().date(from: "2026-01-31T16:05:00Z")!
        let records = [(2025, 2), (2025, 3), (2025, 8), (2025, 9), (2026, 2)].enumerated().map { index, parts in
            LedgerTransaction(id: "trend-\(index)", kind: .income, amount: 100,
                              date: calendar.date(from: DateComponents(year: parts.0, month: parts.1, day: 1))!,
                              sequence: index)
        }
        let monthly = LedgerStats.monthly(records, calendar: calendar)
        let six = TrendRange.sixMonths.summaries(monthly, asOf: now, calendar: calendar)
        let twelve = TrendRange.twelveMonths.summaries(monthly, asOf: now, calendar: calendar)
        XCTAssertEqual(six.map(\.yearMonthKey), [202509, 202602])
        XCTAssertEqual(twelve.map(\.yearMonthKey), [202503, 202508, 202509, 202602])
        XCTAssertEqual(TrendRange.all.summaries(monthly, asOf: now, calendar: calendar), monthly)
        XCTAssertTrue(TrendRange.sixMonths.summaries(Array(monthly.prefix(1)), asOf: now, calendar: calendar).isEmpty)
    }

    func testCalendarKeepsEveryDayWithUniqueIdentityAcrossWeekOffsets() {
        for year in [2024, 2025, 2026, 2027] {
            for month in 1...12 {
                let cells = MonthCell.cells(year: year, month: month)
                XCTAssertEqual(Set(cells.map(\.id)).count, cells.count, "\(year)-\(month)")
                let days = cells.compactMap { if case .day(let day) = $0 { return day }; return nil }
                let date = LedgerFormat.calendar.date(from: DateComponents(year: year, month: month, day: 1))!
                let expected = Array(LedgerFormat.calendar.range(of: .day, in: .month, for: date)!)
                XCTAssertEqual(days, expected)
                let firstIndex = cells.firstIndex(of: .day(1))! - 7
                XCTAssertEqual(firstIndex, (LedgerFormat.calendar.component(.weekday, from: date) + 5) % 7)
            }
        }
    }

    func testCalendarOctoberNovemberAndLeapDay() {
        XCTAssertEqual(MonthCell.cells(year: 2026, month: 10).firstIndex(of: .day(1)), 10)
        XCTAssertEqual(MonthCell.cells(year: 2026, month: 11).firstIndex(of: .day(1)), 13)
        XCTAssertTrue(MonthCell.cells(year: 2024, month: 2).contains(.day(29)))
        XCTAssertFalse(MonthCell.cells(year: 2025, month: 2).contains(.day(29)))
    }

    func testGroupedMoneyIsExactAndInputRemainsParseable() {
        let cases: [(Int, String)] = [(0,"0.00"), (-5,"-0.05"), (99999,"999.99"), (100000,"1,000.00"),
                                      (123456789,"1,234,567.89"), (-123456,"-1,234.56"),
                                      (Int.max,"92,233,720,368,547,758.07"), (Int.min,"-92,233,720,368,547,758.08")]
        for (value, expected) in cases { XCTAssertEqual(LedgerFormat.money(value), expected) }
        for value in [0, -5, 100000, 123456789] { XCTAssertEqual(Money.parse(Money.format(value)), value) }
    }

    func testChineseDateUsesBeijingDayAndUngroupedYear() {
        let date = ISO8601DateFormatter().date(from: "2026-10-31T16:05:00Z")!
        XCTAssertEqual(LedgerFormat.date(date), "2026年11月1日")
        XCTAssertEqual(LedgerFormat.date(date, pattern: "M月d日 HH:mm"), "11月1日 00:05")
        XCTAssertEqual(LedgerFormat.month(year: 2026, month: 11), "2026年11月")
    }

    func testHomeUsesBeijingCalendarDaysAcrossMonthBoundaryAndEffectiveMonthlyTotals() {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let earliest = calendar.date(byAdding: .day, value: -2, to: today)!
        let bills = [
            LedgerTransaction(id: "old", kind: .income, amount: 900, date: earliest.addingTimeInterval(-1), sequence: 0),
            LedgerTransaction(id: "boundary", kind: .income, amount: 800, date: earliest, sequence: 1),
            LedgerTransaction(id: "expense", kind: .expense, amount: 300, fee: 20, date: yesterday, sequence: 2,
                              refundedAmount: 100),
            LedgerTransaction(id: "fee", kind: .transfer, amount: 500, fee: 10, date: yesterday, sequence: 3),
            LedgerTransaction(id: "excluded", kind: .expense, amount: 400, date: yesterday, sequence: 4, excludedFromStats: true),
            LedgerTransaction(id: "income", kind: .income, amount: 700, date: today, sequence: 5),
            LedgerTransaction(id: "pending", kind: .repayment, amount: 200, fee: 50, date: today, sequence: 6,
                              effectiveDate: now.addingTimeInterval(60)),
            LedgerTransaction(id: "later-today", kind: .income, amount: 100, date: now.addingTimeInterval(120), sequence: 7)
        ]
        let home = HomeOverview(transactions: bills, asOf: now)
        XCTAssertEqual(home.monthTitle, "2026年12月")
        XCTAssertEqual(home.income, 700)
        XCTAssertEqual(home.expense, 230)
        XCTAssertEqual(home.balance, 470)
        XCTAssertEqual(home.recentDays.map(\.date), [today, yesterday, earliest])
        XCTAssertEqual(home.recentDays.map { $0.bills.map(\.id) }, [["income"], ["excluded", "fee", "expense"], ["boundary"]])

        let nextMonth = calendar.date(byAdding: .month, value: 1, to: now)!
        let empty = HomeOverview(transactions: bills, asOf: nextMonth)
        XCTAssertEqual(empty.monthTitle, "2027年1月")
        XCTAssertEqual(empty.balance, 0)
        XCTAssertTrue(empty.recentDays.isEmpty)
    }

    func testNewCategoryBudgetCannotResolveToTotalOrMissingCategory() {
        let target = BudgetEditorTarget.newCategory
        XCTAssertEqual(target.title, "添加分类预算")
        XCTAssertNil(target.resolvedCategory(selection: "", available: ["餐饮"]))
        XCTAssertNil(target.resolvedCategory(selection: "已删除", available: ["餐饮"]))
        XCTAssertEqual(target.resolvedCategory(selection: "餐饮", available: ["餐饮"]), "餐饮")
        XCTAssertNil(target.resolvedCategory(selection: "餐饮", available: []))
        XCTAssertEqual(BudgetEditorTarget.total.resolvedCategory(selection: "餐饮", available: ["餐饮"]), "")
        XCTAssertEqual(BudgetEditorTarget.category("旧分类").resolvedCategory(selection: "", available: []), "旧分类")
    }
    func testPieSelectionUsesCumulativeAmountsAndIgnoresZeroSlices() {
        let date = LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let bills = [LedgerTransaction(id: "a", kind: .expense, amount: 300, date: date, sequence: 0, category: "甲"),
                     LedgerTransaction(id: "b", kind: .expense, amount: 200, date: date, sequence: 1, category: "乙"),
                     LedgerTransaction(id: "c", kind: .expense, amount: 0, date: date, sequence: 2, category: "零")]
        let breakdown = CategoryStats.expenseByCategory(bills, calendar: LedgerFormat.calendar, year: 2026, month: 11)
        XCTAssertEqual(ReportSelection.category(at: 0, in: breakdown), "甲")
        XCTAssertEqual(ReportSelection.category(at: 2.99, in: breakdown), "甲")
        XCTAssertEqual(ReportSelection.category(at: 3, in: breakdown), "乙")
        XCTAssertNil(ReportSelection.category(at: 5, in: breakdown))
        XCTAssertNil(ReportSelection.category(at: -1, in: breakdown))
        XCTAssertEqual(ReportSelection(year: 2026, month: 11, scope: .category("甲", bySubcategory: false)).transactions(in: bills).map(\.id), ["a"])
        XCTAssertEqual(ReportSelection(year: 2026, month: 11, scope: .day(1)).transactions(in: bills).count, 3)
    }

    func testTrendKeepsTwoSeriesForSameMonthAcrossYears() {
        let date = LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let nextYear = LedgerFormat.calendar.date(byAdding: .year, value: 1, to: date)!
        let bills = [LedgerTransaction(id: "a", kind: .expense, amount: 100, date: date, sequence: 0),
                     LedgerTransaction(id: "b", kind: .income, amount: 300, date: date, sequence: 1),
                     LedgerTransaction(id: "c", kind: .income, amount: 500, date: nextYear, sequence: 2)]
        let points = TrendPoint.points(LedgerStats.monthly(bills, calendar: LedgerFormat.calendar))
        XCTAssertEqual(points.count, 4)
        XCTAssertEqual(Set(points.map(\.id)).count, 4)
        XCTAssertEqual(points.map(\.monthKey), ["2026-11", "2026-11", "2027-11", "2027-11"])
        XCTAssertEqual(points.map(\.amount), [100, 300, 0, 500])
        XCTAssertEqual(points.map(\.series), [.expense, .income, .expense, .income])
    }

    func testBankBadgeUsesAccountNamesAndOnlyConsistentPostedRepaymentRecipients() {
        XCTAssertEqual(AccountBank.identify(in: "中国银行借记卡")?.abbreviation, "中行")
        XCTAssertEqual(AccountBank.identify(in: "朝朝宝")?.name, "招商银行")
        XCTAssertEqual(AccountBank.identify(in: "工商银行储蓄卡")?.abbreviation, "工行")
        XCTAssertNil(AccountBank.identify(in: "微信钱包"))

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let repayment = LedgerTransaction(id: "payment", kind: .repayment, amount: 5000,
                                          date: now, sequence: 1, subcategory: "招商银行",
                                          account: "付款账户", toAccount: "信用卡")
        var future = repayment
        future.id = "future"
        future.effectiveDate = now.addingTimeInterval(60)
        future.subcategory = "中国银行"
        let recipients = AccountBank.repaymentRecipients(in: [repayment, future], asOf: now)
        XCTAssertEqual(recipients["信用卡"]?.abbreviation, "招行")
        XCTAssertNil(recipients["付款账户"])
        XCTAssertNil(AccountBank.repaymentRecipients(
            in: [repayment, future], asOf: now.addingTimeInterval(60)
        )["信用卡"])
    }

    func testOfficialAccountIconsUseProviderForProductsAndFallbackForUnknownAccounts() {
        let bank = AccountBank.identify(in: "招商银行信用卡")
        XCTAssertEqual(AccountIcon.asset(for: "信用卡", bank: bank), "bank-merchants")
        XCTAssertEqual(AccountIcon.asset(for: "朝朝宝", bank: bank), "bank-merchants")
        XCTAssertEqual(AccountIcon.asset(for: " 微信支付 ", bank: nil), "account-wechat")
        XCTAssertEqual(AccountIcon.asset(for: "京东e卡", bank: nil), "account-jd")
        XCTAssertEqual(AccountBank.identify(in: "浦发储蓄卡")?.iconAsset, "bank-pudong")
        XCTAssertNil(AccountBank.identify(in: "平安保险"))
        XCTAssertNil(AccountBank.identify(in: "建设银行与招商银行"))
        XCTAssertNil(AccountIcon.asset(for: "备用钱包", bank: nil))
    }

    func testAssetListKeepsActiveAccountsInTheirSavedOrderAndIncludesInactiveBalancesInOverview() {
        let states = [AccountState(name: "现金", isLiability: false, excludedFromNetWorth: false),
                      AccountState(name: "卡", isLiability: true, excludedFromNetWorth: false),
                      AccountState(name: "溢缴", isLiability: true, excludedFromNetWorth: true),
                      AccountState(name: "旧卡", isLiability: true, excludedFromNetWorth: false, isInactive: true),
                      AccountState(name: "旧现金", isLiability: false, excludedFromNetWorth: false, isInactive: true)]
        let overview = AccountOverview(states: states, balances: ["现金": 1000, "卡": -600, "溢缴": 20, "旧卡": -50, "旧现金": 100])
        XCTAssertEqual(overview.activeAccounts.map(\.name), ["现金", "卡", "溢缴"])
        XCTAssertEqual(overview.inactiveAccounts.map(\.name), ["旧卡", "旧现金"])
        XCTAssertEqual(overview.assetBalance, 1100)
        XCTAssertEqual(overview.liabilityBalance, -630)
        var changed = states
        changed[0].isInactive = true
        changed[1].isLiability = false
        let updated = AccountOverview(states: changed, balances: [:])
        XCTAssertEqual(updated.activeAccounts.map(\.name), ["卡", "溢缴"])
        XCTAssertEqual(updated.inactiveAccounts.map(\.name), ["现金", "旧卡", "旧现金"])
    }

    func testAccountCardLabelsUseCardNamesAndBankInformation() {
        let bank = AccountBank.identify(in: "招商银行")
        func label(_ name: String, liability: Bool = false, bank: AccountBank? = nil) -> AccountCardType? {
            AccountCardType.inferred(for: AccountState(name: name, isLiability: liability, excludedFromNetWorth: false), bank: bank)
        }
        XCTAssertEqual(label("测试消费账户", liability: true, bank: bank), .credit)
        XCTAssertEqual(label("测试储蓄账户", bank: bank), .debit)
        XCTAssertEqual(label("工资卡"), .debit)
        XCTAssertEqual(label("旅行信用卡", liability: true), .credit)
        XCTAssertNil(label("支付宝"))
        XCTAssertNil(label("现金"))
        XCTAssertNil(label("朝朝宝", bank: bank))
        XCTAssertNil(label("京东白条", liability: true, bank: bank))
        XCTAssertNil(label("招商银行房贷", liability: true, bank: bank))
    }

    func testAmountExpressionEvaluatesPlainNumbersAndAddSubtract() {
        XCTAssertEqual(AmountExpression.evaluate("0"), 0)
        XCTAssertEqual(AmountExpression.evaluate("12.34"), 1234)
        XCTAssertEqual(AmountExpression.evaluate("12+3.5"), 1550)
        XCTAssertEqual(AmountExpression.evaluate("20.00-5.50+1.25"), 1575)
        XCTAssertEqual(AmountExpression.evaluate("10−2.5"), 750)
        XCTAssertEqual(AmountExpression.evaluate("10-10"), 0)
        XCTAssertNil(AmountExpression.evaluate("5-10"))
        XCTAssertNil(AmountExpression.evaluate("12+"))
        XCTAssertNil(AmountExpression.evaluate("+12"))
        XCTAssertNil(AmountExpression.evaluate("12++3"))
        XCTAssertNil(AmountExpression.evaluate(""))
        XCTAssertTrue(AmountExpression.hasOperator("12+3"))
        XCTAssertTrue(AmountExpression.hasOperator("12−3"))
        XCTAssertFalse(AmountExpression.hasOperator("12.34"))
    }

    func testFrequentCategoriesRankByCountThenRecencyAndFilterUnavailable() {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!
        let d1 = calendar.date(byAdding: .day, value: -1, to: now)!
        let d2 = calendar.date(byAdding: .day, value: -2, to: now)!
        let d3 = calendar.date(byAdding: .day, value: -3, to: now)!
        let bills = [
            LedgerTransaction(id: "1", kind: .expense, amount: 100, date: d3, sequence: 0, category: "餐饮", subcategory: "三餐"),
            LedgerTransaction(id: "2", kind: .expense, amount: 100, date: d2, sequence: 1, category: "餐饮", subcategory: "三餐"),
            LedgerTransaction(id: "3", kind: .expense, amount: 100, date: d1, sequence: 2, category: "交通", subcategory: "地铁"),
            LedgerTransaction(id: "4", kind: .expense, amount: 100, date: d3, sequence: 3, category: "购物", subcategory: nil),
            LedgerTransaction(id: "5", kind: .expense, amount: 100, date: d1, sequence: 4, category: "已删", subcategory: nil),
            LedgerTransaction(id: "6", kind: .expense, amount: 100, date: d1, sequence: 5, category: "餐饮", subcategory: "已删子"),
            LedgerTransaction(id: "7", kind: .income, amount: 500, date: d1, sequence: 6, category: "工资", subcategory: nil),
            LedgerTransaction(id: "8", kind: .repayment, amount: 200, date: now.addingTimeInterval(3600), sequence: 7,
                              effectiveDate: now.addingTimeInterval(3600), category: "餐饮", subcategory: "三餐")
        ]
        let available: [String: Set<String>] = ["餐饮": ["三餐"], "交通": ["地铁"], "购物": []]
        let top = FrequentCategory.top(in: bills, flow: .expense, available: available, asOf: now)
        XCTAssertEqual(top.map(\.label), ["餐饮 › 三餐", "交通 › 地铁", "购物"])
    }

    func testMonthProgressComputesBeijingCalendarFractionAndNilOutsideCurrentMonth() {
        let calendar = LedgerFormat.calendar
        let nov15 = calendar.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 10))!
        XCTAssertEqual(LedgerMonthProgress.fraction(year: 2026, month: 11, asOf: nov15, calendar: calendar)!, 0.5, accuracy: 0.0001)
        XCTAssertNil(LedgerMonthProgress.fraction(year: 2026, month: 10, asOf: nov15, calendar: calendar))
    }

    func testPieColorIndicesPreferSemanticColorsAndAvoidCollisions() {
        let names = ["餐饮", "交通", "购物", "娱乐", "医疗", "住宿", "日常", "其他"]
        let indices = LedgerPalette.pieColorIndices(for: names)
        XCTAssertEqual(indices.count, names.count)
        XCTAssertEqual(Set(indices.prefix(7)).count, 7)
        XCTAssertEqual(indices[0], LedgerPalette.categoryIndex(for: "餐饮"))
    }

    func testBillCategoryOptionsPreserveHistoricalAndSharedPaths() {
        let bills: [LedgerTransaction] = [
            .init(id: "expense", kind: .expense, amount: 10, date: .now, sequence: 0, category: "购物", subcategory: "日常"),
            .init(id: "income", kind: .income, amount: 20, date: .now, sequence: 1, category: "购物", subcategory: "转卖"),
            .init(id: "pay", kind: .repayment, amount: 30, date: .now, sequence: 2, category: "还款"),
            .init(id: "none", kind: .expense, amount: 40, date: .now, sequence: 3)
        ]
        let options = BillCategoryOptions(bills: bills, selection: .init(category: .named("旧类别"), subcategories: ["旧标签"]))
        XCTAssertTrue(options.hasUncategorized)
        XCTAssertEqual(options.items.count, 3)
        XCTAssertEqual(options.item(for: .named("购物"))?.group, .shared)
        XCTAssertEqual(Set(options.item(for: .named("购物"))?.children ?? []), ["日常", "转卖"])
        XCTAssertEqual(options.item(for: .named("还款"))?.group, .other)
        XCTAssertEqual(options.item(for: .named("旧类别"))?.children, ["旧标签"])
        XCTAssertNil(options.item(for: .named("餐饮")))
        XCTAssertFalse(BillCategoryOptions(bills: [], selection: .init()).hasUncategorized)
    }

    func testOnlyCardPeriodsUsePostingDate() throws {
        let calendar = LedgerFormat.calendar
        let actual = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 20)))
        let posted = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let bill = LedgerTransaction(id: "purchase", kind: .expense, amount: 800, date: actual, sequence: 1,
                                     account: "卡", cardPostingDate: posted)
        for mode in [BillPeriod.week, .month, .year, .all] {
            XCTAssertEqual(mode.date(for: bill), actual)
        }
        let periods = BillPeriod.statement.intervals(in: [bill], calendar: calendar, statementDay: 31, current: nil)
        XCTAssertEqual(periods.first?.start, posted)
        XCTAssertEqual(BillPeriod.statement.date(for: bill), posted)
        let filter = BillFilter(days: calendar.startOfDay(for: actual)...calendar.startOfDay(for: actual))
        XCTAssertEqual(filter.matching([bill], calendar: calendar), [bill])
    }

    func testAccountPeriodsExposeCurrentEvenWhenEmptyAndAllIncludesLastDay() throws {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let oldDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 23, minute: 59))!
        let bill = LedgerTransaction(id: "old", kind: .expense, amount: 100, date: oldDate, sequence: 1)
        XCTAssertEqual(BillPeriod.options(account: false, statementDay: nil), [.week, .month, .year])
        XCTAssertEqual(BillPeriod.options(account: true, statementDay: nil), [.week, .month, .year, .all])
        XCTAssertEqual(BillPeriod.options(account: true, statementDay: 7), [.week, .month, .year, .statement, .all])
        let periods = BillPeriod.statement.intervals(in: [bill], calendar: calendar, statementDay: 7, current: now)
        XCTAssertEqual(periods.map { BillPeriod.statement.title(for: $0, calendar: calendar) },
                       ["2026年12月8日–2027年1月7日", "2026年10月8日–11月7日"])
        let filtered = BillPeriod.statement.intervals(in: [bill], calendar: calendar, statementDay: 7, current: nil)
        XCTAssertEqual(filtered, [periods[1]])
        let all = try XCTUnwrap(BillPeriod.all.intervals(in: [bill], calendar: calendar, statementDay: 7, current: now).first)
        XCTAssertEqual(all.start, calendar.startOfDay(for: oldDate))
        XCTAssertTrue((all.start..<all.end).contains(oldDate))
        XCTAssertEqual(BillPeriod.month.intervals(in: [], calendar: calendar, statementDay: nil, current: now).count, 1)
    }

    func testAccountSubtotalsUseWholeBookReceiptsBeforeFiltering() {
        let calendar = LedgerFormat.calendar
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 10))!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        let purchase = LedgerTransaction(id: "travel", kind: .expense, amount: 20_000, date: date, sequence: 0,
                                         account: "信用卡", reimbursable: true, refundedAmount: 300, reimbursementClaimID: "trip")
        let receipt = LedgerTransaction(id: "receipt", kind: .reimbursement, amount: 10_000, date: now, sequence: 1,
                                        account: "钱包", reimbursementClaimID: "trip")
        let meal = LedgerTransaction(id: "meal", kind: .expense, amount: 2_000, date: date, sequence: 2,
                                     account: "信用卡", advanceAmount: 1_500)
        let repayment = LedgerTransaction(id: "pay", kind: .repayment, amount: 30_000, fee: 50, date: date, sequence: 3,
                                          account: "钱包", toAccount: "信用卡")
        let future = LedgerTransaction(id: "future", kind: .expense, amount: 100, date: date, sequence: 4,
                                       effectiveDate: now.addingTimeInterval(1), account: "信用卡")
        let bills = [purchase, receipt, meal, repayment, future]
        let index = BillSummaryIndex(effective: LedgerTransaction.effectiveOnly(bills, asOf: now))
        let card = BillFilter(account: "信用卡").matching(bills, calendar: calendar)
        XCTAssertEqual(index.totals(for: card), BillGroupSummary(expense: 10_250, income: 0))
        XCTAssertEqual(index.totals(for: [purchase]).compactText, "支 97.00")
        XCTAssertEqual(index.totals(for: [repayment]).compactText, "支 0.50")
        XCTAssertNil(index.totals(for: [future, receipt]).compactText)
    }

    func testBillGroupSummaryFollowsEffectiveReportRules() {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!
        let bills = [
            LedgerTransaction(id: "e1", kind: .expense, amount: 500, fee: 50, date: now, sequence: 0, refundedAmount: 100),
            LedgerTransaction(id: "t1", kind: .transfer, amount: 1000, fee: 20, date: now, sequence: 1),
            LedgerTransaction(id: "i1", kind: .income, amount: 800, date: now, sequence: 2),
            LedgerTransaction(id: "ex", kind: .expense, amount: 300, date: now, sequence: 3, excludedFromStats: true),
            LedgerTransaction(id: "p1", kind: .repayment, amount: 400, fee: 30, date: now, sequence: 4, effectiveDate: now.addingTimeInterval(600))
        ]
        let summary = BillGroupSummary.summarize(bills, asOf: now)
        XCTAssertEqual(summary, BillGroupSummary(expense: 470, income: 800))
        XCTAssertEqual(summary.compactText, "支 4.70 · 收 8.00")
        XCTAssertNil(BillGroupSummary(expense: 0, income: 0).compactText)
    }

    func testLinkedBillDestinationMapsRecoveriesAndReimbursementsOnlyWhenLinked() {
        let now = Date()
        let advance = LedgerTransaction(id: "a1", kind: .advanceRecovery, amount: 100, date: now, sequence: 0, advanceSourceID: "exp-1")
        let loan = LedgerTransaction(id: "l1", kind: .loanRecovery, amount: 200, date: now, sequence: 1, loanSourceID: "loan-1")
        let reimbursement = LedgerTransaction(id: "r1", kind: .reimbursement, amount: 300, date: now, sequence: 2, reimbursementClaimID: "claim-1")

        XCTAssertEqual(LinkedBillDestination(advance), .advance("exp-1"))
        XCTAssertEqual(LinkedBillDestination(loan), .loan("loan-1"))
        XCTAssertEqual(LinkedBillDestination(reimbursement), .reimbursement("claim-1"))

        XCTAssertNil(LinkedBillDestination(LedgerTransaction(id: "a0", kind: .advanceRecovery, amount: 100, date: now, sequence: 3)))
        XCTAssertNil(LinkedBillDestination(LedgerTransaction(id: "l0", kind: .loanRecovery, amount: 100, date: now, sequence: 4, loanSourceID: "")))
        XCTAssertNil(LinkedBillDestination(LedgerTransaction(id: "r0", kind: .reimbursement, amount: 100, date: now, sequence: 5)))
        XCTAssertNil(LinkedBillDestination(LedgerTransaction(id: "e1", kind: .expense, amount: 100, date: now, sequence: 6, advanceAmount: 50)))
        XCTAssertNil(LinkedBillDestination(LedgerTransaction(id: "i1", kind: .income, amount: 100, date: now, sequence: 7)))
    }

    func testBillFilterDatePresetsAndMatching() throws {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 15))!

        let last7 = BillFilterDatePreset.last7Days.range(asOf: now, calendar: calendar)
        XCTAssertEqual(last7.lowerBound, calendar.date(from: DateComponents(year: 2026, month: 11, day: 11))!)
        XCTAssertEqual(last7.upperBound, calendar.date(from: DateComponents(year: 2026, month: 11, day: 17))!)

        let last30 = BillFilterDatePreset.last30Days.range(asOf: now, calendar: calendar)
        XCTAssertEqual(last30.lowerBound, calendar.date(from: DateComponents(year: 2026, month: 10, day: 19))!)
        XCTAssertEqual(last30.upperBound, calendar.date(from: DateComponents(year: 2026, month: 11, day: 17))!)

        let thisMonth = BillFilterDatePreset.thisMonth.range(asOf: now, calendar: calendar)
        XCTAssertEqual(thisMonth.lowerBound, calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!)
        XCTAssertEqual(thisMonth.upperBound, calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!)

        let lastMonth = BillFilterDatePreset.lastMonth.range(asOf: now, calendar: calendar)
        XCTAssertEqual(lastMonth.lowerBound, calendar.date(from: DateComponents(year: 2026, month: 10, day: 1))!)
        XCTAssertEqual(lastMonth.upperBound, calendar.date(from: DateComponents(year: 2026, month: 10, day: 31))!)

        let thisYear = BillFilterDatePreset.thisYear.range(asOf: now, calendar: calendar)
        XCTAssertEqual(thisYear.lowerBound, calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!)
        XCTAssertEqual(thisYear.upperBound, calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!)

        XCTAssertEqual(BillFilterDatePreset.matching(last7, asOf: now, calendar: calendar), .last7Days)
        XCTAssertEqual(BillFilterDatePreset.matching(thisMonth, asOf: now, calendar: calendar), .thisMonth)
        XCTAssertEqual(BillFilterDatePreset.matching(thisYear, asOf: now, calendar: calendar), .thisYear)
        XCTAssertNil(BillFilterDatePreset.matching(last30.lowerBound...last7.lowerBound, asOf: now, calendar: calendar))
    }

    func testBillFilterAccountOptionsPreserveOrderAndGroupAccounts() {
        let states = [
            AccountState(name: "招商借记", isLiability: false, excludedFromNetWorth: false),
            AccountState(name: "招行信用卡", isLiability: true, excludedFromNetWorth: false),
            AccountState(name: "零钱", isLiability: false, excludedFromNetWorth: false),
            AccountState(name: "旧钱包", isLiability: false, excludedFromNetWorth: false, isInactive: true)
        ]
        let bills = [
            LedgerTransaction(id: "b1", kind: .expense, amount: 100, date: .now, sequence: 0, account: "历史现金"),
            LedgerTransaction(id: "b2", kind: .transfer, amount: 200, date: .now, sequence: 1, account: "零钱", toAccount: "招行信用卡")
        ]
        let options = BillFilterAccountOptions(accountStates: states, transactions: bills, selected: "已删账户")

        XCTAssertEqual(options.items(in: .asset).map(\.name), ["招商借记", "零钱"])
        XCTAssertEqual(options.items(in: .liability).map(\.name), ["招行信用卡"])
        XCTAssertEqual(options.items(in: .inactive).map(\.name), ["旧钱包"])
        XCTAssertEqual(options.items(in: .historical).map(\.name), ["历史现金", "已删账户"])
        XCTAssertEqual(options.state(for: "招行信用卡")?.isLiability, true)
        XCTAssertNil(options.state(for: "历史现金"))
    }

    func testBillFilterSummaryChipsAndSingleFieldRemoval() {
        let calendar = LedgerFormat.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17))!
        let range = BillFilterDatePreset.last30Days.range(asOf: now, calendar: calendar)
        let filter = BillFilter(
            days: range,
            account: "招行卡",
            category: .named("餐饮"),
            subcategories: ["零食", "三餐"],
            kind: .expense,
            tag: "旅行"
        )

        let chips = BillFilterSummary.chips(for: filter, asOf: now, calendar: calendar)
        let expectedSub = ["零食", "三餐"].sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "、")
        XCTAssertEqual(chips.map(\.field), [.days, .account, .category, .kind, .tag])
        XCTAssertEqual(chips.map(\.title), ["近30天", "账户 招行卡", "餐饮 / \(expectedSub)", "支出", "#旅行"])

        let withoutCategory = BillFilterSummary.removing(.category, from: filter)
        XCTAssertNil(withoutCategory.category)
        XCTAssertTrue(withoutCategory.subcategories.isEmpty)
        XCTAssertEqual(withoutCategory.account, "招行卡")

        let withoutDays = BillFilterSummary.removing(.days, from: withoutCategory)
        XCTAssertNil(withoutDays.days)
        XCTAssertEqual(withoutDays.kind, .expense)
        XCTAssertEqual(withoutDays.tag, "旅行")
    }

}
