import XCTest

@MainActor
final class BillFilterUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ledger-review-clock", "--ledger-review"]
        if name.contains("testSubcategory") { app.launchArguments.append("--ledger-subcategory-filter") }
        app.launch()
        app.tabBars.buttons["账单"].tap()
    }

    override func tearDownWithError() throws { app?.terminate() }

    private func pick(_ field: String, _ choice: String) {
        app.buttons["bills.filter.\(field)"].tap()
        app.buttons[choice].tap()
    }

    private func subtotal(_ label: String) -> XCUIElement {
        app.descendants(matching: .any)["bills.summary.\(label)"].firstMatch
    }

    func testCombineAllFiveFiltersAndShowExactTotalsThenClear() {
        app.buttons["bills.filter.open"].tap()
        app.switches["bills.filter.dates"].switches.firstMatch.tap()
        pick("account", "测试现金")
        pick("category", "测试餐饮")
        pick("kind", "支出")
        pick("tag", "测试标签")
        app.buttons["应用"].tap()

        let count = subtotal("命中笔数")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("1"))
        XCTAssertTrue(subtotal("支出").label.contains("1,234.81"))
        XCTAssertTrue(subtotal("收入").label.contains("0.00"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-11"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["bills.bill.refunded"].exists)
        XCTAssertTrue(app.buttons["bills.previousMonth"].exists)
        XCTAssertFalse(app.buttons["bills.previousMonth"].isEnabled)
        app.segmentedControls.buttons["年"].tap()
        XCTAssertTrue(count.label.contains("1"))
        XCTAssertFalse(app.buttons["bills.bill.fixture-10"].exists)
        app.segmentedControls.buttons["月"].tap()

        app.buttons["bills.filter.open"].tap()
        pick("account", "测试卡")
        app.buttons["应用"].tap()
        XCTAssertTrue(app.staticTexts["没有符合条件的账单"].waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("0"))

        app.buttons["bills.filter.clear"].tap()
        XCTAssertTrue(app.buttons["2026年11月"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["bills.previousMonth"].exists)
        XCTAssertFalse(count.exists)
    }

    func testFilteredBillsBrowseByWeekMonthAndYear() {
        app.buttons["bills.filter.open"].tap()
        pick("tag", "测试标签")
        app.buttons["应用"].tap()

        let current = app.buttons["bills.period.current"]
        let count = subtotal("命中笔数")
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(current.label.contains("2026年11月"))
        XCTAssertTrue(count.label.contains("1"))
        app.segmentedControls.buttons["周"].tap()
        XCTAssertTrue(current.label.contains("11月9日"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-11"].exists)
        app.buttons["bills.previousPeriod"].tap()
        XCTAssertTrue(current.label.contains("10月12日"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-11"].exists)

        app.segmentedControls.buttons["年"].tap()
        XCTAssertTrue(count.label.contains("2"))
        XCTAssertTrue(subtotal("支出").label.contains("2,469.62"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-11"].exists)
        XCTAssertFalse(app.buttons["bills.bill.refunded"].exists)
    }

    func testAccountFilterIncludesIncomingOutflowsAndUsesReportSubtotal() {
        app.buttons["bills.filter.open"].tap()
        pick("account", "测试停用")
        pick("kind", "转账")
        app.buttons["应用"].tap()

        XCTAssertTrue(app.buttons["bills.bill.fee-transfer"].waitForExistence(timeout: 5))
        XCTAssertTrue(subtotal("支出").label.contains("1.00"))
        XCTAssertFalse(app.buttons["bills.bill.fee-repayment"].exists)
    }

    func testSubcategoryMultiselectCombinesWithOtherFiltersAndResetsWhenParentChanges() {
        app.buttons["bills.filter.open"].tap()
        app.switches["bills.filter.dates"].switches.firstMatch.tap()
        pick("account", "测试现金")
        pick("category", "测试餐饮")
        let subcategories = app.buttons["bills.filter.subcategory"]
        let lunch = app.buttons["bills.filter.subcategory.option.测试午餐"]
        let snack = app.buttons["bills.filter.subcategory.option.测试零食"]
        let done = app.buttons["bills.filter.subcategory.done"]
        subcategories.tap()
        lunch.tap()
        snack.tap()
        done.tap()
        pick("kind", "支出")
        pick("tag", "测试标签")
        app.buttons["应用"].tap()

        let count = subtotal("命中笔数")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("2"))
        XCTAssertTrue(subtotal("支出").label.contains("1,239.81"))
        XCTAssertTrue(subtotal("收入").label.contains("0.00"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-11"].exists)
        XCTAssertTrue(app.buttons["bills.bill.fixture-snack"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-other-meal"].exists)
        let applied = app.buttons["bills.filter.active"]
        XCTAssertTrue(applied.label.contains("测试午餐"))
        XCTAssertTrue(applied.label.contains("测试零食"))

        app.buttons["bills.filter.open"].tap()
        XCTAssertTrue(subcategories.label.contains("测试午餐"))
        XCTAssertTrue(subcategories.label.contains("测试零食"))
        subcategories.tap()
        lunch.tap()
        done.tap()
        app.buttons["应用"].tap()
        XCTAssertTrue(count.label.contains("1"))
        XCTAssertTrue(subtotal("支出").label.contains("5.00"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-snack"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-11"].exists)

        app.buttons["bills.filter.open"].tap()
        pick("category", "测试交通")
        XCTAssertTrue(subcategories.label.contains("全部子分类"))
        pick("category", "测试餐饮")
        XCTAssertTrue(subcategories.label.contains("全部子分类"))
        app.buttons["应用"].tap()
        XCTAssertTrue(count.label.contains("3"))
        XCTAssertTrue(subtotal("支出").label.contains("1,257.81"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-other-meal"].exists)
    }
}
