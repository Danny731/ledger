import XCTest

@MainActor
final class AdvanceUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock", "--ledger-advances"]
        app.launch()
    }
    override func tearDownWithError() throws { app?.terminate() }

    private func check(_ name: String, _ amount: String) {
        let element = app.descendants(matching: .any)[name].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        XCTAssertTrue(element.label.contains(amount), element.label)
    }

    func testHistorySplitLinkAndWaive() {
        app.tabBars.buttons["账单"].tap()
        let count = app.descendants(matching: .any)["bills.summary.笔数"].firstMatch.label
        check("bills.summary.收入", "2,100.00")
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.advances"].tap()
        app.buttons["advances.mark"].tap()
        app.buttons["advances.expense.shared"].tap()
        app.segmentedControls.buttons["自定义"].tap()
        let value = app.textFields["advance.custom"]
        value.tap()
        value.typeText("300")
        check("advance.self", "100.00")
        app.buttons["advance.apply"].tap()
        let item = app.buttons["advances.item.shared"]
        XCTAssertTrue(item.waitForExistence(timeout: 6))
        item.tap()
        check("advances.outstanding", "300.00")
        app.buttons["advances.link"].tap()
        app.buttons["advances.income.shared-income"].tap()
        app.alerts.buttons["确认关联"].tap()
        check("advances.outstanding", "200.00")
        app.tabBars.buttons["账单"].tap()
        check("bills.summary.收入", "2,000.00")
        check("bills.summary.笔数", count)
        let linkedBill = app.buttons["bills.bill.shared-income"]
        if !linkedBill.exists || !linkedBill.isHittable { app.swipeUp() }
        XCTAssertTrue(linkedBill.waitForExistence(timeout: 5))
        linkedBill.tap()
        XCTAssertTrue(app.navigationBars["垫付详情"].waitForExistence(timeout: 5))
        check("advances.outstanding", "200.00")
        app.buttons["linkedBill.done"].tap()
        app.tabBars.buttons["主页"].tap()
        app.segmentedControls.buttons["资产"].tap()
        check("home.receivable.total", "620.00")
        // 示例账本原净资产 1,040.59，四人聚餐只负担 100。借出与待收本金抵消。
        check("home.netWorth.amount", "¥940.59")
        app.buttons["home.receivable.advances"].tap()
        item.tap()
        app.buttons["advances.waive"].tap()
        app.alerts.buttons["确认调整"].tap()
        check("advances.self", "300.00")
        check("advances.outstanding", "0.00")
    }

    func testNewSplitAndPartialRecovery() {
        app.buttons["addTransaction"].tap()
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        for key in ["8","0"] { app.buttons["transaction.keypad.\(key)"].tap() }
        app.buttons["transaction.advance"].tap()
        check("advance.due", "80.00")
        app.segmentedControls.buttons["平均分摊"].tap()
        check("advance.due", "40.00")
        app.buttons["advance.plus"].tap()
        app.buttons["advance.plus"].tap()
        XCTAssertEqual(app.textFields["advance.people"].value as? String, "4")
        check("advance.self", "20.00")
        check("advance.due", "60.00")
        app.buttons["advance.apply"].tap()
        check("transaction.advance", "60.00")
        app.buttons["保存"].tap()
        app.tabBars.buttons["工具"].tap()
        check("tools.advances", "60.00")
        app.buttons["tools.advances"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'advances.item.'")).firstMatch.tap()
        app.buttons["advances.record"].tap()
        let amount = app.textFields["advances.amount"]
        amount.tap()
        amount.typeText("15")
        app.buttons["advances.account"].tap()
        app.buttons["测试卡"].tap()
        app.buttons["保存"].tap()
        check("advances.outstanding", "45.00")
        check("advances.self", "20.00")
        app.tabBars.buttons["主页"].tap()
        let recentRecovery = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "垫付收回")).firstMatch
        if !recentRecovery.exists || !recentRecovery.isHittable { app.swipeUp() }
        XCTAssertTrue(recentRecovery.waitForExistence(timeout: 5))
        recentRecovery.tap()
        XCTAssertTrue(app.navigationBars["垫付详情"].waitForExistence(timeout: 5))
        check("advances.outstanding", "45.00")
        app.buttons["linkedBill.done"].tap()
    }
}
