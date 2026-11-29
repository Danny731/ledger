import XCTest

@MainActor
final class LedgerUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    override func tearDownWithError() throws { app.terminate() }

    private func tab(_ title: String) { app.tabBars.buttons[title].tap() }
    private func openAssets() {
        tab("主页")
        app.segmentedControls.buttons["资产"].tap()
    }
    private func cancel() { app.buttons["取消"].firstMatch.tap() }
    private func add() {
        app.buttons["addTransaction"].tap()
        XCTAssertTrue(app.textFields["transaction.amount"].waitForExistence(timeout: 5))
    }

    func testAddEntryDoesNotCoverAnyTabAndOpensFromEachPage() {
        XCTAssertEqual(app.tabBars.firstMatch.buttons.count, 4)
        XCTAssertFalse(app.tabBars.buttons["账户"].exists)
        for title in ["主页", "报表", "账单", "工具"] {
            tab(title)
            let add = app.buttons["addTransaction"]
            XCTAssertTrue(add.isHittable)
            XCTAssertFalse(add.frame.intersects(app.tabBars.firstMatch.frame))
            add.tap()
            XCTAssertTrue(app.textFields["transaction.amount"].waitForExistence(timeout: 5))
            cancel()
        }
    }

    func testCalendarKeepsFirstFiveDaysWhenSwitchingMonths() {
        tab("报表")
        app.segmentedControls.buttons["日历"].tap()
        for day in 1...30 {
            XCTAssertTrue(app.descendants(matching: .any)["calendar.day.\(day)"].firstMatch.exists, "November \(day)")
        }
        app.buttons["report.previousMonth"].tap()
        for day in 1...31 {
            XCTAssertTrue(app.descendants(matching: .any)["calendar.day.\(day)"].firstMatch.exists, "October \(day)")
        }
        app.buttons["report.nextMonth"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["calendar.day.1"].firstMatch.isHittable)
    }

    func testCategoryBudgetRequiresCategoryAndSavesSeparatelyFromTotal() {
        tab("报表")
        app.buttons["预算"].tap()
        app.buttons["添加分类预算…"].tap()
        XCTAssertTrue(app.navigationBars["添加分类预算"].exists)
        let amount = app.textFields["budget.amount"]
        amount.tap()
        amount.typeText("2500")
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        app.buttons["budget.category"].tap()
        app.buttons["测试餐饮"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["设置总预算…"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["测试餐饮"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "/ 2,500.00")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["还可用 1,257.39"].exists)
        app.buttons["设置总预算…"].tap()
        XCTAssertTrue(app.navigationBars["设置总预算"].exists)
        XCTAssertEqual(app.textFields["budget.amount"].value as? String, "每月预算（元）")
        XCTAssertFalse(app.buttons["budget.category"].exists)
        cancel()
    }

    func testQuickEntryCollapsesExtrasAndRemembersAccountAfterSave() {
        add()
        XCTAssertFalse(app.textFields["手续费（负数为优惠）"].exists)
        let meal = app.buttons["transaction.category.测试餐饮"]
        let lunch = app.buttons["transaction.subcategory.choice.测试午餐"]
        let parentOnly = app.buttons["transaction.subcategory.parent"]
        let close = app.buttons["transaction.subcategory.close"]
        let selectedChild = app.buttons["transaction.subcategory"]
        let summary = app.staticTexts["transaction.categorySummary"]
        meal.tap()
        XCTAssertTrue(lunch.waitForExistence(timeout: 5))
        parentOnly.tap()
        XCTAssertTrue(meal.isSelected)
        XCTAssertTrue(selectedChild.label.contains("仅测试餐饮"))
        XCTAssertEqual(summary.label, "测试餐饮")
        meal.tap()
        lunch.tap()
        XCTAssertTrue(selectedChild.label.contains("测试午餐"))
        XCTAssertEqual(summary.label, "测试餐饮 › 测试午餐")
        selectedChild.tap()
        XCTAssertTrue(lunch.isSelected)
        close.tap()
        XCTAssertTrue(selectedChild.label.contains("测试午餐"))

        for key in ["1", "2", ".", "3", "5", "6", "delete", "4"] {
            app.buttons["transaction.keypad.\(key)"].tap()
        }
        XCTAssertEqual(app.textFields["transaction.amount"].value as? String, "12.34")
        let account = app.buttons["transaction.account"]
        XCTAssertTrue(account.isHittable)
        XCTAssertLessThan(account.frame.maxY, app.buttons["transaction.keypad.1"].frame.minY)
        XCTAssertGreaterThanOrEqual(account.frame.height, 43.5)
        app.buttons["transaction.keypad.toggle"].tap()
        XCTAssertFalse(app.buttons["transaction.keypad.1"].exists)
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["addTransaction"].waitForExistence(timeout: 5))
        add()
        XCTAssertTrue(app.buttons["transaction.account"].label.contains("测试现金"))
        app.buttons["transaction.kind.income"].tap()
        XCTAssertTrue(app.staticTexts["收入分类"].exists)
        XCTAssertEqual(summary.label, "未分类")
        cancel()
    }

    func testEditingBillDateMovesItToTheSelectedMonth() {
        tab("账单")
        let row = app.buttons["bills.bill.fixture-11"]
        reveal(row)
        row.tap()
        let date = app.buttons["ledger.date.日期"]
        reveal(date)
        XCTAssertTrue(date.label.contains("2026年11月12日"))
        XCTAssertFalse(app.buttons["ledger.time.日期"].exists)
        date.tap()
        XCTAssertTrue(app.navigationBars["选择日期"].exists)
        app.buttons["DatePicker.PreviousMonth"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "October 12")).firstMatch.tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(date.label.contains("2026年10月12日"))
        app.buttons["保存"].tap()
        XCTAssertFalse(row.exists)
        app.buttons["bills.previousMonth"].tap()
        reveal(row)
        row.tap()
        reveal(date)
        XCTAssertTrue(date.label.contains("2026年10月12日"))
        cancel()
    }

    func testQuickEntrySelectsOnlyDateAndKeepsFutureBillPending() {
        app.terminate()
        app.launchArguments.append("--ledger-review-clock")
        app.launch()
        add()
        app.buttons["transaction.keypad.8"].tap()
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["transaction.keypad.toggle"].tap()
        let date = app.buttons["ledger.date.日期"]
        reveal(date)
        XCTAssertTrue(date.label.contains("2026年11月17日"))
        XCTAssertFalse(app.buttons["ledger.time.日期"].exists)
        date.tap()
        let tomorrow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "November 18")).firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        tomorrow.tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(date.label.contains("2026年11月18日"))
        app.buttons["保存"].tap()

        tab("账单")
        let pending = app.buttons.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "−8.00", "待生效")).firstMatch
        reveal(pending)
        XCTAssertEqual(pending.staticTexts["transaction.metadata"].label, "测试现金")
        XCTAssertTrue(app.staticTexts["11月18日"].exists)
    }

    func testEditingGroupedAmountPreservesSubcategoryAndExtraFields() {
        tab("账单")
        let row = app.buttons["bills.bill.fixture-11"]
        reveal(row)
        row.tap()
        XCTAssertEqual(app.textFields["transaction.amount"].value as? String, "1234.56")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试午餐")).firstMatch.exists)
        let fee = app.textFields["手续费（负数为优惠）"]
        reveal(fee)
        XCTAssertEqual(fee.value as? String, "0.25")
        app.buttons["保存"].tap()
        reveal(row)
        XCTAssertTrue(row.exists)
        row.tap()
        XCTAssertEqual(app.textFields["transaction.amount"].value as? String, "1234.56")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试午餐")).firstMatch.exists)
        cancel()
    }
    private func reveal(_ element: XCUIElement) {
        for _ in 0..<5 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    func testCategoryAndSubcategoryDrilldownsKeepMonthAndNetAmounts() {
        tab("报表")
        let granularity = app.segmentedControls["report.category.granularity"]
        let pie = app.descendants(matching: .any)["report.pie"].firstMatch
        XCTAssertTrue(granularity.isHittable)
        XCTAssertLessThan(granularity.frame.maxY, pie.frame.minY)
        let category = app.buttons["report.category.测试餐饮"]
        reveal(category)
        category.tap()
        XCTAssertTrue(app.navigationBars["测试餐饮"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].exists)
        XCTAssertTrue(app.buttons["report.bill.refunded"].exists)
        XCTAssertFalse(app.buttons["report.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["report.bill.excluded"].exists)
        XCTAssertTrue(app.staticTexts["report.detail.total"].label.contains("1,242.61"))
        XCTAssertTrue(app.staticTexts["实付 9.80 · 已退 2.00"].exists)
        app.buttons["完成"].tap()
        if !granularity.isHittable { app.swipeDown() }
        app.segmentedControls.buttons["子分类"].tap()
        let subcategory = app.buttons["report.category.测试午餐"]
        reveal(subcategory)
        subcategory.tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report.bill.traffic"].exists)
        XCTAssertFalse(app.buttons["report.bill.refunded"].exists)
        app.buttons["完成"].tap()
        app.buttons["report.previousMonth"].tap()
        let oldMonth = app.buttons["report.category.测试午餐"]
        reveal(oldMonth)
        oldMonth.tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-10"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["report.bill.fixture-11"].exists)
    }

    func testCalendarDrilldownShowsContributorsAndEmptyDayAndRefreshesAfterEdit() {
        tab("报表")
        app.segmentedControls.buttons["日历"].tap()
        app.buttons["calendar.day.1"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.empty"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        app.buttons["calendar.day.12"].tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report.bill.traffic"].exists)
        XCTAssertTrue(app.buttons["report.bill.uncategorized"].exists)
        XCTAssertFalse(app.buttons["report.bill.income-11"].exists)
        XCTAssertFalse(app.buttons["report.bill.excluded"].exists)
        XCTAssertTrue(app.staticTexts["report.detail.total"].label.contains("1,304.81"))
        app.buttons["完成"].tap()
        app.buttons["calendar.day.13"].tap()
        XCTAssertTrue(app.staticTexts["report.detail.total"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report.detail.total"].label.contains("7.80"))
        app.buttons["report.bill.refunded"].tap()
        let amount = app.textFields["transaction.amount"]
        amount.tap()
        amount.press(forDuration: 1.1)
        if app.menuItems["全选"].exists { app.menuItems["全选"].tap() }
        else { amount.tap(withNumberOfTaps: 3, numberOfTouches: 1) }
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "20.00")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["report.detail.total"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report.detail.total"].label.contains("17.80"))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["calendar.day.13"].label.contains("17.80"))
    }

    func testTrendExposesIndependentIncomeAndExpenseForEachMonth() {
        tab("报表")
        app.segmentedControls.buttons["趋势"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.trend"].firstMatch.exists)
        // Charts 的无障碍树按月份聚合，每个柱组必须包含收入和支出两个系列。
        for month in ["2026-10", "2026-11"] {
            let group = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", month)).firstMatch
            XCTAssertTrue(group.exists)
            XCTAssertTrue((group.value as? String ?? "").contains("2 类型"))
        }
        XCTAssertTrue(app.staticTexts["收 2,000.00"].exists)
        XCTAssertTrue(app.staticTexts["支 1,312.61"].exists)
    }

    func testAccountGroupsSettingsAndInactiveDisclosure() {
        openAssets()
        let cash = app.buttons["home.account.测试现金"]
        let inactiveAccount = app.buttons["home.account.测试停用"]
        XCTAssertTrue(cash.exists)
        XCTAssertTrue(app.buttons["home.account.测试卡"].exists)
        XCTAssertFalse(inactiveAccount.exists)
        reveal(cash)
        cash.tap()
        XCTAssertTrue(app.navigationBars["测试现金"].exists)
        XCTAssertTrue(app.buttons["account.bill.refunded"].isHittable)
        XCTAssertTrue(app.buttons["account.reconcile"].isHittable)
        XCTAssertFalse(app.switches["account.active"].exists)
        app.buttons["account.settings"].tap()
        XCTAssertTrue(app.switches["account.active"].exists)
        app.switches["account.liability"].switches.firstMatch.tap()
        XCTAssertEqual(app.switches["account.liability"].value as? String, "1")
        app.switches["account.active"].switches.firstMatch.tap()
        app.buttons["account.settings.done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(cash.exists)
        let inactive = app.buttons["accounts.inactive"]
        reveal(inactive)
        inactive.tap()
        XCTAssertEqual(inactive.value as? String, "已展开")
        reveal(cash)
        cash.tap()
        app.buttons["account.settings"].tap()
        XCTAssertEqual(app.switches["account.active"].value as? String, "0")
        app.switches["account.active"].switches.firstMatch.tap()
        app.switches["account.netWorth"].switches.firstMatch.tap()
        app.buttons["删除账户"].tap()
        XCTAssertTrue(app.alerts["账户操作失败"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts["这个账户有账单记录，请改为停用。"].exists)
        app.alerts.buttons["好"].tap()
        app.buttons["account.settings.done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        if !cash.isHittable { app.swipeDown() }
        XCTAssertTrue(cash.exists)
        XCTAssertTrue(cash.label.contains("不计净资产"))
        reveal(inactiveAccount)
    }

    func testTrendRangesUpdateBarsAndDetailTogether() {
        app.terminate()
        app.launchArguments += ["--ledger-review-clock", "--ledger-trend-ranges"]
        app.launch()
        tab("报表")
        app.segmentedControls.buttons["趋势"].tap()
        XCTAssertFalse(app.buttons["report.previousMonth"].exists)

        func barGroup(_ month: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", month)).firstMatch
        }
        func detail(_ amount: String) -> XCUIElement { app.staticTexts["收 \(amount)"] }

        XCTAssertTrue(barGroup("2026-06").exists)
        XCTAssertTrue(detail("400.00").exists)
        XCTAssertFalse(barGroup("2026-05").exists)
        XCTAssertFalse(detail("300.00").exists)

        app.segmentedControls.buttons["近12个月"].tap()
        XCTAssertTrue(barGroup("2026-05").exists)
        XCTAssertTrue(barGroup("2025-12").exists)
        reveal(detail("200.00"))
        XCTAssertTrue(detail("300.00").exists)
        XCTAssertFalse(barGroup("2025-11").exists)
        XCTAssertFalse(detail("100.00").exists)

        app.segmentedControls.buttons["全部"].tap()
        XCTAssertTrue(barGroup("2025-11").exists)
        reveal(detail("100.00"))
        app.segmentedControls.buttons["分类"].firstMatch.tap()
        XCTAssertTrue(app.buttons["report.previousMonth"].exists)
        app.segmentedControls.buttons["趋势"].tap()
        XCTAssertTrue(barGroup("2025-11").exists)
    }

    func testRenameAndDeleteEmptyAccountFromSettings() {
        openAssets()
        let card = app.buttons["home.account.测试卡"]
        reveal(card)
        card.tap()
        app.buttons["account.settings"].tap()
        app.buttons["重命名账户"].tap()
        let name = app.textFields["account.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("2")
        app.buttons["保存"].tap()
        app.buttons["account.settings.done"].tap()
        let renamed = app.navigationBars["测试卡2"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["还没有账单"].exists)

        app.buttons["account.settings"].tap()
        app.buttons["删除账户"].tap()
        let confirmation = app.alerts["删除这个账户？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["删除"].tap()
        XCTAssertTrue(app.buttons["accounts.add"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home.account.测试卡2"].exists)
        XCTAssertFalse(renamed.exists)
    }

    func testManagementEntriesAndDuplicateAccountValidation() {
        openAssets()
        app.buttons["accounts.management"].tap()
        for (entry, title) in [("分类管理", "分类"), ("定时记账", "定时记账"), ("购物清单", "购物清单"), ("备份与恢复", "备份")] {
            app.buttons[entry].tap()
            let destination = app.navigationBars[title]
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            destination.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.navigationBars["管理"].waitForExistence(timeout: 5))
        }
        app.navigationBars["管理"].buttons.element(boundBy: 0).tap()
        app.buttons["accounts.add"].tap()
        let name = app.textFields["account.name"]
        name.tap()
        name.typeText("测试现金")
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        XCTAssertTrue(app.staticTexts["这个账户名称已经存在。请使用其他名称。"].exists)
        cancel()
    }

    func testPieSliceOpensSameBillListAsCategoryRow() {
        tab("报表")
        let chart = app.descendants(matching: .any)["report.pie"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.35)).tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report.bill.refunded"].exists)
        XCTAssertTrue(app.staticTexts["report.detail.total"].label.contains("1,242.61"))
        app.buttons["完成"].tap()
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.35)).tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].waitForExistence(timeout: 5))
    }

}
