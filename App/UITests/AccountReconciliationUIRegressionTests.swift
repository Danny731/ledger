import XCTest

@MainActor
final class AccountReconciliationUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws { app?.terminate() }

    private func openCard(darkLarge: Bool = false) {
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock"]
        if darkLarge { app.launchArguments += ["--ledger-dark", "--ledger-ax5"] }
        app.launch()
        if darkLarge {
            app.buttons["home.page"].tap()
            app.buttons["资产"].tap()
        } else {
            app.segmentedControls.buttons["资产"].tap()
        }
        let card = app.buttons["home.account.测试卡"]
        reveal(card)
        card.tap()
        XCTAssertTrue(app.navigationBars["测试卡"].waitForExistence(timeout: 5))
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<8 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func row(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func testConfirmNegativeActualBalanceCreatesOneSignedAdjustment() {
        openCard()
        let open = app.buttons["account.reconcile"]
        open.tap()
        XCTAssertTrue(row("reconcile.book").label.contains("0.00"))
        let confirm = app.buttons["reconcile.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        let actual = app.textFields["reconcile.actual"]
        actual.tap()
        actual.typeText("-123.45")
        XCTAssertTrue(row("reconcile.difference").label.contains("-123.45"))
        confirm.tap()

        XCTAssertTrue(app.navigationBars["测试卡"].waitForExistence(timeout: 5))
        XCTAssertTrue(row("account.balance").label.contains("-123.45"))
        let adjustments = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "余额校准 0.00 → -123.45"))
        reveal(adjustments.firstMatch)
        XCTAssertEqual(adjustments.count, 1)
        XCTAssertTrue(adjustments.firstMatch.label.contains("−123.45"))

        app.navigationBars["测试卡"].buttons.element(boundBy: 0).tap()
        let updatedCard = app.buttons["home.account.测试卡"]
        reveal(updatedCard)
        XCTAssertTrue(updatedCard.label.contains("待录入账单"))
    }

    func testMatchingAndCancelledPreviewsDoNotCreateABillAtLargestTextSize() {
        openCard(darkLarge: true)
        let open = app.buttons["account.reconcile"]
        reveal(open)
        open.tap()
        let actual = app.textFields["reconcile.actual"]
        reveal(actual)
        actual.tap()
        actual.typeText("0")
        XCTAssertFalse(app.buttons["reconcile.confirm"].isEnabled)
        actual.typeText(".001")
        XCTAssertFalse(app.buttons["reconcile.confirm"].isEnabled)
        app.buttons["取消"].tap()

        reveal(open)
        open.tap()
        reveal(actual)
        actual.tap()
        actual.typeText("20")
        XCTAssertTrue(app.buttons["reconcile.confirm"].isEnabled)
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["测试卡"].waitForExistence(timeout: 5))
        let balance = row("account.balance")
        for _ in 0..<4 {
            if balance.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(balance.isHittable)
        XCTAssertTrue(balance.label.contains("0.00"))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "余额校准 0.00")).firstMatch.exists)
    }
}
