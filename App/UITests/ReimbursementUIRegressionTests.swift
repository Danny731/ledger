import XCTest

@MainActor
final class ReimbursementUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "--ledger-review-clock", "--ledger-reimbursement"]
        app.launch()
    }

    override func tearDownWithError() throws { app?.terminate() }

    private func readout(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)[name].firstMatch
    }

    private func record(_ amount: String) {
        app.buttons["reimbursements.record"].tap()
        let field = app.textFields["reimbursements.amount"]
        field.tap()
        field.typeText(amount)
        app.buttons["reimbursements.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(readout("reimbursements.received").waitForExistence(timeout: 5))
    }

    func testToolsCreatesTripRecordsTwoReceiptsAndClosesRemainder() {
        XCTAssertEqual(app.tabBars.firstMatch.buttons.allElementsBoundByIndex.map(\.label), ["主页", "账单", "报表", "工具"])
        app.tabBars.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["tools.reimbursements"].label.contains("2 笔待报销"))
        app.buttons["tools.reimbursements"].tap()
        app.buttons["reimbursements.empty.create"].tap()
        let name = app.textFields["reimbursements.title"]
        name.tap()
        name.typeText("测试出差")
        app.buttons["reimbursements.expense.fixture-11"].tap()
        app.buttons["reimbursements.expense.fixture-10"].tap()
        app.buttons["保存"].tap()

        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "测试出差")).firstMatch.tap()
        XCTAssertTrue(readout("reimbursements.pending").label.contains("2,469.62"))
        record("800")
        XCTAssertTrue(readout("reimbursements.status").label.contains("部分到账"))
        XCTAssertTrue(readout("reimbursements.pending").label.contains("1,669.62"))
        record("500")
        XCTAssertTrue(readout("reimbursements.received").label.contains("1,300.00"))
        app.buttons["reimbursements.close"].tap()
        app.alerts.buttons["确认结清"].tap()
        XCTAssertTrue(readout("reimbursements.status").label.contains("已结清"))
        XCTAssertTrue(readout("reimbursements.selfPaid").label.contains("1,169.62"))

        app.tabBars.buttons["账单"].tap()
        let expense = readout("bills.summary.支出")
        let income = readout("bills.summary.收入")
        XCTAssertTrue(expense.label.contains("1,247.42"))
        XCTAssertTrue(income.label.contains("2,000.00"))
        let receipt = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "报销到账")).firstMatch
        if !receipt.exists || !receipt.isHittable { app.swipeUp() }
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        receipt.tap()
        XCTAssertTrue(app.navigationBars["测试出差"].waitForExistence(timeout: 5))
        XCTAssertTrue(readout("reimbursements.status").label.contains("已结清"))
        app.buttons["linkedBill.done"].tap()
        if !app.buttons["bills.previousMonth"].isHittable { app.swipeDown() }
        app.buttons["bills.previousMonth"].tap()
        XCTAssertTrue(expense.label.contains("0.00"))

        app.tabBars.buttons["主页"].tap()
        app.segmentedControls.buttons["资产"].tap()
        XCTAssertEqual(app.staticTexts["home.netWorth.amount"].label, "¥2,340.59")
    }

    func testEmptyStateCanRecordFirstReimbursableExpense() {
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ledger-reimbursement" }
        app.launch()
        app.tabBars.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["tools.reimbursements"].label.contains("暂无待报销"))
        XCTAssertTrue(app.buttons["tools.loans"].label.contains("暂无待收"))
        XCTAssertTrue(app.buttons["tools.installments"].label.contains("暂无待还"))
        app.buttons["tools.reimbursements"].tap()
        let add = app.buttons["reimbursements.empty.record"]
        add.tap()
        XCTAssertTrue(app.navigationBars["记一笔"].waitForExistence(timeout: 5))
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["transaction.keypad.8"].tap()
        app.buttons["保存"].tap()
        let create = app.buttons["reimbursements.empty.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertTrue(create.label.contains("1 笔"))
        create.tap()
        XCTAssertTrue(app.navigationBars["新建报销单"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "identifier BEGINSWITH %@", "reimbursements.expense.")).firstMatch.exists)
    }
}
