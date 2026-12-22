import XCTest

@MainActor
final class LoanUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock", "--ledger-loans"]
        app.launch()
    }

    override func tearDownWithError() throws { app?.terminate() }

    private func readout(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testLinkExistingIncomeWithoutDuplicateThenRecordTheRemainder() {
        app.tabBars.buttons["账单"].tap()
        let count = readout("bills.summary.笔数").label
        XCTAssertTrue(readout("bills.summary.收入").label.contains("4,400.00"))

        app.tabBars.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["tools.loans"].label.contains("待收 ¥4,200.00"))
        app.buttons["tools.loans"].tap()
        app.buttons["loans.loan.test-loan"].tap()
        XCTAssertTrue(readout("loans.outstanding").label.contains("4,200.00"))
        app.buttons["loans.link"].tap()
        app.buttons["loans.income.test-loan-income"].tap()
        app.alerts.buttons["确认关联"].tap()
        let outstanding = readout("loans.outstanding")
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("1,800.00"))

        app.tabBars.buttons["账单"].tap()
        XCTAssertEqual(readout("bills.summary.笔数").label, count)
        XCTAssertTrue(readout("bills.summary.收入").label.contains("2,000.00"))
        let linkedLoanBill = app.buttons["bills.bill.test-loan-income"]
        if !linkedLoanBill.exists || !linkedLoanBill.isHittable { app.swipeUp() }
        XCTAssertTrue(linkedLoanBill.waitForExistence(timeout: 5))
        linkedLoanBill.tap()
        XCTAssertTrue(app.navigationBars["借出详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(readout("loans.outstanding").label.contains("1,800.00"))
        app.buttons["linkedBill.done"].tap()
        app.tabBars.buttons["工具"].tap()
        app.buttons["loans.record"].tap()
        let amount = app.textFields["loans.amount"]
        amount.tap()
        amount.typeText("1800")
        app.buttons["loans.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["本金已收清"].waitForExistence(timeout: 5))
        XCTAssertTrue(readout("loans.received").label.contains("4,200.00"))
        XCTAssertTrue(readout("loans.outstanding").label.contains("0.00"))
        app.tabBars.buttons["主页"].tap()
        let recentRecovery = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "本金收回")).firstMatch
        if !recentRecovery.exists || !recentRecovery.isHittable { app.swipeUp() }
        XCTAssertTrue(recentRecovery.waitForExistence(timeout: 5))
        recentRecovery.tap()
        XCTAssertTrue(app.navigationBars["借出详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["本金已收清"].waitForExistence(timeout: 5))
        app.buttons["linkedBill.done"].tap()
    }
}
