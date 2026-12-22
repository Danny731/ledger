import XCTest

@MainActor
final class HomeUIRegressionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws { app?.terminate() }

    private func launch(_ options: [String] = ["--ledger-review", "--ledger-home"]) {
        app = XCUIApplication(bundleIdentifier: "pro.floatingo.ledger.uitesting")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--ledger-review-clock"] + options
        app.launch()
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<5 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func beginDraft() {
        app.buttons["addTransaction"].tap()
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        app.buttons["transaction.category.测试餐饮"].tap()
        app.buttons["transaction.subcategory.choice.测试午餐"].tap()
        for key in ["1", "2", ".", "3", "4"] {
            app.buttons["transaction.keypad.\(key)"].tap()
        }
    }

    private func assertDraftRestored() {
        let amount = app.textFields["transaction.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        XCTAssertEqual(amount.value as? String, "12.34")
        XCTAssertEqual(app.staticTexts["transaction.categorySummary"].label, "测试餐饮 › 测试午餐")
        XCTAssertTrue(app.buttons["transaction.account"].label.contains("测试现金"))
    }

    func testQuickEntryKeepsDraftWhenSwitchingApps() {
        launch()
        beginDraft()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.activate()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 5))
        app.activate()
        assertDraftRestored()
        app.buttons["取消"].tap()
    }

    func testQuickEntryRestoresAfterRelaunchAndClearsOnCancel() {
        launch()
        beginDraft()
        let note = app.descendants(matching: .any)["transaction.note"].firstMatch
        note.tap()
        app.typeText("Lunch note")
        app.buttons["transaction.dismissKeyboard"].tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.terminate()
        app.launchArguments.append("--ledger-restore-quick-draft")
        app.launch()
        assertDraftRestored()
        XCTAssertEqual(note.value as? String, "Lunch note")
        app.buttons["取消"].tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["主页"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["transaction.amount"].exists)
        app.buttons["addTransaction"].tap()
        XCTAssertEqual(app.textFields["transaction.amount"].value as? String, "0.00")
        app.buttons["取消"].tap()
    }

    func testHomeShowsMonthlyBillsAndSwipesToGroupedAssetsAndBack() {
        launch()
        XCTAssertTrue(app.tabBars.buttons["主页"].isSelected)
        let balance = app.staticTexts["home.balance.amount"]
        XCTAssertEqual(balance.label, "¥703.59")
        XCTAssertTrue(app.staticTexts["近三日账单"].exists)
        let today = app.buttons["home.bill.home-today"]
        reveal(today)
        XCTAssertEqual(today.staticTexts["transaction.metadata"].label, "测试现金")
        XCTAssertFalse(today.label.contains("11月17日"))
        today.tap()
        XCTAssertTrue(app.textFields["transaction.amount"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        reveal(app.buttons["home.bill.home-two-days-ago"])
        XCTAssertFalse(app.buttons["home.bill.home-too-old"].exists)

        app.swipeLeft()
        let netWorth = app.staticTexts["home.netWorth.amount"]
        XCTAssertTrue(netWorth.waitForExistence(timeout: 5))
        XCTAssertTrue(netWorth.isHittable)
        XCTAssertEqual(netWorth.label, "¥1,058.79")
        let account = app.buttons["home.account.测试现金"]
        reveal(account)
        let accountCell = app.cells.containing(.button, identifier: "home.account.测试现金").firstMatch
        if accountCell.exists {
            XCTAssertGreaterThanOrEqual(accountCell.frame.minX, 12)
            XCTAssertEqual(accountCell.frame.minX, app.frame.maxX - accountCell.frame.maxX, accuracy: 4)
        }
        account.tap()
        XCTAssertTrue(app.navigationBars["测试现金"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.swipeRight()
        XCTAssertTrue(app.segmentedControls.buttons["本月"].isSelected)
        XCTAssertTrue(app.buttons["home.bill.home-two-days-ago"].isHittable)
    }

    func testHomeAndBillsUseMatchingBalanceTypography() {
        launch()
        let homeBalance = app.staticTexts["home.balance.amount"]
        let label = homeBalance.label
        let size = homeBalance.frame.size
        app.tabBars.buttons["账单"].tap()
        let periodBalance = app.staticTexts["bills.summary.balance"]
        XCTAssertEqual(periodBalance.label, label)
        XCTAssertEqual(periodBalance.frame.height, size.height, accuracy: 1)
    }

    func testBudgetIsThirdHomePageAndSharesSettingsWithReports() {
        launch([])
        let pages = app.segmentedControls["home.page"]
        XCTAssertEqual(pages.buttons.allElementsBoundByIndex.map(\.label), ["本月", "资产", "预算"])
        pages.buttons["资产"].tap()
        app.swipeLeft()
        XCTAssertTrue(pages.buttons["预算"].isSelected)
        XCTAssertTrue(app.navigationBars["主页"].exists)
        XCTAssertFalse(app.buttons["accounts.add"].exists)

        let setupBudget = app.buttons["设置总预算…"]
        XCTAssertTrue(setupBudget.waitForExistence(timeout: 5))
        let setupBudgetCell = app.cells.containing(.button, identifier: "设置总预算…").firstMatch
        if setupBudgetCell.exists {
            XCTAssertGreaterThanOrEqual(setupBudgetCell.frame.minX, 12)
            XCTAssertEqual(setupBudgetCell.frame.minX, app.frame.maxX - setupBudgetCell.frame.maxX, accuracy: 4)
        }
        setupBudget.tap()
        let amount = app.textFields["budget.amount"]
        amount.tap()
        amount.typeText("2500")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.progressIndicators["budget.progress.total"].waitForExistence(timeout: 5))

        app.tabBars.buttons["报表"].tap()
        app.navigationBars.buttons["预算"].tap()
        XCTAssertTrue(app.staticTexts["1,312.61 / 2,500.00"].waitForExistence(timeout: 5))
        app.buttons.containing(.staticText, identifier: "1,312.61 / 2,500.00").firstMatch.tap()
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "3000")
        app.buttons["保存"].tap()
        app.tabBars.buttons["主页"].tap()
        XCTAssertTrue(pages.buttons["预算"].isSelected)
        XCTAssertTrue(app.staticTexts["1,312.61 / 3,000.00"].waitForExistence(timeout: 5))
    }

    func testAssetOrderCarriesThroughToAccountPicker() {
        launch(["--ledger-account-cards"])
        app.segmentedControls.buttons["资产"].tap()
        let credit = app.buttons["home.account.测试卡"]
        let debit = app.buttons["home.account.测试排除"]
        reveal(credit)
        XCTAssertTrue(credit.label.contains("信用卡"))
        reveal(debit)
        XCTAssertTrue(debit.label.contains("借记卡"))
        XCTAssertTrue(debit.label.contains("招商银行"))
        XCTAssertFalse(app.staticTexts["负债账户"].exists)
        app.buttons["accounts.sort"].tap()
        let rows = app.cells.allElementsBoundByIndex
        let cashIndex = rows.firstIndex { $0.staticTexts["测试现金"].exists || $0.label.contains("测试现金") }
        let secondIndex = rows.firstIndex { $0.staticTexts["测试卡"].exists || $0.label.contains("测试卡") }
        guard let cashIndex, let secondIndex else { XCTFail(app.cells.debugDescription); return }
        let earlier = min(cashIndex, secondIndex)
        let later = max(cashIndex, secondIndex)
        let firstName = later == cashIndex ? "测试现金" : "测试卡"
        let secondName = earlier == cashIndex ? "测试现金" : "测试卡"
        rows[later].coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: rows[earlier].coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.15)))
        app.buttons["保存"].tap()
        let first = app.buttons["home.account.\(firstName)"]
        let second = app.buttons["home.account.\(secondName)"]
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        first.tap()
        app.buttons["addTransaction"].tap()
        app.buttons["transaction.account"].tap()
        XCTAssertLessThan(app.buttons[firstName].frame.minY, app.buttons[secondName].frame.minY)
    }

    func testAccountActivityUsesFixedAccountAndMonthlyTotals() {
        launch([])
        app.segmentedControls.buttons["资产"].tap()
        app.buttons["home.account.测试现金"].tap()
        let period = app.buttons["bills.period.current"]
        let picker = app.segmentedControls["bills.period"]
        XCTAssertTrue(picker.buttons["月"].isSelected)
        XCTAssertFalse(picker.buttons["账单周期"].exists)
        XCTAssertTrue(period.label.contains("2026年11月"))
        let balance = app.staticTexts["bills.summary.balance"]
        XCTAssertTrue(balance.label.contains("687.39"), balance.label)
        app.swipeUp()
        let cashView = XCTAttachment(screenshot: app.screenshot())
        cashView.name = "account-month"
        cashView.lifetime = .keepAlways
        add(cashView)
        app.buttons["bills.previousMonth"].tap()
        XCTAssertTrue(period.label.contains("2026年10月"))
        XCTAssertTrue(balance.label.contains("234.81"), balance.label)
        picker.buttons["全部"].tap()
        let expense = app.descendants(matching: .any)["bills.summary.支出"].firstMatch
        XCTAssertTrue(expense.label.contains("2,547.42"), expense.label)
        app.buttons["bills.filter.open"].tap()
        XCTAssertFalse(app.buttons["bills.filter.account"].exists)
        let fixed = app.descendants(matching: .any)["account.filter.fixed"].firstMatch
        XCTAssertTrue(fixed.label.contains("测试现金"))
        app.buttons["bills.filter.category"].tap()
        app.buttons["bills.filter.category.option.测试餐饮"].tap()
        app.buttons["bills.filter.subcategory.option.测试午餐"].tap()
        app.buttons["bills.filter.category.done"].tap()
        app.buttons["应用"].tap()
        let count = app.descendants(matching: .any)["bills.summary.命中笔数"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("2"), count.label)
        XCTAssertTrue(expense.label.contains("2,469.62"), expense.label)
        let sort = app.buttons["bills.sort"]
        reveal(sort)
        sort.tap()
        app.buttons["按金额"].tap()
        let first = app.buttons["account.bill.fixture-11"]
        reveal(first)
        XCTAssertTrue(first.label.contains("2026年11月12日"), first.label)
        XCTAssertFalse(app.buttons["account.bill.traffic"].exists)
        first.tap()
        XCTAssertTrue(app.navigationBars["编辑账单"].waitForExistence(timeout: 4))
    }

    func testStatementPostingBatchAndSwipeUndo() {
        launch(["--ledger-card-posting"])
        app.segmentedControls.buttons["资产"].tap()
        app.buttons["home.account.测试卡"].tap()
        let unbilled = app.descendants(matching: .any)["account.creditUnbilled"].firstMatch
        let balance = app.descendants(matching: .any)["account.balance"].firstMatch
        XCTAssertTrue(unbilled.label.contains("60.00"), unbilled.label)
        let originalBalance = balance.label
        let button = app.buttons["account.posting.open"]
        reveal(button)
        button.tap()
        for id in ["late-a", "late-b", "late-refund"] {
            let bill = app.buttons["posting.bill." + id]
            reveal(bill)
            bill.tap()
        }
        let total = app.descendants(matching: .any)["posting.total"].firstMatch
        XCTAssertTrue(total.label.contains("105.00"), total.label)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "card-posting"
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["posting.apply"].tap()
        app.alerts.buttons["确认调整"].tap()
        XCTAssertTrue(unbilled.waitForExistence(timeout: 5))
        XCTAssertTrue(unbilled.label.contains("165.00"), unbilled.label)
        XCTAssertEqual(balance.label, originalBalance)
        let expense = app.staticTexts["bills.summary.支出"]
        reveal(expense)
        XCTAssertTrue(expense.label.contains("165.00"), expense.label)
        let moved = app.buttons["account.bill.late-b"]
        reveal(moved)
        XCTAssertTrue(moved.label.contains("计入 2026年12月12日"), moved.label)
        XCTAssertTrue(app.staticTexts["11月12日"].exists)
        moved.swipeLeft()
        app.buttons["account.posting.single"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["恢复自动"].isSelected)
        app.buttons["posting.apply"].tap()
        app.alerts.buttons["确认调整"].tap()
        XCTAssertTrue(expense.waitForExistence(timeout: 5))
        XCTAssertTrue(expense.label.contains("144.00"), expense.label)
        let month = app.segmentedControls["bills.period"].buttons["月"]
        // 撤销后列表变短，分段控制可能在半透明导航栏下方。
        app.swipeDown()
        reveal(month)
        month.tap()
        XCTAssertTrue(month.isSelected)
        XCTAssertTrue(expense.label.contains("165.00"), expense.label)
        XCTAssertTrue(app.buttons["bills.period.current"].label.contains("2026年11月"))
    }

    func testCardActivityUsesOpenCycleAndSkipsRepaymentPrincipal() {
        launch(["--ledger-card-statement"])
        app.segmentedControls.buttons["资产"].tap()
        app.buttons["home.account.测试卡"].tap()
        let picker = app.segmentedControls["bills.period"]
        XCTAssertTrue(picker.buttons["月"].isSelected)
        XCTAssertFalse(picker.buttons["账单周期"].exists)
        app.buttons["account.creditStatementDay"].tap()
        app.buttons["account.creditStatementDay.picker"].tap()
        app.buttons["12 日"].tap()
        app.buttons["保存"].tap()

        let cycle = picker.buttons["账单周期"]
        reveal(cycle)
        XCTAssertTrue(cycle.isSelected)
        let title = app.buttons["bills.period.current"]
        reveal(title)
        XCTAssertTrue(title.label.contains("11月13日") && title.label.contains("12月12日"), title.label)
        let expense = app.staticTexts["bills.summary.支出"]
        XCTAssertTrue(expense.label.contains("126.45"), expense.label)
        XCTAssertTrue(app.staticTexts["本期支出"].exists)
        app.swipeUp()
        let cardView = XCTAttachment(screenshot: app.screenshot())
        cardView.name = "account-cycle"
        cardView.lifetime = .keepAlways
        add(cardView)
        app.buttons["bills.previousPeriod"].tap()
        XCTAssertTrue(title.label.contains("10月13日") && title.label.contains("11月12日"), title.label)
        XCTAssertTrue(expense.label.contains("3,000.00"), expense.label)
        app.buttons["bills.nextPeriod"].tap()
        XCTAssertTrue(expense.label.contains("126.45"))
        picker.buttons["全部"].tap()
        XCTAssertTrue(expense.label.contains("3,126.45"), expense.label)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["home.account.测试卡"].tap()
        reveal(cycle)
        XCTAssertTrue(cycle.isSelected)
    }

    func testAccountDetailEntryUsesCurrentAccountAndRefreshesItsBalance() {
        launch([])
        app.segmentedControls.buttons["资产"].tap()
        let card = app.buttons["home.account.测试卡"]
        reveal(card)
        card.tap()
        app.buttons["addTransaction"].tap()
        let selected = app.buttons["transaction.account"]
        XCTAssertTrue(selected.label.contains("测试卡"))
        app.buttons["transaction.keypad.8"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(app.navigationBars["测试卡"].waitForExistence(timeout: 5))
        let balance = app.descendants(matching: .any)["account.balance"].firstMatch
        XCTAssertTrue(balance.label.contains("-8.00"), balance.label)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let cash = app.buttons["home.account.测试现金"]
        if !cash.isHittable { app.swipeDown() }
        cash.tap()
        app.buttons["addTransaction"].tap()
        XCTAssertTrue(selected.label.contains("测试现金"))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["测试现金"].exists)
    }

    func testAssetsShowCreditStatementDueInsteadOfLedgerBalance() {
        launch(["--ledger-card-statement"])
        app.segmentedControls.buttons["资产"].tap()
        let card = app.buttons["home.account.测试卡"]
        reveal(card)
        XCTAssertTrue(card.label.contains("待录入账单"))
        XCTAssertFalse(card.label.contains("3,073.45"))
        card.tap()
        let balance = app.descendants(matching: .any)["account.balance"].firstMatch
        XCTAssertTrue(balance.label.contains("3,073.45"))
        let statement = app.buttons["account.creditStatement"]
        app.buttons["account.creditStatementDay"].tap()
        app.buttons["account.creditStatementDay.picker"].tap()
        app.buttons["12 日"].tap()
        app.buttons["保存"].tap()
        XCTAssertTrue(statement.waitForExistence(timeout: 5))
        XCTAssertTrue(statement.label.contains("估算"))
        XCTAssertTrue(statement.label.contains("2,950.00"))
        XCTAssertTrue(statement.label.contains("2026年11月12日"))
        let unbilled = app.descendants(matching: .any)["account.creditUnbilled"].firstMatch
        XCTAssertTrue(unbilled.label.contains("预估未出账单"))
        XCTAssertTrue(unbilled.label.contains("123.45"))
        statement.tap()
        let amount = app.textFields["account.creditStatement.amount"]
        amount.tap()
        amount.typeText("500")
        app.buttons["保存"].tap()
        XCTAssertTrue(statement.waitForExistence(timeout: 5))
        XCTAssertTrue(statement.label.contains("450.00"))
        XCTAssertFalse(statement.label.contains("估算"))
        XCTAssertTrue(balance.label.contains("3,073.45"))
        app.navigationBars["测试卡"].buttons.element(boundBy: 0).tap()
        reveal(card)
        XCTAssertTrue(card.label.contains("已出账剩余应还"))
        XCTAssertTrue(card.label.contains("预估未出账单"))
        XCTAssertTrue(card.label.contains("450.00"))
        XCTAssertFalse(card.label.contains("3,073.45"))

        card.tap()
        statement.tap()
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "50")
        app.buttons["保存"].tap()
        XCTAssertTrue(statement.waitForExistence(timeout: 5))
        XCTAssertTrue(statement.label.contains("本期已还清"))
        XCTAssertFalse(statement.label.contains("已出账剩余应还"))
        XCTAssertTrue(unbilled.label.contains("123.45"))
        XCTAssertTrue(unbilled.label.contains("下期账单日 2026年12月12日"))
        app.navigationBars["测试卡"].buttons.element(boundBy: 0).tap()
        reveal(card)
        XCTAssertTrue(card.label.contains("本期已还清"))
        XCTAssertFalse(card.label.contains("已出账剩余应还"))
        XCTAssertTrue(card.label.contains("预估未出账单"))
        XCTAssertTrue(card.label.contains("123.45"))
        XCTAssertTrue(card.label.contains("下期账单日 12月12日"))
    }

    func testQuickEntryRefreshesHomeBalanceAndRecentRows() {
        launch()
        let quickEntry = app.buttons["addTransaction"]
        XCTAssertEqual(quickEntry.label, "记一笔")
        XCTAssertGreaterThanOrEqual(quickEntry.frame.height, 43.5)
        XCTAssertFalse(quickEntry.frame.intersects(app.tabBars.firstMatch.frame))
        quickEntry.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        app.textFields["transaction.amount"].tap()
        app.typeText("12.34")
        app.buttons["transaction.dismissKeyboard"].tap()
        app.buttons["transaction.account"].tap()
        app.buttons["测试现金"].tap()
        let note = app.descendants(matching: .any)["transaction.note"].firstMatch
        let account = app.buttons["transaction.account"]
        let amount = app.textFields["transaction.amount"]
        let keypad = app.buttons["transaction.keypad.1"]
        XCTAssertTrue(note.isHittable)
        XCTAssertLessThan(account.frame.maxY, note.frame.minY)
        XCTAssertLessThan(note.frame.maxY, amount.frame.minY)
        XCTAssertLessThan(amount.frame.maxY, keypad.frame.minY)
        note.tap()
        app.typeText("Lunch note")
        XCTAssertFalse(keypad.exists)
        XCTAssertEqual(amount.value as? String, "12.34")
        app.buttons["transaction.dismissKeyboard"].tap()
        XCTAssertTrue(keypad.isHittable)
        XCTAssertEqual(note.value as? String, "Lunch note")
        app.buttons["保存"].tap()

        let balance = app.staticTexts["home.balance.amount"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        XCTAssertEqual(balance.label, "¥691.25")
        let added = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "−12.34")).firstMatch
        reveal(added)
        XCTAssertTrue(added.label.contains("测试现金"))
        XCTAssertTrue(added.label.contains("Lunch note"))
    }

    func testMonthlyMetricsOpenMatchingIncomeAndExpenseBills() {
        launch()
        let expense = app.buttons["home.balance.本月支出"]
        XCTAssertTrue(expense.label.contains("1,321.41"))
        expense.tap()
        XCTAssertTrue(app.navigationBars["本月支出"].waitForExistence(timeout: 5))
        let sort = app.buttons["bills.sort"]
        XCTAssertFalse(app.navigationBars.buttons["bills.sort"].exists)
        let expenseHeading = app.staticTexts["支出账单"]
        reveal(sort)
        XCTAssertEqual(sort.frame.midY, expenseHeading.frame.midY, accuracy: 2)
        XCTAssertGreaterThan(sort.frame.minX, expenseHeading.frame.maxX)
        let total = app.staticTexts["report.detail.total"]
        XCTAssertTrue(total.label.contains("1,321.41"))
        let fee = app.buttons["report.bill.fee-transfer"]
        reveal(fee)
        XCTAssertTrue(fee.label.contains("转账手续费"))
        XCTAssertTrue(fee.label.contains("1.00"))
        let discount = app.buttons["report.bill.fee-repayment"]
        reveal(discount)
        XCTAssertTrue(discount.label.contains("还款优惠"))
        XCTAssertTrue(discount.label.contains("-0.20"))
        XCTAssertFalse(app.buttons["report.bill.excluded"].exists)
        XCTAssertFalse(app.buttons["report.bill.pending-current"].exists)
        XCTAssertFalse(app.buttons["report.bill.fixture-10"].exists)
        app.buttons["完成"].tap()

        let income = app.buttons["home.balance.本月收入"]
        XCTAssertTrue(income.label.contains("2,025.00"))
        income.tap()
        XCTAssertTrue(app.navigationBars["本月收入"].waitForExistence(timeout: 5))
        XCTAssertTrue(total.label.contains("2,025.00"))
        let earlierIncome = app.buttons["report.bill.income-11"]
        let laterIncome = app.buttons["report.bill.home-today"]
        XCTAssertTrue(earlierIncome.exists)
        XCTAssertTrue(laterIncome.exists)
        XCTAssertFalse(app.buttons["report.bill.income-10"].exists)
        XCTAssertFalse(app.buttons["report.bill.fee-transfer"].exists)

        XCTAssertLessThan(laterIncome.frame.minY, earlierIncome.frame.minY)
        sort.tap()
        app.buttons["按金额"].tap()
        XCTAssertLessThan(earlierIncome.frame.minY, laterIncome.frame.minY)
        XCTAssertTrue(total.label.contains("2,025.00"))
        app.buttons["完成"].tap()
        app.tabBars.buttons["账单"].tap()
        let larger = app.buttons["bills.bill.income-11"]
        let smaller = app.buttons["bills.bill.fixture-11"]
        reveal(larger)
        XCTAssertLessThan(larger.frame.minY, smaller.frame.minY)
        sort.tap()
        app.buttons["按时间"].tap()
        app.tabBars.buttons["主页"].tap()
        income.tap()
        XCTAssertLessThan(laterIncome.frame.minY, earlierIncome.frame.minY)
    }

    func testEmptyHomeAtLargestTextOffersPagePickerAndAccountEntry() {
        launch(["--ledger-empty", "--ledger-ax5", "--ledger-dark"])
        let balance = app.staticTexts["home.balance.amount"]
        XCTAssertEqual(balance.label, "¥0.00")
        XCTAssertGreaterThan(balance.frame.height, 40)
        let quickEntry = app.buttons["addTransaction"]
        reveal(quickEntry)
        if quickEntry.frame.intersects(app.tabBars.firstMatch.frame) {
            app.swipeUp()
        }
        XCTAssertTrue(quickEntry.isHittable)
        XCTAssertFalse(quickEntry.frame.intersects(app.tabBars.firstMatch.frame))
        XCTAssertEqual(quickEntry.label, "记一笔")
        XCTAssertGreaterThanOrEqual(quickEntry.frame.height, 43.5)
        quickEntry.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(app.textFields["transaction.amount"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        reveal(app.descendants(matching: .any)["home.emptyRecent"].firstMatch)

        app.buttons["home.page"].tap()
        app.buttons["资产"].tap()
        let netWorth = app.staticTexts["home.netWorth.amount"]
        XCTAssertTrue(netWorth.waitForExistence(timeout: 5))
        XCTAssertEqual(netWorth.label, "¥0.00")
        XCTAssertLessThanOrEqual(netWorth.frame.maxX, app.frame.maxX)
        reveal(app.descendants(matching: .any)["home.emptyAssets"].firstMatch)
        let add = app.buttons["accounts.add"]
        XCTAssertTrue(add.isHittable)
        add.tap()
        XCTAssertTrue(app.navigationBars["新建账户"].waitForExistence(timeout: 5))
    }
}
