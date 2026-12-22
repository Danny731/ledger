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
        let all = app.segmentedControls["bills.period"].buttons["全部"]
        if !all.isHittable { app.swipeUp() }
        all.tap()
        let count = app.descendants(matching: .any)["bills.summary.笔数"].firstMatch
        XCTAssertTrue(count.label.contains("2"), count.label)
        let posted = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第1/3期")).firstMatch
        for _ in 0..<3 {
            if posted.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(posted.isHittable)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第2/3期")).firstMatch.exists)

        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.installments"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch.tap()
        let remaining = app.descendants(matching: .any)["installments.remaining"].firstMatch
        XCTAssertTrue(remaining.label.contains("2 期"))
    }

    func testBatchAndManualBillingUpdateCreditCardUnbilledEstimate() {
        app.tabBars.buttons["主页"].tap()
        app.segmentedControls.buttons["资产"].tap()
        let card = app.buttons["home.account.测试卡"]
        if !card.isHittable { app.swipeUp() }
        card.tap()
        XCTAssertTrue(app.navigationBars["测试卡"].exists)

        app.buttons["account.creditStatementDay"].tap()
        app.buttons["account.creditStatementDay.picker"].tap()
        app.buttons["12 日"].tap()
        app.buttons["保存"].tap()

        let unbilled = app.descendants(matching: .any)["account.creditUnbilled"].firstMatch
        XCTAssertTrue(unbilled.waitForExistence(timeout: 5))
        XCTAssertTrue(unbilled.label.contains("0.00"), unbilled.label)

        let batch = app.buttons["account.billInstallments"]
        XCTAssertTrue(batch.waitForExistence(timeout: 5))
        XCTAssertTrue(batch.label.contains("1 笔"))
        batch.tap()
        XCTAssertTrue(app.navigationBars["计入本期账单"].exists)
        app.buttons["installments.batchBill.confirm"].tap()
        XCTAssertTrue(unbilled.label.contains("215.00"), unbilled.label)

        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.installments"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch.tap()
        let second = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第2/3期")).firstMatch
        if !second.isHittable { app.swipeUp() }
        XCTAssertTrue(second.label.contains("11月17日"), second.label)
        second.tap()
        let clear = app.buttons["installments.bill.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(second.label.contains("待计入账单"))
    }

    func testEditingInstallmentPeriodAmountSyncsSubsequentAndUpdatesUnbilledEstimate() {
        // Configure statement day on 测试卡 first so unbilled estimate is visible later.
        app.tabBars.buttons["主页"].tap()
        app.segmentedControls.buttons["资产"].tap()
        let card = app.buttons["home.account.测试卡"]
        if !card.isHittable { app.swipeUp() }
        card.tap()
        app.buttons["account.creditStatementDay"].tap()
        app.buttons["account.creditStatementDay.picker"].tap()
        app.buttons["12 日"].tap()
        app.buttons["保存"].tap()

        // Edit period 2 amount + fee and sync to subsequent unbilled period 3.
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.installments"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试分期购买")).firstMatch.tap()
        let second = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第2/3期")).firstMatch
        if !second.isHittable { app.swipeUp() }
        second.tap()

        let editAmount = app.buttons["installments.amount.edit"]
        XCTAssertTrue(editAmount.waitForExistence(timeout: 5))
        editAmount.tap()

        let principal = app.textFields["installments.amount.principal"]
        XCTAssertTrue(principal.waitForExistence(timeout: 5))
        principal.tap()
        principal.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        principal.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 16) + "300.00")

        let fee = app.textFields["installments.amount.fee"]
        fee.tap()
        fee.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        fee.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 16) + "15.50")

        app.switches["installments.amount.applySubsequent"].switches.firstMatch.tap()
        let save = app.buttons["installments.amount.save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()

        // Payment sheet updates live to ¥315.50; now bill period 2 directly.
        let confirmBill = app.buttons["installments.bill.confirm"]
        XCTAssertTrue(confirmBill.waitForExistence(timeout: 5))
        confirmBill.tap()

        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(second.label.contains("315.50"), second.label)
        let third = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "第3/3期")).firstMatch
        if !third.isHittable { app.swipeUp() }
        XCTAssertTrue(third.label.contains("315.50"), third.label)

        // Verify credit card unbilled estimate reflects exact ¥315.50.
        app.tabBars.buttons["主页"].tap()
        let unbilled = app.descendants(matching: .any)["account.creditUnbilled"].firstMatch
        XCTAssertTrue(unbilled.waitForExistence(timeout: 5))
        XCTAssertTrue(unbilled.label.contains("315.50"), unbilled.label)
    }
}
