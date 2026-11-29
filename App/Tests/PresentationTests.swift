import XCTest
import LedgerCore
import LedgerStore

final class PresentationTests: XCTestCase {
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

}
