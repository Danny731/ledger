import XCTest

@MainActor
final class UIAuditRegressionTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws { app?.terminate() }

    private func launch(_ options: [String] = ["--ledger-review"]) {
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock"] + options
        app.launch()
        app.tabBars.buttons["账单"].tap()
    }
    private func reveal(_ item: XCUIElement) {
        for _ in 0..<15 {
            if item.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(item.isHittable)
    }
    private func manage(_ title: String) {
        app.tabBars.buttons["主页"].tap()
        if app.buttons["home.page"].exists {
            app.buttons["home.page"].tap()
            app.buttons["资产"].tap()
        } else {
            app.segmentedControls.buttons["资产"].tap()
        }
        app.buttons["accounts.management"].tap()
        app.buttons[title].tap()
    }
    private func replace(_ field: XCUIElement, with value: String) {
        field.tap()
        field.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + value)
    }

    func testEmptyLibraryKeepsAccountBackupAndFirstEntryReachable() {
        launch(["--ledger-empty"])
        app.buttons["empty.accounts"].tap()
        XCTAssertTrue(app.tabBars.buttons["主页"].isSelected)
        XCTAssertTrue(app.segmentedControls.buttons["资产"].isSelected)
        app.buttons["accounts.management"].tap()
        app.buttons["备份与恢复"].tap()
        XCTAssertTrue(app.navigationBars["备份"].exists)
        app.tabBars.buttons["账单"].tap()
        app.buttons["empty.accounts"].tap()
        XCTAssertTrue(app.navigationBars["主页"].exists)
        app.buttons["accounts.add"].tap()
        app.textFields["account.name"].tap()
        app.textFields["account.name"].typeText("审查现金")
        app.buttons["保存"].tap()
        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.buttons["empty.import"].exists)
        app.buttons["addTransaction"].tap()
        app.textFields["transaction.amount"].tap()
        app.typeText("12.34")
        app.buttons["transaction.dismissKeyboard"].tap()
        app.buttons["transaction.account"].tap()
        app.buttons["审查现金"].tap()
        app.buttons["保存"].tap()
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "−12.34")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["empty.accounts"].exists)
    }

    func testFutureMonthsFeesAndBudgetUseSameEffectiveSnapshot() {
        launch()
        XCTAssertTrue(app.buttons["2026年11月"].exists)
        let total = app.descendants(matching: .any)["bills.summary.支出"].firstMatch
        XCTAssertTrue(total.label.contains("1,313.41"))
        app.tabBars.buttons["报表"].tap()
        XCTAssertTrue(app.buttons["2026年11月"].exists)
        XCTAssertFalse(app.buttons["report.nextMonth"].isEnabled)
        app.segmentedControls.buttons["趋势"].tap()
        XCTAssertTrue(app.staticTexts["支 1,313.41"].exists)
        app.buttons["预算"].tap()
        let progress = app.progressIndicators["budget.progress.total"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "100%")
        XCTAssertTrue(app.staticTexts["还可用 0.00"].exists)
    }

    func testBillPeriodsCombineBothMonthsOfAWeekAndBrowseDifferentYears() {
        launch(["--ledger-bill-periods"])
        let income = app.descendants(matching: .any)["bills.summary.收入"].firstMatch
        let current = app.buttons["bills.period.current"]
        XCTAssertTrue(current.label.contains("2026年11月"))
        app.segmentedControls.buttons["周"].tap()
        let previous = app.buttons["bills.previousPeriod"]
        XCTAssertTrue(current.label.contains("11月9日"))
        previous.tap()
        XCTAssertTrue(income.label.contains("45.00"))
        previous.tap()
        XCTAssertTrue(current.label.contains("10月26日"))
        XCTAssertTrue(current.label.contains("11月1日"))
        XCTAssertTrue(income.label.contains("57.00"))
        XCTAssertTrue(app.buttons["bills.bill.period-0"].exists)
        XCTAssertTrue(app.buttons["bills.bill.period-1"].exists)
        XCTAssertFalse(app.buttons["bills.bill.period-2"].exists)

        app.segmentedControls.buttons["年"].tap()
        XCTAssertTrue(current.label.contains("2026年"))
        XCTAssertTrue(income.label.contains("3,102.00"))
        previous.tap()
        XCTAssertTrue(current.label.contains("2025年"))
        XCTAssertTrue(income.label.contains("7.00"))
        XCTAssertTrue(app.buttons["bills.bill.period-3"].exists)
        app.segmentedControls.buttons["月"].tap()
        XCTAssertTrue(current.label.contains("2025年12月"))
    }

    func testBillSortLivesBesideTheFirstDateAndRemainsAvailableInAmountOrder() {
        launch([])
        let sort = app.buttons["bills.sort"]
        let header = app.staticTexts["11月13日"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(sort.isHittable)
        XCTAssertEqual(header.frame.midY, sort.frame.midY, accuracy: 2)
        XCTAssertGreaterThan(sort.frame.minX, header.frame.maxX)
        XCTAssertGreaterThanOrEqual(sort.frame.width, 43.5)
        XCTAssertGreaterThanOrEqual(sort.frame.height, 43.5)

        let bill = app.buttons["bills.bill.fixture-11"]
        reveal(bill)
        XCTAssertEqual(bill.staticTexts["transaction.metadata"].label, "测试现金")
        XCTAssertFalse(bill.label.contains("#测试标签"))
        if !sort.isHittable { app.swipeDown() }
        sort.tap()
        app.buttons["按金额"].tap()
        XCTAssertTrue(sort.isHittable)
        XCTAssertLessThan(app.buttons["bills.bill.income-11"].frame.minY,
                          bill.frame.minY)
        XCTAssertEqual(bill.staticTexts["transaction.metadata"].label, "2026年11月12日 · 测试现金 · #测试标签")
        sort.tap()
        app.buttons["按时间"].tap()
        XCTAssertTrue(header.exists)
        XCTAssertEqual(header.frame.midY, sort.frame.midY, accuracy: 2)
        let year = app.segmentedControls["bills.period"].buttons["年"]
        for _ in 0..<4 {
            if year.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(year.isHittable)
        year.tap()
        reveal(bill)
        XCTAssertEqual(bill.staticTexts["transaction.metadata"].label, "11月12日 · 测试现金 · #测试标签")
    }

    func testBillMonthArrowsUpdateTitleSummaryAndRows() {
        launch()
        let previous = app.buttons["bills.previousMonth"]
        let next = app.buttons["bills.nextMonth"]
        let november = app.buttons["2026年11月"]
        let october = app.buttons["2026年10月"]
        let future = app.buttons["2100年1月"]
        let octoberBill = app.buttons["bills.bill.fixture-10"]
        let income = app.descendants(matching: .any)["bills.summary.收入"].firstMatch

        XCTAssertTrue(november.waitForExistence(timeout: 5))
        XCTAssertTrue(previous.isEnabled)
        XCTAssertTrue(next.isEnabled)
        previous.tap()
        XCTAssertTrue(october.waitForExistence(timeout: 5))
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(income.label.contains("1,000.00"))
        XCTAssertTrue(octoberBill.exists)

        next.tap()
        XCTAssertTrue(november.waitForExistence(timeout: 5))
        XCTAssertTrue(income.label.contains("2,000.00"))
        XCTAssertFalse(octoberBill.exists)

        next.tap()
        XCTAssertTrue(future.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        XCTAssertTrue(app.buttons["bills.bill.future-month"].exists)

        future.tap()
        october.tap()
        XCTAssertTrue(octoberBill.waitForExistence(timeout: 5))
    }

    func testBillMonthArrowsKeepIndependentTapTargetsAtLargestTextSize() {
        launch(["--ledger-review", "--ledger-ax5", "--ledger-dark"])
        let previous = app.buttons["bills.previousMonth"]
        let next = app.buttons["bills.nextMonth"]
        let november = app.buttons["2026年11月"]

        XCTAssertTrue(november.waitForExistence(timeout: 5))
        for arrow in [previous, next] {
            XCTAssertGreaterThanOrEqual(arrow.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(arrow.frame.height, 43.5)
        }
        XCTAssertFalse(previous.frame.intersects(next.frame))

        previous.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["2026年10月"].waitForExistence(timeout: 5))
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).tap()
        XCTAssertTrue(november.waitForExistence(timeout: 5))
    }

    func testHistoricalRefundAndSingleSidedInactiveMovementRemainEditable() {
        launch()
        for id in ["historical-refund", "inactive-balance"] {
            let row = app.buttons["bills.bill.\(id)"]
            reveal(row)
            row.tap()
            XCTAssertTrue(app.buttons["保存"].isEnabled)
            XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试停用")).firstMatch.exists)
            app.buttons["保存"].tap()
            reveal(row)
            row.tap()
            XCTAssertTrue(app.buttons["保存"].isEnabled)
            XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试停用")).firstMatch.exists)
            app.buttons["取消"].tap()
        }
    }

    func testAlreadyEffectiveScheduleNoLongerDisplaysPendingBadge() {
        launch()
        let due = app.buttons["bills.bill.paid-schedule"]
        reveal(due)
        XCTAssertFalse(due.label.contains("待还"))
        XCTAssertFalse(due.label.contains("待生效"))
        let future = app.buttons["bills.bill.pending-current"]
        reveal(future)
        XCTAssertTrue(future.label.contains("待生效"))
    }

    func testPieHoleAndOutsideDoNotDrillDownAndUnclassifiedExpensesDo() {
        launch([])
        app.tabBars.buttons["报表"].tap()
        let pie = app.descendants(matching: .any)["report.pie"].firstMatch
        pie.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46)).tap()
        XCTAssertFalse(app.buttons["report.bill.fixture-11"].exists)
        pie.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.02)).tap()
        XCTAssertFalse(app.buttons["report.bill.fixture-11"].exists)
        let unclassified = app.buttons["report.category.未分类"]
        reveal(unclassified)
        unclassified.tap()
        XCTAssertTrue(app.buttons["report.bill.uncategorized"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.total"].firstMatch.label.contains("20.00"))
    }

    func testPieLegendShowsTopSixThenOpensSmallestSubcategory() {
        launch(["--ledger-many-report-categories"])
        app.tabBars.buttons["报表"].tap()
        let toggle = app.buttons["report.legend.toggle"]
        XCTAssertFalse(toggle.exists)
        app.segmentedControls.buttons["子分类"].tap()

        let largest = app.buttons["report.legend.测试午餐"]
        let second = app.buttons["report.legend.测试很长的子分类名称用于验证辅助功能字号下可以完整换行"]
        reveal(largest)
        XCTAssertEqual(largest.frame.minY, second.frame.minY, accuracy: 2)
        XCTAssertLessThan(largest.frame.maxX, second.frame.minX)
        XCTAssertGreaterThanOrEqual(largest.frame.height, 43.5)
        XCTAssertTrue((largest.value as? String)?.contains("%") == true)
        XCTAssertTrue(app.buttons["report.legend.测试五"].exists)
        XCTAssertFalse(app.buttons["report.legend.测试六"].exists)
        let tiny = app.buttons["report.legend.测试微小分类"]
        XCTAssertFalse(tiny.exists)

        reveal(toggle)
        XCTAssertTrue(toggle.label.contains("10 项"))
        toggle.tap()
        reveal(tiny)
        XCTAssertTrue((tiny.value as? String)?.contains("0.01 元，占 <0.1%") == true)
        XCTAssertGreaterThan(tiny.frame.width, app.frame.width * 0.8)
        tiny.tap()
        XCTAssertTrue(app.navigationBars["测试微小分类"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report.bill.legend-6"].exists)
        XCTAssertFalse(app.buttons["report.bill.fixture-11"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.total"].firstMatch.label.contains("0.01"))

        app.buttons["完成"].tap()
        for _ in 0..<8 {
            if toggle.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(toggle.isHittable)
        XCTAssertTrue(toggle.label.contains("收起图例"))
        toggle.tap()
        XCTAssertFalse(tiny.exists)
    }

    func testPieLegendWrapsLongNamesInDarkLargestText() {
        launch(["--ledger-many-report-categories", "--ledger-dark", "--ledger-ax5"])
        app.tabBars.buttons["报表"].tap()
        app.buttons["report.category.granularity"].tap()
        app.buttons["子分类"].tap()
        let name = "测试很长的子分类名称用于验证辅助功能字号下可以完整换行"
        let long = app.buttons["report.legend.\(name)"]
        let shorter = app.buttons["report.legend.测试午餐"]
        reveal(long)
        XCTAssertEqual(long.label, name)
        XCTAssertGreaterThan(long.frame.height, shorter.frame.height)
        XCTAssertEqual(long.frame.minX, shorter.frame.minX, accuracy: 2)
        XCTAssertLessThanOrEqual(long.frame.maxX, app.frame.maxX)
        long.tap()
        XCTAssertTrue(app.buttons["report.bill.legend-0"].waitForExistence(timeout: 5))
    }

    func testNegativeCategoryStillHasExactDrilldownWithoutInvalidPieSector() {
        launch(["--ledger-only-negative"])
        XCTAssertTrue(app.buttons["bills.bill.negative"].label.contains("+0.50"))
        app.tabBars.buttons["报表"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["report.pie"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["report.category.total"].firstMatch.label.contains("-0.50"))
        let negative = app.buttons["report.category.测试冲减"]
        reveal(negative)
        negative.tap()
        XCTAssertTrue(app.buttons["report.bill.negative"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.total"].firstMatch.label.contains("-0.50"))
    }

    func testExpensePresetsAndParentOnly() {
        launch(["--ledger-expense-presets"])
        app.buttons["addTransaction"].tap()
        let meal = app.buttons["transaction.category.餐饮"]
        meal.tap()
        for name in ["三餐", "奶茶咖啡", "饮料", "食材", "零食", "聚餐"] {
            XCTAssertTrue(app.buttons["transaction.subcategory.choice.\(name)"].waitForExistence(timeout: 3))
        }
        app.buttons["transaction.subcategory.choice.饮料"].tap()
        let summary = app.staticTexts["transaction.categorySummary"]
        XCTAssertEqual(summary.label, "餐饮 › 饮料")
        meal.tap()
        XCTAssertTrue(app.buttons["transaction.subcategory.choice.饮料"].isSelected)
        app.buttons["transaction.subcategory.parent"].tap()
        XCTAssertEqual(summary.label, "餐饮")
        let other = app.buttons["transaction.category.其他"]
        let account = app.buttons["transaction.account"]
        if !other.isHittable || other.frame.maxY > account.frame.minY {
            app.buttons["transaction.keypad.toggle"].tap()
        }
        XCTAssertTrue(other.isHittable)
        other.tap()
        XCTAssertEqual(summary.label, "其他")
        XCTAssertFalse(app.buttons["transaction.subcategory.close"].exists)
    }

    func testCustomSubcategoryIconAndRename() {
        launch(["--ledger-expense-presets"])
        manage("分类管理")
        app.buttons["category.row.expense/购物"].tap()
        app.buttons["subcategory.add"].tap()
        let symbol = app.buttons["subcategory.icon.carrot"]
        symbol.tap()
        let field = app.textFields["subcategory.name"]
        field.tap()
        field.typeText("样本")
        app.buttons["保存"].tap()
        let item = app.buttons["subcategory.row.样本"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(symbol.isSelected)
        replace(field, with: "自选")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["subcategory.row.自选"].waitForExistence(timeout: 5))
        XCTAssertFalse(item.exists)
    }

    func testBatchCategorizationChangesSelectedExpenseOnly() {
        launch(["--ledger-expense-presets"])
        app.buttons["bills.batch"].tap()
        XCTAssertFalse(app.buttons["batch.bill.income-11"].exists)
        app.buttons["batch.parent"].tap()
        app.buttons["餐饮"].tap()
        app.buttons["batch.child"].tap()
        app.buttons["聚餐"].tap()
        XCTAssertFalse(app.buttons["应用"].isEnabled)
        let target = app.buttons["batch.bill.fixture-11"]
        reveal(target)
        target.tap()
        app.buttons["应用"].tap()
        app.alerts.buttons["确认修改"].tap()
        let saved = app.buttons["bills.bill.fixture-11"]
        reveal(saved)
        XCTAssertTrue(saved.label.contains("聚餐"), saved.label)
        XCTAssertFalse(app.buttons["bills.bill.traffic"].label.contains("聚餐"))
    }

    func testCategoryTypeAndMigrationHaveVisibleWorkingSelectors() {
        launch([])
        manage("分类管理")
        app.buttons["category.add"].tap()
        app.segmentedControls.buttons["收入"].tap()
        app.textFields["category.name"].tap()
        app.textFields["category.name"].typeText("审查收入")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["category.row.income/审查收入"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let source = app.descendants(matching: .any)["category.row.expense/测试餐饮"].firstMatch
        source.swipeLeft()
        app.buttons["删除"].tap()
        XCTAssertFalse(app.buttons["删除并迁移账单"].isEnabled)
        app.buttons["category.moveTarget"].tap()
        app.buttons["测试交通"].tap()
        app.buttons["删除并迁移账单"].tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: source)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["category.row.income/审查收入"].firstMatch.waitForExistence(timeout: 5))
    }

    func testShoppingValidationAndNavigationPreserveActualPriceAtLargeType() {
        launch(["--ledger-ax5", "--ledger-dark"])
        manage("购物清单")
        let add = app.buttons["shopping.empty.add"]
        reveal(add)
        add.tap()
        app.textFields["shopping.name"].tap()
        app.textFields["shopping.name"].typeText("审查清单")
        app.textFields["shopping.amount"].tap()
        app.textFields["shopping.amount"].typeText("1.234")
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        app.buttons["取消"].tap()
        app.buttons["shopping.add"].tap()
        app.textFields["shopping.name"].tap()
        app.textFields["shopping.name"].typeText("审查清单")
        app.textFields["shopping.amount"].tap()
        app.textFields["shopping.amount"].typeText("12.34")
        app.buttons["保存"].tap()
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "审查清单")).firstMatch
        item.tap()
        let price = app.textFields["shopping.actualAmount"]
        replace(price, with: "56.78")
        let account = app.buttons["shopping.account"]
        reveal(account)
        account.tap()
        app.buttons["测试现金"].tap()
        if !app.navigationBars["确认购买"].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertEqual(price.value as? String, "56.78")
        app.buttons["确认记账"].tap()
        XCTAssertFalse(item.exists)
        app.tabBars.buttons["账单"].tap()
        let bill = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "审查清单")).firstMatch
        reveal(bill)
        XCTAssertTrue(bill.label.contains("−56.78"))
    }

    func testRecurringEmptyStateOpensRuleEditor() {
        launch([])
        manage("定时记账")
        let add = app.buttons["recurring.empty.add"]
        XCTAssertTrue(add.isHittable)
        add.tap()
        XCTAssertTrue(app.navigationBars["新建定时记账"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(add.isHittable)
    }
    func testRefundPickerShowsPaymentAndRemainingBeforeAndAfterSelection() {
        launch([])
        app.buttons["addTransaction"].tap()
        app.buttons["transaction.kind.more"].tap()
        app.buttons["退款"].tap()
        app.buttons["refund.chooseTarget"].tap()

        let partial = app.buttons["refund.target.refunded"]
        XCTAssertTrue(partial.waitForExistence(timeout: 5))
        for text in ["测试部分退款", "测试现金", "¥9.80", "原金额 ¥10.00", "已退 ¥2.00", "可退 ¥8.00"] {
            XCTAssertTrue(partial.label.contains(text), partial.label)
        }
        let plain = app.buttons["refund.target.traffic"]
        XCTAssertTrue(plain.label.contains("¥50.00"), plain.label)
        XCTAssertFalse(plain.label.contains("已退"))
        XCTAssertFalse(plain.label.contains("可退"))
        partial.tap()
        let selected = app.descendants(matching: .any)["refund.selected"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertTrue(selected.label.contains("¥9.80") && selected.label.contains("可退 ¥8.00"), selected.label)
        app.buttons["换一笔"].tap()
        plain.tap()
        XCTAssertTrue(selected.label.contains("¥50.00") && !selected.label.contains("已退"), selected.label)
    }

    func testNewRefundStillUpdatesOriginalAndMonthlyExpenseAtLargeType() {
        launch(["--ledger-ax5", "--ledger-dark"])
        app.buttons["addTransaction"].tap()
        app.textFields["transaction.amount"].tap()
        app.typeText("1.00")
        app.buttons["transaction.dismissKeyboard"].tap()
        app.buttons["transaction.kind.more"].tap()
        app.buttons["退款"].tap()
        let choose = app.buttons["refund.chooseTarget"]
        reveal(choose)
        choose.tap()
        let target = app.buttons["refund.target.fixture-11"]
        reveal(target)
        XCTAssertTrue(target.label.contains("¥1,234.81"), target.label)
        XCTAssertTrue(target.label.contains("原金额 ¥1,234.56"), target.label)
        target.tap()
        XCTAssertTrue(app.buttons["保存"].isEnabled)
        app.buttons["保存"].tap()
        let total = app.descendants(matching: .any)["bills.summary.支出"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertTrue(total.label.contains("1,311.61"))
        let original = app.buttons["bills.bill.fixture-11"]
        reveal(original)
        XCTAssertTrue(original.label.contains("已退 1.00"))
    }

}
