import Foundation
import Testing

@testable import LedgerCore

// 合成数据，结构与小青账真实导出一致（表头、倒序、不补零的时间、带符号的手续费）。
private let header = "收支类型,账单类型,金额,手续费,不计收支,不计预算,分类,子分类,记账日期,备注信息,标签,报销状态,退款状态,退款金额,账本名称,账户名称,转入账户名称,借款账户名称"

private let fixture = """
\(header)
其他,转账,300,0.00,否,否,还款,信用卡,2026-3-5 9:5,,,否,否,,,储蓄卡,信用卡,
收入,退款,50,,否,否,退款,,2026-3-4 10:00,,,否,是,,,储蓄卡,,
支出,借款,200,0.00,否,否,借出,,2026-3-3 20:20,,,否,否,,,储蓄卡,,
其他,转账,10,,否,否,内部转账,,2026-3-3 8:00,【转入】资产余额修改 -560.00>>-550.00,,否,否,,,,信用卡,
支出,普通收支,60,,否,否,购物,数码,2026-3-2 12:30,"耳机, 黑色",,否,是,50.00,,信用卡,,
其他,转账,1000,-2.50,否,否,内部转账,,2026-3-2 9:00,,,否,否,,,储蓄卡,零钱,
支出,普通收支,20,-0.50,否,否,餐饮,三餐,2026-3-1 12:00,,,否,否,,,储蓄卡,,
支出,普通收支,20,-0.50,否,否,餐饮,三餐,2026-3-1 12:00,,,否,否,,,储蓄卡,,
收入,普通收支,8000,,否,否,职业收入,薪资,2026-3-1 9:00,,,否,否,,,储蓄卡,,
其他,转账,500,,否,否,内部转账,,2026-2-28 16:40,【资产初始化】初期余额-500.0,,否,否,,,信用卡,,
其他,转账,1234.56,,否,否,内部转账,,2026-2-28 16:30,【资产初始化】初期余额1234.56,,否,否,,,,储蓄卡,
"""

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

private func importFixture(_ text: String = fixture) throws -> ImportResult {
    try XiaoqingImporter().importCSV(text)
}

@Suite struct MoneyTests {
    @Test func parsesDecimalText() {
        #expect(Money.parse("12.5") == 1250)
        #expect(Money.parse("300") == 30000)
        #expect(Money.parse("0.25") == 25)
        #expect(Money.parse("-0.05") == -5)
        #expect(Money.parse("987654.32") == 98_765_432)
        #expect(Money.parse("40.0") == 4000)
        #expect(Money.parse(" 3.5 ") == 350)
    }

    @Test func rejectsWhatItCannotRepresentExactly() {
        #expect(Money.parse("") == nil)
        #expect(Money.parse("abc") == nil)
        #expect(Money.parse("1.234") == nil)
        #expect(Money.parse("1,000") == nil)
        #expect(Money.parse("1.2.3") == nil)
        #expect(Money.parse("-") == nil)
        #expect(Money.parse(".") == nil)
    }

    @Test func formatsWithTwoDecimals() {
        #expect(Money.format(1250) == "12.50")
        #expect(Money.format(-5) == "-0.05")
        #expect(Money.format(0) == "0.00")
        #expect(Money.format(-123_456) == "-1234.56")
    }
}

@Suite struct CSVTests {
    @Test func handlesQuotesNewlinesAndBOM() {
        let rows = CSV.parse("\u{FEFF}a,b\r\n\"x, y\",\"he said \"\"hi\"\"\"\n\"line1\nline2\",\n\n")
        #expect(rows == [["a", "b"], ["x, y", "he said \"hi\""], ["line1\nline2", ""]])
    }

    @Test func keepsLastRowWithoutTrailingNewline() {
        #expect(CSV.parse("a,b\n1,2") == [["a", "b"], ["1", "2"]])
    }
}

@Suite struct XiaoqingImporterTests {
    @Test func classifiesEveryRowKindInChronologicalOrder() throws {
        let result = try importFixture()
        #expect(result.rowCount == 11)
        #expect(result.issues.filter { $0.severity != .info }.isEmpty)
        #expect(result.transactions.map(\.kind) == [
            .openingBalance, .openingBalance, .income, .expense, .expense, .transfer, .expense, .adjustment, .lend, .refund, .repayment,
        ])
        #expect(result.transactions.map(\.sequence) == Array(0..<11))
    }

    @Test func parsesDatesAsBeijingTimeRegardlessOfSystemTimeZone() throws {
        let result = try importFixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        let repayment = try #require(result.transactions.last)
        #expect(calendar.dateComponents([.year, .month, .day, .hour, .minute], from: repayment.date)
            == DateComponents(year: 2026, month: 3, day: 5, hour: 9, minute: 5))
    }

    @Test func rejectsOutOfRangeDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        #expect(XiaoqingImporter.parseDate("2026-13-1 9:00", calendar: calendar) == nil)
        #expect(XiaoqingImporter.parseDate("2026-2-30 9:00", calendar: calendar) == nil)
        #expect(XiaoqingImporter.parseDate("2026-2-3", calendar: calendar) == nil)
        #expect(XiaoqingImporter.parseDate("2026-2-3 9:00:30", calendar: calendar) != nil)
    }

    @Test func readsFieldsIncludingQuotedNotesAndRefunds() throws {
        let result = try importFixture()
        let headphones = try #require(result.transactions.first { $0.category == "购物" })
        #expect(headphones.note == "耳机, 黑色")
        #expect(headphones.subcategory == "数码")
        #expect(headphones.amount == 6000)
        #expect(headphones.refundedAmount == 5000)
        #expect(headphones.account == "信用卡")

        let transfer = try #require(result.transactions.first { $0.kind == .transfer })
        #expect(transfer.fee == -250)
        #expect(transfer.account == "储蓄卡")
        #expect(transfer.toAccount == "零钱")
    }

    @Test func derivesAccountsWithOpeningBalancesAndLiabilityGuess() throws {
        let accounts = try importFixture().accounts
        #expect(accounts.map(\.name) == ["储蓄卡", "信用卡", "零钱"])
        #expect(accounts[0].openingBalance == 123_456)
        #expect(accounts[0].isLiability == false)
        #expect(accounts[1].openingBalance == -50000)
        #expect(accounts[1].isLiability == true)
        #expect(accounts[2].openingBalance == nil)
    }

    @Test func derivesCategoriesFromOrdinaryIncomeAndExpenseOnly() throws {
        let categories = try importFixture().categories
        #expect(categories.map(\.name) == ["餐饮", "购物", "职业收入"])
        #expect(categories[0].subcategories == ["三餐"])
        #expect(categories[0].usageCount == 2)
        #expect(categories[2].flow == .income)
    }

    @Test func identicalRowsGetDistinctButStableIDs() throws {
        let first = try importFixture().transactions.map(\.id)
        let second = try importFixture().transactions.map(\.id)
        #expect(first == second)
        #expect(Set(first).count == first.count)
    }

    @Test func skipsUnparseableRowsAndReportsTheirLineNumbers() throws {
        let text = """
        \(header)
        支出,普通收支,abc,,否,否,餐饮,,2026-3-1 12:00,,,否,否,,,储蓄卡,,
        支出,普通收支,10,,否,否,餐饮,,不是日期,,,否,否,,,储蓄卡,,
        支出,分期,10,,否,否,餐饮,,2026-3-1 12:00,,,否,否,,,储蓄卡,,
        支出,普通收支,10,,否,否,餐饮,,2026-3-1 12:00,,,否,否,,,储蓄卡,,
        """
        let result = try importFixture(text)
        #expect(result.transactions.count == 1)
        #expect(result.issues.filter { $0.severity == .error }.map(\.line) == [2, 3, 4])
    }

    @Test func throwsWhenRequiredColumnsAreMissing() {
        #expect(throws: XiaoqingImportError.missingColumns(["账单类型", "记账日期", "账户名称"])) {
            try importFixture("收支类型,金额\n支出,10\n")
        }
        #expect(throws: XiaoqingImportError.empty) { try importFixture("") }
    }
}

@Suite struct LedgerReplayTests {
    @Test func replaysBalancesWithFeesChargedToThePayer() throws {
        let result = try importFixture()
        let report = LedgerReplay.run(transactions: result.transactions, checkpoints: result.checkpoints)

        // 储蓄卡：1234.56 + 8000 − 19.50 − 19.50 − 997.50 − 200 + 50 − 300
        #expect(report.balances["储蓄卡"] == 774_806)
        // 零钱收到转账原额 1000，优惠只让付款方少付
        #expect(report.balances["零钱"] == 100_000)
        // 信用卡：−500 − 60 + 10 + 300
        #expect(report.balances["信用卡"] == -25000)
        #expect(report.loanReceivable == 20_000)
        #expect(report.netWorth == 869_806)
    }

    @Test func verifiesBalanceSnapshotsRecordedInAdjustmentNotes() throws {
        let result = try importFixture()
        let report = LedgerReplay.run(transactions: result.transactions, checkpoints: result.checkpoints)
        #expect(report.checkpoints.count == 1)
        #expect(report.checkpoints[0].checkpoint.expectedBefore == -56000)
        #expect(report.checkpoints[0].actualBefore == -56000)
        #expect(report.checkpoints[0].actualAfter == -55000)
        #expect(report.allCheckpointsPassed)
    }

    @Test func leavesExcludedAccountsOutOfNetWorthButKeepsTheirBalance() throws {
        let result = try XiaoqingImporter(accountsExcludedFromNetWorth: ["零钱"]).importCSV(fixture)
        #expect(result.accounts.filter(\.excludedFromNetWorth).map(\.name) == ["零钱"])

        let report = LedgerReplay.run(transactions: result.transactions, excludedFromNetWorth: ["零钱"])
        #expect(report.balances["零钱"] == 100_000)
        #expect(report.excludedBalance == 100_000)
        #expect(report.netWorth == 769_806)
    }

    @Test func rejectsExcludingAnAccountThatIsNotInTheFile() {
        #expect(throws: XiaoqingImportError.unknownAccounts(["零线"])) {
            try XiaoqingImporter(accountsExcludedFromNetWorth: ["零钱", "零线"]).importCSV(fixture)
        }
    }

    @Test func detectsASnapshotThatDoesNotMatch() throws {
        var result = try importFixture()
        result.transactions.removeAll { $0.category == "购物" }
        let report = LedgerReplay.run(transactions: result.transactions, checkpoints: result.checkpoints)
        #expect(!report.allCheckpointsPassed)
        #expect(report.checkpoints[0].actualBefore == -50000)
    }
}

@Suite struct LedgerStatsTests {
    @Test func summarizesByCalendarMonth() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        let months = LedgerStats.monthly(try importFixture().transactions, calendar: calendar)

        #expect(months.map(\.month) == [2, 3])
        let february = months[0]
        #expect(february.expense == 0)
        #expect(february.income == 0)
        #expect(february.lent == 0)
        let march = months[1]
        // (19.50 + 19.50 + 60) − 50 退款 + (−2.50) 转账优惠
        #expect(march.expense == 1950 + 1950 + 6000 - 5000 - 250)
        #expect(march.income == 800_000)
        #expect(march.lent == 20000)
        #expect(march.count == 9)
    }

    @Test func excludedTransactionsDoNotCount() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        let base = try importFixture().transactions
        let excluded = base.map { transaction in
            var copy = transaction
            copy.excludedFromStats = true
            return copy
        }
        let months = LedgerStats.monthly(excluded, calendar: calendar)
        let march = months[1]
        // 不计收支也排除转账/还款手续费（包括负手续费优惠）。
        #expect(march.expense == 0)
        #expect(march.income == 0)
    }
}
