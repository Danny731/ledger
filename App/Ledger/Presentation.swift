import Foundation
import LedgerCore
import LedgerStore

/// 展示使用分组金额；编辑和持久化继续使用 Money.format 的无分组文本。
enum LedgerFormat {
    static let locale = Locale(identifier: "zh_CN")
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    static func money(_ cents: Cents) -> String {
        (cents < 0 ? "-" : "") + money(magnitude: cents.magnitude)
    }

    private static func money(magnitude: UInt) -> String {
        let whole = String(magnitude / 100)
        let grouped = whole.reversed().enumerated().map { index, digit in
            (index > 0 && index % 3 == 0 ? "," : "") + String(digit)
        }.joined().reversed()
        let fraction = magnitude % 100
        return String(grouped) + (fraction < 10 ? ".0" : ".") + String(fraction)
    }

    static func budgetAvailability(budget: Cents, spent: Cents) -> String {
        guard budget > 0 else { return "不限额" }
        if spent > budget { return "已超支 " + money(spent - budget) }
        let remaining = spent < 0 ? UInt(budget) + spent.magnitude : UInt(budget - spent)
        return "还可用 " + money(magnitude: remaining)
    }

    static func outflow(_ paid: Cents) -> String {
        let text = money(paid)
        return paid < 0 ? "+" + text.dropFirst() : "−" + text
    }

    /// 仅热力格使用紧凑标签；无障碍名称和日期下钻始终展示完整金额。
    static func calendarMoney(_ cents: Cents) -> String {
        let magnitude = cents.magnitude
        guard magnitude >= 100_000 else { return money(cents) }
        let divisor: UInt = magnitude >= 1_000_000 ? 1_000_000 : 100_000
        let unit = magnitude >= 1_000_000 ? "万" : "千"
        let tenth = (magnitude % divisor) * 10 / divisor
        return (cents < 0 ? "-" : "") + "\(magnitude / divisor).\(tenth)\(unit)"
    }

    static func month(year: Int, month: Int) -> String { "\(year)年\(month)月" }

    static func kind(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .repayment: "还款"
        case .refund: "退款"
        case .lend: "借出"
        case .borrow: "借入"
        case .openingBalance: "初始余额"
        case .adjustment: "余额调整"
        case .reimbursement: "报销到账"
        case .loanRecovery: "本金收回"
        }
    }

    static func date(_ date: Date, pattern: String = "yyyy年M月d日") -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// 一个网格内的 ID 必须全局唯一，不能让月初占位与日期复用整数 ID。
enum MonthCell: Hashable, Identifiable {
    case weekday(Int), padding(Int), day(Int)
    var id: Self { self }

    static func cells(year: Int, month: Int) -> [MonthCell] {
        let calendar = LedgerFormat.calendar
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let offset = (calendar.component(.weekday, from: start) + 5) % 7
        return (0..<7).map(Self.weekday) + (0..<offset).map(Self.padding) + days.map(Self.day)
    }
}

enum BudgetEditorTarget: Identifiable, Equatable {
    case total
    case newCategory
    case category(String)

    var id: String {
        switch self {
        case .total: "total"
        case .newCategory: "newCategory"
        case .category(let name): "category/" + name
        }
    }
    var title: String {
        switch self {
        case .total: "设置总预算"
        case .newCategory: "添加分类预算"
        case .category(let name): "设置「\(name)」预算"
        }
    }
    var category: String? {
        switch self {
        case .total: ""
        case .newCategory: nil
        case .category(let name): name
        }
    }
    func resolvedCategory(selection: String, available: [String]) -> String? {
        if let category { return category }
        return available.contains(selection) ? selection : nil
    }
}

struct ReportSelection: Identifiable {
    enum Scope: Hashable {
        case category(String, bySubcategory: Bool)
        case day(Int)
        case monthly(CategoryFlow)
    }
    let year: Int
    let month: Int
    let scope: Scope
    var id: String { "\(year)-\(month)-\(scope)" }
    var title: String {
        switch scope {
        case .category(let name, _): name
        case .day(let day): "\(month)月\(day)日"
        case .monthly(let flow): flow == .expense ? "本月支出" : "本月收入"
        }
    }
    var isIncome: Bool { scope == .monthly(.income) }

    func amount(for transaction: LedgerTransaction) -> Cents {
        if case .monthly(let flow) = scope { return LedgerStats.contribution(transaction, to: flow) ?? 0 }
        return transaction.netExpense
    }

    var period: String { LedgerFormat.month(year: year, month: month) }
    func transactions(in transactions: [LedgerTransaction]) -> [LedgerTransaction] {
        switch scope {
        case .category(let name, let bySubcategory):
            CategoryStats.expenseTransactions(transactions, calendar: LedgerFormat.calendar, year: year, month: month,
                                             category: name, bySubcategory: bySubcategory)
        case .day(let day):
            CategoryStats.expenseTransactions(transactions, calendar: LedgerFormat.calendar, year: year, month: month, day: day)
        case .monthly(let flow):
            transactions.filter { transaction in
                let date = LedgerFormat.calendar.dateComponents([.year, .month], from: transaction.date)
                return date.year == year && date.month == month && LedgerStats.contribution(transaction, to: flow) != nil
            }.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
        }
    }

    static let innerRadiusRatio = 0.55
    /// 只响应真正的扇区；圆环中空、图例和绘图区外的轻点不触发下钻。
    static func category(at point: CGPoint, plotSize: CGSize, in breakdown: [CategoryBreakdown]) -> String? {
        let radius = min(plotSize.width, plotSize.height) / 2
        let dx = point.x - plotSize.width / 2, dy = point.y - plotSize.height / 2
        let distance = hypot(dx, dy)
        guard radius > 0, distance >= radius * innerRadiusRatio, distance <= radius else { return nil }
        let radians = (atan2(dy, dx) + .pi / 2 + .pi * 2).truncatingRemainder(dividingBy: .pi * 2)
        let total = breakdown.filter { $0.amount > 0 }.reduce(0.0) { $0 + Double($1.amount) / 100 }
        return category(at: radians / (.pi * 2) * total, in: breakdown)
    }

    static func category(at angle: Double, in breakdown: [CategoryBreakdown]) -> String? {
        guard angle >= 0 else { return nil }
        var end: Double = 0
        for item in breakdown where item.amount > 0 {
            end += Double(item.amount) / 100
            if angle < end { return item.name }
        }
        return nil
    }
}

extension MonthlySummary {
    var yearMonthKey: Int { year * 100 + month }
}

enum TrendRange: String, CaseIterable, Identifiable {
    case sixMonths, twelveMonths, all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sixMonths: "近6个月"
        case .twelveMonths: "近12个月"
        case .all: "全部"
        }
    }

    func summaries(_ monthly: [MonthlySummary], asOf now: Date, calendar: Calendar) -> [MonthlySummary] {
        guard self != .all,
              let first = calendar.date(byAdding: .month, value: self == .sixMonths ? -5 : -11, to: now)
        else { return monthly }
        let start = calendar.dateComponents([.year, .month], from: first)
        let end = calendar.dateComponents([.year, .month], from: now)
        guard let startYear = start.year, let startMonth = start.month,
              let endYear = end.year, let endMonth = end.month else { return monthly }
        let keys = (startYear * 100 + startMonth)...(endYear * 100 + endMonth)
        return monthly.filter { keys.contains($0.yearMonthKey) }
    }
}

struct TrendPoint: Identifiable {
    enum Series: String, CaseIterable { case expense = "支出", income = "收入" }
    let year: Int
    let month: Int
    let series: Series
    let amount: Cents
    var monthKey: String { "\(year)-\(String(format: "%02d", month))" }
    var id: String { "\(monthKey)-\(series.rawValue)" }
    var label: String { "\(LedgerFormat.month(year: year, month: month)) \(series.rawValue)" }
    static func points(_ summaries: [MonthlySummary]) -> [TrendPoint] {
        summaries.flatMap { summary in
            [TrendPoint(year: summary.year, month: summary.month, series: .expense, amount: summary.expense),
             TrendPoint(year: summary.year, month: summary.month, series: .income, amount: summary.income)]
        }
    }
}

struct HomeOverview {
    struct Day: Identifiable {
        let date: Date
        let bills: [LedgerTransaction]
        var id: Date { date }
    }

    let monthTitle: String
    let income: Cents
    let expense: Cents
    let recentDays: [Day]
    var balance: Cents { income - expense }

    init(transactions: [LedgerTransaction], asOf now: Date) {
        let calendar = LedgerFormat.calendar
        let components = calendar.dateComponents([.year, .month], from: now)
        monthTitle = LedgerFormat.month(year: components.year!, month: components.month!)
        let effective = LedgerTransaction.effectiveOnly(transactions, asOf: now)
        let currentMonth = effective.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
        let summary = LedgerStats.monthly(currentMonth, calendar: calendar).first
        income = summary?.income ?? 0
        expense = summary?.expense ?? 0

        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -2, to: today) ?? today
        let recent = effective.filter { $0.date >= start && $0.date <= now }
        let byDay = Dictionary(grouping: recent) { calendar.startOfDay(for: $0.date) }
        recentDays = byDay.map { date, bills in
            Day(date: date, bills: bills.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) })
        }.sorted { $0.date > $1.date }
    }
}

struct AccountBank: Hashable {
    let name: String
    let abbreviation: String
    let iconAsset: String
    var aliases: [String] = []
    var productNames: [String] = []

    static let supported = [
        Self(name: "中国银行", abbreviation: "中行", iconAsset: "bank-china"),
        Self(name: "招商银行", abbreviation: "招行", iconAsset: "bank-merchants", productNames: ["朝朝宝"]),
        Self(name: "中国工商银行", abbreviation: "工行", iconAsset: "bank-industrial", aliases: ["工商银行"]),
        Self(name: "中国建设银行", abbreviation: "建行", iconAsset: "bank-construction", aliases: ["建设银行"]),
        Self(name: "中国农业银行", abbreviation: "农行", iconAsset: "bank-agriculture", aliases: ["农业银行"]),
        Self(name: "交通银行", abbreviation: "交行", iconAsset: "bank-communications"),
        Self(name: "中国邮政储蓄银行", abbreviation: "邮储", iconAsset: "bank-postal", aliases: ["邮储银行", "邮政储蓄银行"]),
        Self(name: "中信银行", abbreviation: "中信", iconAsset: "bank-citic"),
        Self(name: "中国光大银行", abbreviation: "光大", iconAsset: "bank-everbright", aliases: ["光大银行"]),
        Self(name: "中国民生银行", abbreviation: "民生", iconAsset: "bank-minsheng", aliases: ["民生银行"]),
        Self(name: "上海浦东发展银行", abbreviation: "浦发", iconAsset: "bank-pudong", aliases: ["浦发银行"]),
        Self(name: "兴业银行", abbreviation: "兴业", iconAsset: "bank-industrial-cn"),
        Self(name: "平安银行", abbreviation: "平安", iconAsset: "bank-pingan"),
        Self(name: "广发银行", abbreviation: "广发", iconAsset: "bank-guangfa"),
        Self(name: "华夏银行", abbreviation: "华夏", iconAsset: "bank-huaxia")
    ]

    static func identify(in text: String) -> Self? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = supported.filter { bank in
            let shortName = bank.abbreviation
            let matchesShortName = text == shortName || (shortName.hasSuffix("行") && text.hasPrefix(shortName))
                || ["卡", "信用卡", "借记卡", "储蓄卡"].contains { text.hasPrefix(shortName + $0) }
            return text.contains(bank.name) || bank.aliases.contains(where: text.contains)
                || matchesShortName || bank.productNames.contains(text)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func resolved(for account: AccountState, repaymentBanks: [String: Self]) -> Self? {
        account.bankName.flatMap(identify(in:)) ?? identify(in: account.name) ?? repaymentBanks[account.name]
    }

    static func repaymentRecipients(in transactions: [LedgerTransaction], asOf now: Date) -> [String: Self] {
        var candidates: [String: Set<Self>] = [:]
        for transaction in transactions {
            guard transaction.kind == .repayment, !transaction.isInstallmentSchedule, !transaction.isPending(asOf: now),
                  let recipient = transaction.toAccount, let label = transaction.subcategory,
                  let bank = identify(in: label) else { continue }
            candidates[recipient, default: []].insert(bank)
        }
        return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}

enum AccountIcon {
    private static let products: [String: String] = [
        "支付宝": "alipay", "支付宝余额": "alipay", "alipay": "alipay",
        "微信": "wechat", "微信钱包": "wechat", "微信零钱": "wechat", "微信支付": "wechat", "wechat pay": "wechat",
        "云闪付": "cloudpay", "余额宝": "alipay", "花呗": "alipay",
        "京东白条": "jd-finance", "白条": "jd-finance", "京东金融": "jd-finance", "美团月付": "meituan",
        "蚂蚁财富": "ant-fortune", "理财通": "wechat", "微信理财通": "wechat",
        "东方财富": "eastmoney", "同花顺": "ths", "京东e卡": "jd"
    ]

    static func asset(for accountName: String, bank: AccountBank?) -> String? {
        let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let product = products[name] { return "account-" + product }
        return bank?.iconAsset
    }
}

enum AccountCardType: String {
    case credit = "信用卡"
    case debit = "借记卡"

    static func inferred(for account: AccountState, bank: AccountBank?) -> Self? {
        let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.contains("信用卡") || name.contains("贷记卡") { return .credit }
        if ["借记卡", "储蓄卡", "工资卡", "社保卡"].contains(where: name.contains) { return .debit }
        // 钱包、基金及贷款账户也可能关联银行，避免用所属银行给这些账户标卡种。
        guard AccountIcon.asset(for: name, bank: nil) == nil, bank?.productNames.contains(name) != true,
              !["贷款", "房贷", "车贷", "借款", "基金", "理财", "存款", "投资"].contains(where: name.contains) else { return nil }
        if bank != nil { return account.isLiability ? .credit : .debit }
        return account.isLiability && name.hasSuffix("卡") ? .credit : nil
    }
}

struct AccountOverview {
    let states: [AccountState]
    let balances: [String: Cents]
    var activeAccounts: [AccountState] { states.filter { !$0.isInactive } }
    var inactiveAccounts: [AccountState] { states.filter(\.isInactive) }
    // 保留余额原符号，负债账户有溢缴款时也不转成负数；停用和排除账户仍在余额小计中。
    var assetBalance: Cents { states.filter { !$0.isLiability }.reduce(0) { $0 + (balances[$1.name] ?? 0) } }
    var liabilityBalance: Cents { states.filter(\.isLiability).reduce(0) { $0 + (balances[$1.name] ?? 0) } }
}

/// 显式配色只用于有语义的金额和热力格；常规文字与背景继续跟随系统语义色。
enum LedgerPalette {
    struct RGB {
        let red: Double
        let green: Double
        let blue: Double
        init(_ hex: Int) {
            red = Double((hex >> 16) & 255) / 255
            green = Double((hex >> 8) & 255) / 255
            blue = Double(hex & 255) / 255
        }
        init(red: Double, green: Double, blue: Double) {
            self.red = red; self.green = green; self.blue = blue
        }
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        func contrast(with other: RGB) -> Double {
            (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
        }
    }
    enum Role: CaseIterable { case income, expense, warning, accent, secondary }
    static func actionFill(dark: Bool) -> RGB {
        dark ? RGB(0x285F9C) : text(.accent, dark: false)
    }
    static func text(_ role: Role, dark: Bool) -> RGB {
        switch (role, dark) {
        case (.income, false): RGB(0x09662F)
        case (.income, true): RGB(0x75DF9F)
        case (.expense, false): RGB(0xB4232D)
        case (.expense, true): RGB(0xFF8A90)
        case (.warning, false): RGB(0x895000)
        case (.warning, true): RGB(0xF6C66C)
        case (.accent, false): RGB(0x005BBB)
        case (.accent, true): RGB(0x83BCFF)
        case (.secondary, false): RGB(0x59595F)
        case (.secondary, true): RGB(0xBABAC1)
        }
    }
    static func category(_ index: Int, dark: Bool) -> RGB {
        let values = dark ? [0x83BCFF, 0x75DF9F, 0xF6C66C, 0xFF8A90, 0xC3A6FF, 0x69D5E8, 0xFF9ED0]
                          : [0x005BBB, 0x137A3D, 0x895000, 0xB4232D, 0x6D3BB5, 0x006B78, 0x725100]
        return RGB(values[index % values.count])
    }
    static func heat(_ intensity: Double, dark: Bool) -> RGB {
        let t = min(1, max(0, intensity))
        return dark ? RGB(red: 0.24 + 0.24 * t, green: 0.08 + 0.06 * t, blue: 0.10 + 0.08 * t)
                    : RGB(red: 1, green: 0.94 - 0.21 * t, blue: 0.94 - 0.19 * t)
    }
}

/// 初次显示优先当前月，否则最近的历史月，避免分期排期把页面带到未来。
enum LedgerMonthSelection {
    static func initialKey(_ keys: [Int], asOf now: Date) -> Int? {
        let parts = LedgerFormat.calendar.dateComponents([.year, .month], from: now)
        let current = (parts.year ?? 0) * 100 + (parts.month ?? 0)
        return keys.filter { $0 <= current }.max() ?? keys.min()
    }
}

enum TransactionEntryPolicy {
    static func canRepeat(_ kind: TransactionKind) -> Bool {
        switch kind {
        case .expense, .income, .transfer, .repayment, .lend, .borrow: true
        case .refund, .openingBalance, .adjustment, .reimbursement, .loanRecovery: false
        }
    }

    static func repeatDraft(from source: LedgerTransaction, accounts: [AccountState], now: Date) -> TransactionDraft {
        let active = Set(accountNames(accounts, original: nil))
        let copiedKind = source.kind
        let hasCategory = copiedKind == .expense || copiedKind == .income
        return TransactionDraft(
            kind: copiedKind, amount: source.amount, date: now,
            category: hasCategory ? source.category : nil,
            subcategory: hasCategory ? source.subcategory : nil,
            note: source.note,
            account: source.account.flatMap { active.contains($0) ? $0 : nil },
            toAccount: copiedKind.isTransferLike ? source.toAccount.flatMap { active.contains($0) ? $0 : nil } : nil
        )
    }

    static func accountNames(_ states: [AccountState], original: LedgerTransaction?) -> [String] {
        let historical = Set([original?.account, original?.toAccount].compactMap { $0 })
        return states.filter { !$0.isInactive || historical.contains($0.name) }.map(\.name)
    }

    static func eligibleRefunds(_ transactions: [LedgerTransaction], accounts: [AccountState], asOf now: Date) -> [LedgerTransaction] {
        let names = Set(accounts.map(\.name))
        return transactions.filter {
            $0.kind == .expense && $0.date <= now && !$0.isPending(asOf: now)
                && ($0.refundedAmount ?? 0) < $0.amount && $0.account.map(names.contains) == true
        }.sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) }
    }

    static func accountHint(kind: TransactionKind, account: String?, toAccount: String?, original: LedgerTransaction?) -> String? {
        if kind.isTransferLike {
            let singleSided = original?.kind == kind && (original?.account == nil || original?.toAccount == nil)
            if singleSided {
                if account == nil && toAccount == nil { return "请至少选择一个账户。" }
            } else if account == nil || toAccount == nil { return "请选择转出和转入账户。" }
            if let account, account == toAccount { return "转出与转入账户不能相同。" }
        } else if account == nil { return "请选择账户。" }
        return nil
    }
}

/// 界面使用同一时间快照；审查回归可固定时钟，正式构建始终读取系统时间。
enum LedgerClock {
    static var now: Date {
        #if UI_TESTING
        if ProcessInfo.processInfo.arguments.contains("--ledger-review-clock") {
            return LedgerFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!
        }
        #endif
        return .now
    }
}
