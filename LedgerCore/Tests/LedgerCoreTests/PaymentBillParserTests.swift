import Foundation
import Testing

@testable import LedgerCore

private var beijingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = XiaoqingImporter.exportTimeZone
    return calendar
}

/// 支付宝样本：前 24 行说明 + 表头 + 数据。真实文件是 GB18030，这里用 UTF-8
/// 测解析逻辑（decodeFlexible 的 GB18030 分支单独测）。
private func alipayCSV(headerOffset: Int = 24) -> String {
    var lines: [String] = []
    lines.append("支付宝交易流水明细查询")
    for index in 0..<(headerOffset - 2) { lines.append("说明行\(index)") }
    lines.append("交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注")
    lines.append("2026-03-05 12:30:01,餐饮美食,某某快餐,food@example.com,午餐,支出,25.00,余额,交易成功,2026030512340001,2026m1,无")
    lines.append("2026-03-05 09:05:02,转账,张三,zs@example.com,转账,不计收支,500.00,余额,交易成功,2026030512340002,2026m2,无")
    lines.append("2026-03-06 10:00:00,日用品,超市,,纸巾,支出,12.50,中国银行(1234),交易成功,2026030512340003,2026m3,无")
    lines.append("2026-03-06 18:00:00,退款,某某快餐,,午餐退款,收入,25.00,余额,退款成功,2026030512340004,2026m4,无")
    lines.append("2026-03-07 08:00:00,工资,,公司,,收入,8000.00,余额,交易成功,2026030512340005,2026m5,无")
    return lines.joined(separator: "\n")
}

/// 微信样本：前 16 行说明 + 表头 + 数据，UTF-8。
private func wechatCSV(headerOffset: Int = 16) -> String {
    var lines: [String] = []
    lines.append("微信支付账单明细")
    for index in 0..<(headerOffset - 2) { lines.append("说明行\(index)") }
    lines.append("交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注")
    lines.append("2026-03-05 12:30:01,商户消费,某某快餐,午餐,支出,¥25.00,零钱,支付成功,10001,m1,/")

    lines.append("2026-03-05 13:00:00,转账,李四,转账,/,¥100.00,零钱,已存入零钱,10002,m2,/")
    lines.append("2026-03-06 09:00:00,商户消费,书店,书,支出,¥68.00,中国银行(5678),支付成功,10003,m3,/")
    lines.append("2026-03-06 20:00:00,红包,王五,红包,收入,¥8.88,零钱,已存入零钱,10004,m4,/")
    lines.append("2026-03-07 10:00:00,商户消费,某某快餐,午餐退款,支出,¥25.00,零钱,已全额退款,10005,m5,/")
    return lines.joined(separator: "\n")
}

@Suite struct PaymentBillParserTests {
    @Test func parsesAlipayCSVWithHeaderDiscovery() throws {
        let result = try PaymentBillParser.parseAlipay(Data(alipayCSV().utf8))

        // 5 行数据：3 笔收支 + 1 笔不计收支跳过 + 1 笔退款成功跳过。
        #expect(result.bills.count == 3)
        #expect(result.skipped.count == 2)

        let lunch = try #require(result.bills.first { $0.item == "午餐" })
        #expect(lunch.kind == .expense)
        #expect(lunch.amount == 2_500)
        #expect(lunch.counterparty == "某某快餐")
        #expect(lunch.sourceCategory == "餐饮美食")
        #expect(lunch.paymentMethod == "余额")
        #expect(lunch.id == "alipay-2026030512340001")
        #expect(beijingCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: lunch.date)
            == DateComponents(year: 2026, month: 3, day: 5, hour: 12, minute: 30))

        let groceries = try #require(result.bills.first { $0.item == "纸巾" })
        #expect(groceries.paymentMethod == "中国银行(1234)")
        let salary = try #require(result.bills.first { $0.sourceCategory == "工资" })
        #expect(salary.kind == .income)
        #expect(salary.amount == 800_000)

        // 跳过明细。
        #expect(result.skipped.contains { $0.reason.contains("中性") && $0.detail.contains("张三") })
        #expect(result.skipped.contains { $0.reason.contains("退款") && $0.detail.contains("午餐退款") })
    }

    @Test func parsesWeChatCSVAndSkipsNeutralAndRefunded() throws {
        let result = try PaymentBillParser.parseWeChat(Data(wechatCSV().utf8))

        // 红包收入算收入（微信「收/支」列写收入）；转账中性跳过；全额退款跳过。
        #expect(result.bills.count == 3)
        #expect(result.skipped.count == 2)

        let book = try #require(result.bills.first { $0.item == "书" })
        #expect(book.amount == 6_800)
        #expect(book.paymentMethod == "中国银行(5678)")
        #expect(book.id == "wechat-10003")

        let redPacket = try #require(result.bills.first { $0.item == "红包" })
        #expect(redPacket.kind == .income)
        #expect(redPacket.amount == 888)

        #expect(result.skipped.contains { $0.reason.contains("中性") && $0.detail.contains("李四") })
        #expect(result.skipped.contains { $0.reason.contains("退款") && $0.detail.contains("午餐退款") })
    }

    @Test func rejectsFilesWithoutBillHeader() {
        #expect { _ = try PaymentBillParser.parseAlipay(Data("随便,一个,文件\n1,2,3\n".utf8)) } throws: { error in
            if case PaymentBillParseError.notABillFile = error { return true }
            return false
        }
    }

    @Test func decodesGB18030AlipayFile() throws {
        let csv = alipayCSV(headerOffset: 24)
        // 只把中文部分变 GB18030：整串编码。
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        guard let data = csv.data(using: gbEncoding) else {
            Issue.record("无法编码 GB18030 样本")
            return
        }
        let result = try PaymentBillParser.parseAlipay(data)
        #expect(result.bills.count == 3)
        #expect(result.bills.contains { $0.counterparty == "某某快餐" })
    }

    @Test func headerPositionTolerated() throws {
        // 表头偏移不同（比如新版导出说明行数变化）也能找到。
        let result = try PaymentBillParser.parseAlipay(Data(alipayCSV(headerOffset: 10).utf8))
        #expect(result.bills.count == 3)
    }
}
