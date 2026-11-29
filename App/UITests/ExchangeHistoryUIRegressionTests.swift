import XCTest

@MainActor
final class ExchangeHistoryUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(offline: Bool = false) {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ledger-review-clock", "--fx-reset-currencies"]
        if offline { app.launchArguments.append("--fx-history-offline") }
        app.launch()
        app.tabBars.buttons["工具"].tap()
        app.buttons["tools.currency"].tap()
        app.buttons["exchange.history"].tap()
    }

    override func tearDownWithError() throws { app?.terminate() }

    func testPresetRangesChartSelectionAndCustomRange() {
        launch()
        let range = app.staticTexts["exchange.history.range"]
        let selected = app.staticTexts["exchange.history.selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertTrue(range.label.contains("2026-11-11"))
        XCTAssertTrue(selected.label.contains("2026-11-17"))
        let chart = app.descendants(matching: .any)["exchange.history.chart"].firstMatch
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).tap()
        XCTAssertFalse(selected.label.contains("2026-11-17"))
        XCTAssertTrue(selected.label.contains("CNY"))

        app.segmentedControls.buttons["30天"].tap()
        XCTAssertTrue(range.label.contains("2026-10-19"))
        app.segmentedControls.buttons["90天"].tap()
        XCTAssertTrue(range.label.contains("2026-08-20"))
        app.segmentedControls.buttons["自定义"].tap()
        app.buttons["exchange.history.custom"].tap()
        XCTAssertTrue(app.datePickers["exchange.history.start"].exists)
        XCTAssertTrue(app.datePickers["exchange.history.end"].exists)
        app.datePickers["exchange.history.start"].tap()
        app.buttons["Tuesday, October 20"].tap()
        app.navigationBars["选择日期范围"].staticTexts["选择日期范围"].tap()
        app.buttons["exchange.history.apply"].tap()
        XCTAssertTrue(range.label.contains("2026-10-20"))
        XCTAssertTrue(selected.waitForExistence(timeout: 5))

        app.swipeUp()
        app.buttons["每日汇率"].tap()
        let day = app.buttons["exchange.history.day.2026-11-16"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        app.swipeDown()
        XCTAssertTrue(selected.label.contains("2026-11-16"))
    }

    func testOfflineShowsRetryAndKeepsRangeControlsAvailable() {
        launch(offline: true)
        let retry = app.buttons["exchange.history.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["exchange.history.chart"].exists)
        app.segmentedControls.buttons["30天"].tap()
        XCTAssertTrue(app.staticTexts["exchange.history.range"].label.contains("2026-10-19"))
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
    }
}
