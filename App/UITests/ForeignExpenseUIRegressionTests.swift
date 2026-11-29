import XCTest

@MainActor
final class ForeignExpenseUIRegressionTests: XCTestCase {
    func testOutOfRangeQuoteExplainsFailureAndKeepsHistoryReachable() {
        let app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--fx-reset-currencies"]
        app.launch()
        defer { app.terminate() }
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.currency"].tap()
        let input = app.textFields["exchange.amount"]
        input.tap()
        input.typeText("99999999999999999999\n")
        let issue = app.staticTexts["exchange.amountIssue"]
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertEqual(issue.label, "折算金额超出可记账范围。")
        XCTAssertFalse(app.buttons["exchange.record"].exists)
        XCTAssertTrue(app.buttons["exchange.history"].isHittable)
    }

    func testCurrencyVisibilityPersistsAndKeepsAValidSource() {
        let app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--fx-reset-currencies"]
        app.launch()
        defer { app.terminate() }
        func openConverter() {
            app.tabBars.buttons["工具"].tap()
            app.buttons["tools.currency"].tap()
        }
        openConverter()
        app.buttons["exchange.currencies"].tap()
        app.switches["exchange.visible.USD"].switches.firstMatch.tap()
        XCTAssertFalse(app.switches["exchange.visible.JPY"].isEnabled)
        app.buttons["exchange.currencies.save"].tap()
        XCTAssertTrue(app.buttons["exchange.source"].label.contains("JPY"))
        let input = app.textFields["exchange.amount"]
        input.tap()
        input.typeText("2000\n")
        XCTAssertFalse(app.descendants(matching: .any)["exchange.result.USD"].exists)

        app.terminate()
        app.launchArguments.removeAll { $0 == "--fx-reset-currencies" }
        app.launch()
        openConverter()
        XCTAssertTrue(app.buttons["exchange.source"].label.contains("JPY"))
        app.buttons["exchange.currencies"].tap()
        XCTAssertEqual(app.switches["exchange.visible.USD"].value as? String, "0")
        XCTAssertEqual(app.switches["exchange.visible.JPY"].value as? String, "1")
        app.switches["exchange.visible.EUR"].switches.firstMatch.tap()
        app.buttons["取消"].tap()
        app.buttons["exchange.currencies"].tap()
        XCTAssertEqual(app.switches["exchange.visible.EUR"].value as? String, "0")
        app.switches["exchange.visible.EUR"].switches.firstMatch.tap()
        app.buttons["exchange.currencies.save"].tap()
        app.textFields["exchange.amount"].tap()
        app.textFields["exchange.amount"].typeText("2000\n")
        XCTAssertTrue(app.descendants(matching: .any)["exchange.result.EUR"].firstMatch.waitForExistence(timeout: 5))
    }

    func testOfflineWithoutCacheRequiresActualDebit() {
        let app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--fx-empty-cache", "--fx-offline"]
        app.launch()
        defer { app.terminate() }
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.currency"].tap()
        let input = app.textFields["exchange.amount"]
        input.tap()
        input.typeText("123\n")
        app.buttons["exchange.record"].tap()
        XCTAssertTrue(app.staticTexts["缺少参考汇率，请按实际人民币扣款记账。"].exists)
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        app.buttons["取消"].tap()
        XCTAssertTrue(app.buttons["exchange.record"].exists)
    }

    func testCancelThenSaveActualDebitAndReopenQuote() {
        let app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock",
                               "-exchangeSourceCurrency", "JPY", "-lastTransactionAccount", "测试现金"]
        app.launch()
        defer { app.terminate() }
        app.tabBars.buttons["账单"].tap()
        let summary = app.descendants(matching: .any)["bills.summary.笔数"].firstMatch
        let initial = summary.label
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.currency"].tap()
        let input = app.textFields["exchange.amount"]
        input.tap()
        input.typeText("1280+720\n")
        let record = app.buttons["exchange.record"]
        let quote = app.staticTexts["exchange.cny"]
        let history = app.buttons["exchange.history"]
        XCTAssertTrue(quote.waitForExistence(timeout: 5))
        XCTAssertEqual(quote.label, "¥100.00")
        XCTAssertLessThan(input.frame.maxY, quote.frame.minY)
        XCTAssertLessThan(quote.frame.maxY, record.frame.minY)
        if !history.isHittable { app.swipeUp() }
        XCTAssertGreaterThan(history.frame.minY, record.frame.minY)
        if !record.isHittable { app.swipeDown() }
        record.tap()
        let amount = app.textFields["transaction.amount"]
        XCTAssertEqual(amount.value as? String, "100.00")
        app.buttons["取消"].tap()
        app.tabBars.buttons["账单"].tap()
        XCTAssertEqual(summary.label, initial)
        app.tabBars.buttons["工具"].tap()
        record.tap()
        amount.tap()
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "98.30")
        app.buttons["transaction.dismissKeyboard"].tap()
        if !app.buttons["保存"].isEnabled {
            app.buttons["transaction.account"].tap()
            app.buttons["测试现金"].tap()
        }
        app.buttons["保存"].tap()
        app.tabBars.buttons["账单"].tap()
        let saved = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "−98.30"))
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.count, 1)
        saved.firstMatch.tap()
        XCTAssertEqual(amount.value as? String, "98.30")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "2026-11-16")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "JPY")).firstMatch.exists)
    }
}
