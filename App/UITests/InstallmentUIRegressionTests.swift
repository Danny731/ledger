import XCTest

@MainActor
final class InstallmentUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ledger-review-clock", "--ledger-installments"]
        if name.contains("testPendingPeriodLinksToExistingCardPayment") {
            app.launchArguments.append("--ledger-installment-link-payment")
        }
        app.launch()
    }

    override func tearDownWithError() throws { app?.terminate() }

    func testInstallmentsShowNextDateAndOpenTheExistingPurchase() {
        app.tabBars.buttons["工具"].tap()
        let installmentStatus = app.buttons["tools.installments"].label
        XCTAssertTrue(installmentStatus.contains("下次到期"))
        XCTAssertTrue(installmentStatus.contains("2026年12月12日"))
        app.buttons["tools.installments"].tap()
        let plan = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch
        XCTAssertTrue(plan.waitForExistence(timeout: 5))
        XCTAssertTrue(plan.label.contains("1/3 期已入账"))
        XCTAssertTrue(plan.label.contains("430.00"))
        plan.tap()
        let remaining = app.descendants(matching: .any)["installments.remaining"].firstMatch
        XCTAssertTrue(remaining.label.contains("2 期"))
        let next = app.descendants(matching: .any)["installments.next"].firstMatch
        XCTAssertTrue(next.label.contains("2026年12月12日"))
        app.buttons["installments.purchase"].tap()
        XCTAssertTrue(app.navigationBars["编辑账单"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["transaction.amount"].value as? String, "630.00")
    }

    func testPendingPeriodLinksToExistingCardPaymentAndKeepsOtherPeriodPending() {
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.installments"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch.tap()
        let second = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第2/3期")).firstMatch
        if !second.isHittable { app.swipeUp() }
        second.tap()
        XCTAssertTrue(app.navigationBars["关联信用卡还款"].exists)
        XCTAssertFalse(app.buttons["确认关联"].isEnabled)
        app.buttons["installments.payment.candidate.combined-card-payment"].tap()
        app.buttons["确认关联"].tap()
        XCTAssertTrue(app.navigationBars["分期详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(second.label.contains("已入账"))
        XCTAssertTrue(second.label.contains("已关联信用卡还款"))
        let third = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第3/3期")).firstMatch
        XCTAssertTrue(third.label.contains("待还"))
    }

    func testCardActivityHidesPendingPeriodsAndKeepsPostedPayment() {
        app.tabBars.buttons["主页"].tap()
        app.segmentedControls.buttons["资产"].tap()
        let card = app.buttons["home.account.测试卡"]
        if !card.isHittable { app.swipeUp() }
        card.tap()
        XCTAssertTrue(app.navigationBars["测试卡"].exists)
        let balance = app.descendants(matching: .any)["account.balance"].firstMatch
        XCTAssertTrue(balance.label.contains("-420.00"))
        let posted = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第1/3期")).firstMatch
        for _ in 0..<3 {
            if posted.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(posted.isHittable)
        XCTAssertTrue(app.staticTexts["账户流水（2 笔）"].exists)

        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.installments"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch.tap()
        let remaining = app.descendants(matching: .any)["installments.remaining"].firstMatch
        XCTAssertTrue(remaining.label.contains("2 期"))
    }
}
