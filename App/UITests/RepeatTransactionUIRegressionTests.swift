import XCTest

@MainActor
final class RepeatTransactionUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock"]
        app.launch()
        app.tabBars.buttons["账单"].tap()
    }

    override func tearDownWithError() throws { app?.terminate() }

    private func reveal(_ item: XCUIElement) {
        for _ in 0..<6 {
            if item.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(item.isHittable)
    }

    func testRepeatPrefillsDraftAndOnlySavingAddsABillDatedToday() {
        let source = app.buttons["bills.bill.fixture-11"]
        let repeatAction = app.buttons["再记一笔"]
        let count = app.descendants(matching: .any)["bills.summary.笔数"].firstMatch
        let initialCount = count.label
        reveal(source)
        source.swipeRight()
        repeatAction.tap()
        XCTAssertTrue(app.navigationBars["再记一笔"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        for _ in 0..<4 {
            if count.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(count.exists)
        XCTAssertEqual(count.label, initialCount)

        reveal(source)
        source.swipeRight()
        repeatAction.tap()
        let amount = app.textFields["transaction.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        XCTAssertEqual(amount.value as? String, "1234.56")
        XCTAssertTrue(app.buttons["transaction.account"].label.contains("测试现金"))
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "12.34")
        XCTAssertEqual(amount.value as? String, "12.34")
        app.buttons["transaction.dismissKeyboard"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试餐饮")).firstMatch.exists)
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试午餐")).firstMatch.exists)
        let note = app.textFields.matching(NSPredicate(format: "value == %@", "测试账单11")).firstMatch
        XCTAssertTrue(note.exists)
        app.buttons["保存"].tap()

        let result = app.buttons.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "测试账单11", "−12.34"))
        XCTAssertTrue(result.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.firstMatch.staticTexts["transaction.metadata"].label, "测试现金")
        XCTAssertTrue(app.staticTexts["11月17日"].exists)
        reveal(source)
        XCTAssertTrue(source.label.contains("−1,234.81"))
        XCTAssertEqual(source.staticTexts["transaction.metadata"].label, "测试现金")
        XCTAssertTrue(app.staticTexts["11月12日"].exists)
    }
}
