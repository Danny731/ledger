import Foundation

/// 支付宝/微信账单导出文件的解析结果（第三期只导收支，跳过中性并报告）。
public struct PaymentBill: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable { case alipay, wechat }
    /// 平台交易号（两家都有，天然唯一），用于应用层去重。
    public var id: String
    public var source: Source
    public var kind: TransactionKind
    public var amount: Cents
    /// 交易时间，按北京时间解释（两家导出都不带时区）。
    public var date: Date
    /// 商户/交易对方。
    public var counterparty: String
    /// 商品说明。
    public var item: String
    /// 平台的分类文本（支付宝「交易分类」），可辅助映射，不直接当应用分类用。
    public var sourceCategory: String
    /// 支付方式原文（「余额」「中国银行(1234)」等），由导入界面映射到账户。
    public var paymentMethod: String

    public init(
        id: String, source: Source, kind: TransactionKind, amount: Cents, date: Date,
        counterparty: String, item: String, sourceCategory: String, paymentMethod: String
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.amount = amount
        self.date = date
        self.counterparty = counterparty
        self.item = item
        self.sourceCategory = sourceCategory
        self.paymentMethod = paymentMethod
    }
}

public struct PaymentBillParseResult: Sendable {
    public var bills: [PaymentBill]
    /// 跳过的行：转账、红包、退款、充值等中性交易，以及格式无法识别的行。
    public var skipped: [SkippedBill]
    public var rowCount: Int

    public struct SkippedBill: Sendable, Equatable {
        public var reason: String
        public var detail: String
        public init(reason: String, detail: String) {
            self.reason = reason
            self.detail = detail
        }
    }
}

public enum PaymentBillParseError: Error, Equatable {
    case notABillFile(String)
    case encodingProblem
}

/// 支付宝「交易流水证明」CSV 和微信「用于个人对账」CSV 的解析器。
/// 支付宝是 GB18030 编码、前 24 行说明；微信是 UTF-8（也可能带 BOM）、前 16 行说明。
/// 共同套路：扫到表头行（含「收/支」「金额」等列名）后按表头解析。
public enum PaymentBillParser {
    public static func parseAlipay(_ data: Data) throws -> PaymentBillParseResult {
        guard let text = decodeFlexible(data) else { throw PaymentBillParseError.encodingProblem }
        let rows = CSV.parse(text)
        return try parse(
            rows: rows, source: .alipay,
            columns: [
                .time: "交易时间", .category: "交易分类", .counterparty: "交易对方",
                .item: "商品说明", .flow: "收/支", .amount: "金额",
                .method: "收/付款方式", .status: "交易状态", .orderID: "交易订单号",
            ],
            flowExpense: "支出", flowIncome: "收入",
            neutralFlows: ["不计收支"],
            skipStatuses: ["交易关闭", "退款成功"]
        )
    }

    public static func parseWeChat(_ data: Data) throws -> PaymentBillParseResult {
        guard let text = decodeFlexible(data) else { throw PaymentBillParseError.encodingProblem }
        let rows = CSV.parse(text)
        return try parse(
            rows: rows, source: .wechat,
            columns: [
                .time: "交易时间", .category: "交易类型", .counterparty: "交易对方",
                .item: "商品", .flow: "收/支", .amount: "金额(元)",
                .method: "支付方式", .status: "当前状态", .orderID: "交易单号",
            ],
            flowExpense: "支出", flowIncome: "收入",
            neutralFlows: ["/"],
            skipStatuses: ["已全额退款"]
        )
    }

    // MARK: - 通用解析

    private enum ColumnKey { case time, category, counterparty, item, flow, amount, method, status, orderID }

    private static func parse(
        rows: [[String]], source: PaymentBill.Source,
        columns: [ColumnKey: String],
        flowExpense: String, flowIncome: String,
        neutralFlows: [String], skipStatuses: [String]
    ) throws -> PaymentBillParseResult {
        // 找表头行：包含「收/支」和「金额」相关列名。
        guard let headerIndex = rows.firstIndex(where: { row in
            let names = Set(row.map { $0.trimmingCharacters(in: .whitespaces) })
            return names.contains(columns[.flow]!) && names.contains(columns[.amount]!)
        }) else {
            throw PaymentBillParseError.notABillFile("找不到表头（需要包含「\(columns[.flow]!)」和「\(columns[.amount]!)」列）")
        }

        var index: [ColumnKey: Int] = [:]
        for (offset, name) in rows[headerIndex].enumerated() {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            for (key, expected) in columns where trimmed == expected {
                index[key] = offset
            }
        }
        guard index[.flow] != nil, index[.amount] != nil, index[.time] != nil, index[.orderID] != nil else {
            throw PaymentBillParseError.notABillFile("表头缺少必需列")
        }

        func value(_ row: [String], _ key: ColumnKey) -> String {
            guard let offset = index[key], offset < row.count else { return "" }
            return row[offset].trimmingCharacters(in: .whitespaces)
        }

        var bills: [PaymentBill] = []
        var skipped: [PaymentBillParseResult.SkippedBill] = []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone

        for row in rows.dropFirst(headerIndex + 1) {
            guard !row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { continue }
            let flow = value(row, .flow)
            let amountText = value(row, .amount)
                .replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: ",", with: "")
            let counterparty = value(row, .counterparty)
            let item = value(row, .item)
            let status = value(row, .status)
            let orderID = value(row, .orderID)

            // 状态先于收支：关闭/退款成功的行不导。
            if let matched = skipStatuses.first(where: { status.contains($0) }) {
                skipped.append(.init(reason: "已退款/关闭（\(matched)）", detail: "\(counterparty) \(item) \(amountText)"))
                continue
            }
            guard flow == flowExpense || flow == flowIncome else {
                let reason = neutralFlows.contains(flow) ? "中性交易（\(flow)）" : "未知收支「\(flow)」"
                skipped.append(.init(reason: reason, detail: "\(counterparty) \(item) \(amountText)"))
                continue
            }
            guard let amount = Money.parse(amountText), amount >= 0 else {
                skipped.append(.init(reason: "金额无法解析「\(amountText)」", detail: "\(counterparty) \(item)"))
                continue
            }
            guard let date = XiaoqingImporter.parseDate(
                normalizeDate(value(row, .time)), calendar: calendar
            ) else {
                skipped.append(.init(reason: "时间无法解析「\(value(row, .time))」", detail: "\(counterparty) \(item)"))
                continue
            }
            bills.append(
                PaymentBill(
                    id: "\(source.rawValue)-\(orderID)",
                    source: source,
                    kind: flow == flowIncome ? .income : .expense,
                    amount: amount,
                    date: date,
                    counterparty: counterparty,
                    item: item,
                    sourceCategory: value(row, .category),
                    paymentMethod: value(row, .method)
                )
            )
        }
        return PaymentBillParseResult(bills: bills, skipped: skipped, rowCount: bills.count + skipped.count)
    }

    /// 支付宝「2026-03-05 09:05:02」、微信「2026-03-05 09:05:02」都带秒；
    /// 兼容不带秒的写法。去掉可能的毫秒尾巴。
    private static func normalizeDate(_ text: String) -> String {
        var normalized = text.replacingOccurrences(of: "/", with: "-")
        if let dot = normalized.firstIndex(of: ".") {
            normalized = String(normalized[..<dot])
        }
        return normalized
    }

    /// 依次尝试 UTF-8（微信）和 GB18030（支付宝）。
    static func decodeFlexible(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gbk = String(data: data, encoding: String.Encoding(rawValue: gb)) { return gbk }
        return nil
    }
}
