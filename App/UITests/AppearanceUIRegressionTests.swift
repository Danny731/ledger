import XCTest
import UIKit

@MainActor
final class AppearanceUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!
    private let accountName = "测试超长账户名称用于检查换行和完整显示"

    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws { app?.terminate() }

    private func launch(dark: Bool, size: String) {
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock", "--ledger-stress"]
        if dark { app.launchArguments.append("--ledger-dark") }
        if size == "ax5" {
            app.launchArguments += ["--ledger-ax5", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        } else if size == "xxxl" {
            app.launchArguments += ["--ledger-xxxl", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        }
        app.launch()
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<12 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func target(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.exists, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.width, 43.5, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.height, 43.5, file: file, line: line)
    }

    private func horizontalBounds(_ element: XCUIElement) {
        XCTAssertGreaterThanOrEqual(element.frame.minX, 0)
        XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.width + 1)
    }

    private func largestTextFlow(dark: Bool) {
        launch(dark: dark, size: "ax5")
        app.tabBars.buttons["账单"].tap()
        let bill = app.buttons["bills.bill.stress"]
        reveal(bill)
        XCTAssertFalse(bill.label.contains("另一个用于换行的标签"))
        XCTAssertEqual(bill.staticTexts["transaction.metadata"].label, accountName)
        let amount = bill.staticTexts["−9,876,543.21"]
        XCTAssertTrue(amount.exists)
        XCTAssertGreaterThan(amount.frame.height, 40, "必须实际使用辅助功能字号")
        horizontalBounds(amount)
        horizontalBounds(bill)
        XCTAssertGreaterThan(bill.frame.height, 200)

        app.buttons["addTransaction"].tap()
        for kind in ["expense", "income", "transfer"] {
            target(app.buttons["transaction.kind.\(kind)"])
            horizontalBounds(app.buttons["transaction.kind.\(kind)"])
        }
        let more = app.buttons["transaction.kind.more"]
        target(more)
        XCTAssertLessThan(more.frame.height, app.buttons["transaction.kind.expense"].frame.height * 1.5)
        XCTAssertFalse(app.buttons["transaction.keypad.1"].exists)
        app.buttons["transaction.kind.transfer"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "转入账户")).firstMatch.exists)
        let dateButton = app.buttons["ledger.date.日期"]
        reveal(dateButton)
        XCTAssertFalse(app.buttons["ledger.time.日期"].exists)
        target(dateButton)
        horizontalBounds(dateButton)
        dateButton.tap()
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        horizontalBounds(app.datePickers.firstMatch)
        app.buttons["完成"].tap()
        app.buttons["取消"].tap()

        app.tabBars.buttons["报表"].tap()
        target(app.buttons["report.previousMonth"])
        target(app.buttons["report.nextMonth"])
        app.buttons["report.section"].tap()
        app.buttons["日历"].tap()
        let day = app.buttons["calendar.day.1"]
        target(day)
        horizontalBounds(day)
        day.tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.empty"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成"].tap()

        app.tabBars.buttons["主页"].tap()
        app.buttons["home.page"].tap()
        app.buttons["资产"].tap()
        let account = app.buttons["home.account.\(accountName)"]
        reveal(account)
        target(account)
        horizontalBounds(account)
        account.tap()
        app.buttons["account.settings"].tap()
        let setting = app.switches["account.active"]
        reveal(setting)
        target(setting)
        app.buttons["account.settings.done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["accounts.management"].tap()
        for title in ["分类管理", "定时记账", "购物清单", "备份与恢复"] {
            let entry = app.buttons[title]
            reveal(entry)
            target(entry)
            horizontalBounds(entry)
        }
    }

    func testLightLargestTextRetainsContentAndReachableControls() { largestTextFlow(dark: false) }
    func testDarkLargestTextRetainsContentAndReachableControls() { largestTextFlow(dark: true) }

    func testLightHomeQuickEntryKeypadHasReadableDigits() {
        assertHomeQuickEntryKeypadContrast(dark: false)
    }

    func testDarkHomeQuickEntryKeypadHasReadableDigits() {
        assertHomeQuickEntryKeypadContrast(dark: true)
    }

    private func assertHomeQuickEntryKeypadContrast(dark: Bool) {
        launch(dark: dark, size: "default")
        app.buttons["addTransaction"].tap()
        let key = app.buttons["transaction.keypad.8"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["取消"].isHittable)
        guard let image = key.screenshot().image.cgImage else {
            return XCTFail("无法读取数字键截图")
        }
        let bounds = CGRect(x: CGFloat(image.width) * 0.3, y: CGFloat(image.height) * 0.2,
                            width: CGFloat(image.width) * 0.4, height: CGFloat(image.height) * 0.6)
        guard let center = image.cropping(to: bounds),
              let bitmap = CGContext(data: nil, width: center.width, height: center.height,
                                     bitsPerComponent: 8, bytesPerRow: center.width * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return XCTFail("无法读取数字键颜色")
        }
        bitmap.draw(center, in: CGRect(x: 0, y: 0, width: center.width, height: center.height))
        guard let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else {
            return XCTFail("数字键截图没有像素")
        }
        func linear(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let values = (0..<(center.width * center.height)).map { index in
            let offset = index * 4
            return 0.2126 * linear(pixels[offset]) + 0.7152 * linear(pixels[offset + 1]) + 0.0722 * linear(pixels[offset + 2])
        }.sorted()
        let low = values[values.count / 100]
        let high = values[values.count - 1 - values.count / 100]
        XCTAssertGreaterThanOrEqual((high + 0.05) / (low + 0.05), 4.5)
    }

    func testDarkDefaultSizeCalendarTargetsAndDrilldown() {
        launch(dark: true, size: "default")
        app.tabBars.buttons["报表"].tap()
        target(app.buttons["report.previousMonth"])
        app.segmentedControls.buttons["日历"].tap()
        for index in 1...30 { target(app.buttons["calendar.day.\(index)"]) }
        app.buttons["calendar.day.12"].tap()
        XCTAssertTrue(app.buttons["report.bill.fixture-11"].waitForExistence(timeout: 5))
        horizontalBounds(app.buttons["report.bill.fixture-11"])
        XCTAssertTrue(app.descendants(matching: .any)["report.detail.total"].firstMatch.label.contains("1,304.81"))
    }

    func testDarkExtraLargeTypeReportsAndBudgetRemainUsable() {
        launch(dark: true, size: "xxxl")
        app.tabBars.buttons["报表"].tap()
        app.segmentedControls.buttons["日历"].tap()
        let day = app.buttons["calendar.day.1"]
        target(day)
        horizontalBounds(day)
        app.segmentedControls.buttons["趋势"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.trend"].firstMatch.exists)
        app.buttons["预算"].tap()
        let over = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "已超支")).firstMatch
        reveal(over)
        horizontalBounds(over)
        app.buttons["添加分类预算…"].tap()
        XCTAssertTrue(app.navigationBars["添加分类预算"].exists)
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        app.buttons["取消"].tap()
    }

    func testDarkLargestTextCanEnterAmountAndSaveAfterSelectingAccount() {
        launch(dark: true, size: "ax5")
        app.buttons["addTransaction"].tap()
        let account = app.buttons["transaction.account"]
        reveal(account)
        account.tap()
        let cash = app.buttons["测试现金"]
        reveal(cash)
        cash.tap()
        XCTAssertTrue(account.label.contains("测试现金"))

        let amount = app.textFields["transaction.amount"]
        for _ in 0..<5 {
            if amount.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(amount.isHittable)
        amount.tap()
        amount.typeText("8.50")
        let done = app.buttons["transaction.dismissKeyboard"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        let save = app.navigationBars.buttons["保存"]
        XCTAssertTrue(save.isHittable)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.navigationBars["主页"].waitForExistence(timeout: 5))
    }
}
