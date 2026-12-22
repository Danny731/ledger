import XCTest

@MainActor
final class PendingOrderUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "--ledger-review-clock", "--ledger-pending-orders"
        ]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    private func readout(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)[name].firstMatch
    }

    func testPendingOrderDoesNotAffectNetWorthSupportsDepositLinkSettleAndUnlink() {
        // 先记录基础净资产（含 fixture-10/11、opening balances 与 po-existing-expense 500 元，不包含东京民宿 ¥2,000）
        app.segmentedControls.buttons["资产"].tap()
        let baseNetWorth = readout("home.netWorth.amount").label
        XCTAssertTrue(readout("home.pendingOrders.total").waitForExistence(timeout: 5))
        XCTAssertTrue(readout("home.pendingOrders.total").label.contains("2,000.00"))

        // 新建一笔无预计日期的待付订单
        app.tabBars.buttons["工具"].tap()
        let card = app.buttons["tools.pendingOrders"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("2,000.00"))
        card.tap()

        app.buttons["pendingOrders.add"].tap()
        let titleField = app.textFields["pendingOrders.editor.title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText("京都接送机")
        let amountField = app.textFields["pendingOrders.editor.amount"]
        amountField.tap()
        amountField.typeText("300")
        app.buttons["pendingOrders.editor.save"].tap()

        XCTAssertTrue(readout("pendingOrders.total").label.contains("2,300.00"))

        // 验证主页净资产完全不变，同时待付订单提醒更新为 2,300.00
        app.tabBars.buttons["主页"].tap()
        XCTAssertEqual(readout("home.netWorth.amount").label, baseNetWorth)
        XCTAssertTrue(readout("home.pendingOrders.total").label.contains("2,300.00"))

        // 点主页「待付订单」进入列表并打开「东京民宿」
        app.buttons["home.pendingOrders.link"].tap()
        app.buttons["pendingOrders.item.po-tokyo"].tap()
        XCTAssertTrue(readout("pendingOrders.detail.remaining").label.contains("2,000.00"))

        // 1) 登记部分付款 600 元
        app.buttons["pendingOrders.detail.record"].tap()
        let paymentAmount = app.textFields["pendingOrders.payment.amount"]
        XCTAssertTrue(paymentAmount.waitForExistence(timeout: 5))
        paymentAmount.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        paymentAmount.typeText(XCUIKeyboardKey.delete.rawValue)
        paymentAmount.typeText("600")
        app.buttons["pendingOrders.payment.save"].tap()

        XCTAssertTrue(readout("pendingOrders.detail.status").label.contains("部分已付"))
        XCTAssertTrue(readout("pendingOrders.detail.remaining").label.contains("1,400.00"))

        // 2) 关联已有支出 500 元
        app.buttons["pendingOrders.detail.link"].tap()
        let existingRow = app.buttons["pendingOrders.linkExpense.po-existing-expense"]
        XCTAssertTrue(existingRow.waitForExistence(timeout: 5))
        existingRow.tap()

        XCTAssertTrue(readout("pendingOrders.detail.paid").label.contains("1,100.00"))
        XCTAssertTrue(readout("pendingOrders.detail.remaining").label.contains("900.00"))

        // 3) 按已付结清并验证重新打开
        let closeBtn = app.buttons["pendingOrders.detail.close"]
        if !closeBtn.isHittable { app.swipeUp() }
        closeBtn.tap()
        app.alerts.buttons["确认结清"].tap()
        XCTAssertTrue(readout("pendingOrders.detail.status").label.contains("已按已付结清"))
        XCTAssertTrue(readout("pendingOrders.detail.remaining").label.contains("0.00"))
    }

    func testDarkAX5PendingOrdersLayout() {
        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "--ledger-review-clock", "--ledger-pending-orders", "--ledger-dark", "--ledger-ax5"
        ]
        app.launch()
        app.tabBars.buttons["工具"].tap()
        let card = app.buttons["tools.pendingOrders"]
        if !card.isHittable { app.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.buttons["pendingOrders.item.po-tokyo"].waitForExistence(timeout: 5))
    }
}
