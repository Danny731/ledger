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
        if name.contains("testCategoryGridShowsGroups") { app.launchArguments.append("--ledger-filter-grid") }
        if name.contains("testCategoryGridAtLargest") { app.launchArguments += ["--ledger-dark", "--ledger-ax5"] }
        app.launch()
        app.tabBars.buttons["账单"].tap()
    }

    override func tearDownWithError() throws { app?.terminate() }

    private func pick(_ field: String, _ choice: String) {
        if field == "account" {
            app.buttons["bills.filter.account"].tap()
            let option = app.buttons["bills.filter.account.option." + choice]
            if !option.isHittable { app.swipeUp() }
            option.tap()
        } else if field == "category" {
            app.buttons["bills.filter.category"].tap()
            let option = app.buttons["bills.filter.category.option." + choice]
            if !option.isHittable { app.swipeUp() }
            option.tap()
            app.buttons["bills.filter.category.done"].tap()
        } else if field == "kind" {
            let option = app.buttons["bills.filter.kind.option." + choice]
            if !option.exists {
                let more = app.buttons["bills.filter.kind.more"]
                if !more.isHittable { app.swipeUp() }
                more.tap()
            }
            if !option.isHittable { app.swipeUp() }
            option.tap()
        } else if field == "tag" {
            let option = app.buttons["bills.filter.tag.option." + choice]
            if !option.isHittable { app.swipeUp() }
            option.tap()
        }
    }

    private func subtotal(_ label: String) -> XCUIElement {
        app.descendants(matching: .any)["bills.summary.\(label)"].firstMatch
    }

    func testCategoryGridShowsGroupsAndRestoresAll() {
        app.buttons["bills.filter.open"].tap()
        let category = app.buttons["bills.filter.category"]
        category.tap()
        let all = app.buttons["bills.filter.category.all"]
        XCTAssertTrue(all.isSelected)
        XCTAssertTrue(app.staticTexts["支出"].exists)
        XCTAssertTrue(app.staticTexts["收入"].exists)
        XCTAssertTrue(app.staticTexts["转账及其他"].exists)
        XCTAssertTrue(app.buttons["bills.filter.category.option.还款"].exists)
        app.buttons["bills.filter.category.option.餐饮"].tap()
        let meal = app.buttons["bills.filter.subcategory.option.三餐"]
        let snack = app.buttons["bills.filter.subcategory.option.零食"]
        meal.tap()
        snack.tap()
        XCTAssertTrue(meal.isSelected && snack.isSelected)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "category-grid"
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["bills.filter.subcategory.all"].tap()
        XCTAssertFalse(meal.isSelected || snack.isSelected)
        app.buttons["bills.filter.category.option.购物"].tap()
        XCTAssertTrue(app.buttons["bills.filter.subcategory.option.日常"].exists)
        app.buttons["bills.filter.category.none"].tap()
        let done = app.buttons["bills.filter.category.done"]
        done.tap()
        XCTAssertTrue(category.label.contains("无分类"), category.label)
        app.buttons["应用"].tap()
        XCTAssertTrue(subtotal("命中笔数").label.contains("1"))
        XCTAssertTrue(app.buttons["bills.bill.grid-none"].exists)
        app.buttons["bills.filter.open"].tap()
        category.tap()
        all.tap()
        done.tap()
        XCTAssertTrue(category.label.contains("全部分类"))
        app.buttons["应用"].tap()
        XCTAssertFalse(app.buttons["bills.filter.active"].exists)
    }

    func testCategoryGridAtLargestTextSize() {
        app.buttons["bills.filter.open"].tap()
        let category = app.buttons["bills.filter.category"]
        if !category.isHittable { app.swipeUp() }
        category.tap()
        let meal = app.buttons["bills.filter.category.option.测试餐饮"]
        if !meal.isHittable { app.swipeUp() }
        meal.tap()
        let lunch = app.buttons["bills.filter.subcategory.option.测试午餐"]
        if !lunch.isHittable { app.swipeUp() }
        XCTAssertGreaterThanOrEqual(lunch.frame.height, 44)
        XCTAssertLessThanOrEqual(lunch.frame.maxX, app.frame.maxX)
        lunch.tap()
        XCTAssertTrue(lunch.isSelected)
        app.buttons["bills.filter.category.done"].tap()
        app.buttons["取消"].tap()
        XCTAssertFalse(app.buttons["bills.filter.active"].exists)
    }

    func testCombineAllFiveFiltersAndShowExactTotalsThenClear() {
        app.buttons["bills.filter.open"].tap()
        app.switches["bills.filter.dates"].switches.firstMatch.tap()
        pick("account", "测试现金")
        pick("category", "测试餐饮")
        pick("kind", "支出")
        pick("tag", "测试标签")
        XCTAssertTrue(app.descendants(matching: .any)["bills.filter.matchCount"].label.contains("1"))
        app.buttons["应用"].tap()

        let count = subtotal("命中笔数")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("1"))
        XCTAssertTrue(subtotal("支出").label.contains("1,234.81"))
        XCTAssertTrue(subtotal("收入").label.contains("0.00"))
        XCTAssertTrue(app.buttons["bills.customRange.title"].exists)
        XCTAssertFalse(app.buttons["bills.previousMonth"].exists)
        XCTAssertTrue(app.buttons["bills.bill.fixture-11"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["bills.bill.refunded"].exists)

        app.buttons["bills.filter.open"].tap()
        pick("account", "测试卡")
        XCTAssertTrue(app.descendants(matching: .any)["bills.filter.matchCount"].label.contains("无匹配"))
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
        let subcategories = app.buttons["bills.filter.category"]
        let lunch = app.buttons["bills.filter.subcategory.option.测试午餐"]
        let snack = app.buttons["bills.filter.subcategory.option.测试零食"]
        let done = app.buttons["bills.filter.category.done"]
        subcategories.tap()
        app.buttons["bills.filter.category.option.测试餐饮"].tap()
        XCTAssertTrue(app.buttons["bills.filter.subcategory.all"].isSelected)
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
        let lunchBill = app.buttons["bills.bill.fixture-11"]
        XCTAssertTrue(lunchBill.staticTexts["测试账单11"].exists)
        XCTAssertTrue(lunchBill.staticTexts["测试餐饮 › 测试午餐"].exists)
        let snackBill = app.buttons["bills.bill.fixture-snack"]
        XCTAssertTrue(snackBill.staticTexts["测试餐饮 › 测试零食"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-10"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-other-meal"].exists)
        let applied = app.buttons["bills.filter.active"]
        XCTAssertTrue(applied.label.contains("测试午餐"))
        XCTAssertTrue(applied.label.contains("测试零食"))

        app.buttons["bills.filter.open"].tap()
        XCTAssertTrue(subcategories.label.contains("测试午餐"))
        XCTAssertTrue(subcategories.label.contains("测试零食"))
        subcategories.tap()
        XCTAssertTrue(lunch.isSelected && snack.isSelected)
        lunch.tap()
        done.tap()
        app.buttons["应用"].tap()
        XCTAssertTrue(count.label.contains("1"))
        XCTAssertTrue(subtotal("支出").label.contains("5.00"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-snack"].exists)
        XCTAssertFalse(app.buttons["bills.bill.fixture-11"].exists)

        app.buttons["bills.filter.open"].tap()
        subcategories.tap()
        app.buttons["bills.filter.category.option.测试交通"].tap()
        XCTAssertTrue(app.buttons["bills.filter.subcategory.all"].isSelected)
        app.buttons["bills.filter.category.option.测试餐饮"].tap()
        XCTAssertFalse(snack.isSelected)
        done.tap()
        XCTAssertTrue(subcategories.label.contains("全部子分类"))
        app.buttons["应用"].tap()
        XCTAssertTrue(count.label.contains("3"))
        XCTAssertTrue(subtotal("支出").label.contains("1,257.81"))
        XCTAssertTrue(app.buttons["bills.bill.fixture-other-meal"].exists)
    }

    func testDatePresetsSingleChipRemovalAndCrossMonthCustomRange() {
        app.buttons["bills.filter.open"].tap()
        app.buttons["bills.filter.datePreset.今年"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["bills.filter.matchCount"].label.contains("0"))
        app.buttons["应用"].tap()

        let customTitle = app.buttons["bills.customRange.title"]
        XCTAssertTrue(customTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(customTitle.label.contains("今年"), customTitle.label)
        XCTAssertFalse(app.buttons["bills.previousMonth"].exists)
        XCTAssertFalse(app.segmentedControls.buttons["月"].exists)
        let novBill = app.buttons["bills.bill.fixture-11"]
        for _ in 0..<4 where !novBill.exists || !novBill.isHittable { app.swipeUp() }
        XCTAssertTrue(novBill.exists)
        let octBill = app.buttons["bills.bill.fixture-10"]
        for _ in 0..<4 where !octBill.exists || !octBill.isHittable { app.swipeUp() }
        XCTAssertTrue(octBill.exists)
        if !app.buttons["bills.filter.open"].isHittable { app.swipeDown() }

        app.buttons["bills.filter.open"].tap()
        pick("kind", "支出")
        pick("tag", "测试标签")
        XCTAssertTrue(app.descendants(matching: .any)["bills.filter.matchCount"].label.contains("2"))
        app.buttons["应用"].tap()

        let count = subtotal("命中笔数")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("2"))
        XCTAssertTrue(app.buttons["bills.filter.chip.days"].exists)
        XCTAssertTrue(app.buttons["bills.filter.chip.kind"].exists)
        XCTAssertTrue(app.buttons["bills.filter.chip.tag"].exists)

        app.buttons["bills.filter.remove.days"].tap()
        XCTAssertFalse(app.buttons["bills.filter.chip.days"].exists)
        XCTAssertTrue(app.buttons["bills.filter.chip.kind"].exists)
        XCTAssertTrue(app.buttons["bills.filter.chip.tag"].exists)
        XCTAssertTrue(app.buttons["bills.previousMonth"].waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("1"))

        app.buttons["bills.filter.open"].tap()
        app.buttons["bills.filter.category"].tap()
        app.buttons["bills.filter.category.option.测试餐饮"].tap()
        let clearCategory = app.buttons["bills.filter.category.clear"]
        XCTAssertTrue(clearCategory.waitForExistence(timeout: 5))
        clearCategory.tap()
        XCTAssertTrue(app.staticTexts["已选：全部分类"].exists)
        app.buttons["bills.filter.category.done"].tap()
        app.buttons["取消"].tap()
    }
}
