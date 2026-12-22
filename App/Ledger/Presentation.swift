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

    static func money(magnitude: UInt) -> String {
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
        case .advanceRecovery: "垫付收回"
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
    static func categoryIndex(for name: String) -> Int {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "餐饮", "三餐", "柴米油盐", "食材", "零食", "奶茶咖啡": return 2
        case "购物", "人情": return 3
        case "交通", "旅游": return 5
        case "住宿", "住房", "居住", "会员/通讯", "通讯": return 0
        case "医疗", "工资", "薪资": return 1
        case "娱乐": return 4
        case "日常": return 6
        default:
            var hash: UInt64 = 14695981039346656037
            for byte in name.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1099511628211
            }
            return Int(hash % 7)
        }
    }
    static func pieColorIndices(for names: [String]) -> [Int] {
        var used: Set<Int> = []
        return names.map { name in
            if used.count >= 7 { used.removeAll() }
            let preferred = categoryIndex(for: name)
            let chosen = !used.contains(preferred) ? preferred : (0..<7).first { !used.contains($0) } ?? preferred
            used.insert(chosen)
            return chosen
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
        case .refund, .openingBalance, .adjustment, .reimbursement, .loanRecovery, .advanceRecovery: false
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
                && $0.refundableAmount > 0 && $0.account.map(names.contains) == true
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

struct CategoryIconKey: Hashable {
    let flow: CategoryFlow
    let parent: String
    let child: String
}

enum TransactionCategorySymbol {
    static let children = [
        "三餐": "fork.knife.circle", "奶茶咖啡": "cup.and.saucer", "饮料": "waterbottle",
        "食材": "carrot", "零食": "popcorn", "聚餐": "person.3",
        "数码": "desktopcomputer", "谷子": "star.square.on.square", "服饰鞋帽": "tshirt", "家电": "washer",
        "打车": "car.side", "共享单车": "bicycle", "公交地铁": "bus", "火车": "train.side.front.car",
        "飞机": "airplane.departure", "游戏": "gamecontroller", "文娱活动": "theatermasks",
        "休闲娱乐": "figure.bowling", "通讯费": "antenna.radiowaves.left.and.right", "会员订阅": "crown",
        "房租": "key", "物业水电": "bolt.circle", "保洁": "bubbles.and.sparkles", "酒店": "bed.double",
        "日用品": "basket", "家居用品": "sofa", "快递": "shippingbox", "个人护理": "scissors",
        "生活服务": "wrench.and.screwdriver", "孝心": "heart", "送礼": "gift",
        "红包随礼": "envelope", "请客": "person.2", "药品": "pills", "看病": "stethoscope",
        "体检": "heart.text.square", "签证证件": "person.text.rectangle", "景点门票": "ticket",
        "旅行服务": "suitcase.rolling"
    ]

    static func icon(for name: String) -> String {
        switch name {
        case "餐饮": "fork.knife"
        case "购物": "bag"
        case "交通": "tram"
        case "住宿", "住房", "居住": "house"
        case "日常": "sun.max"
        case "人情": "heart.circle"
        case "娱乐": "play.circle"
        case "旅游": "airplane"
        case "医疗": "cross.case"
        case "会员/通讯", "通讯": "iphone"
        case "工资", "薪资": "banknote"
        case "柴米油盐": "cabinet"
        case "其他": "ellipsis.circle"
        default: children[name] ?? "tag"
        }
    }
}

/// 金额变动时保留最后指定的值。落库时只保存原金额和带符号的差额。
enum PaymentAdjustment: Codable, Equatable {
    case difference(Cents)
    case debit(Cents)

    enum Method: String, CaseIterable, Identifiable {
        case discount = "优惠", fee = "手续费", debit = "实际扣款"
        var id: Self { self }
        var identifier: String {
            switch self {
            case .discount: "discount"
            case .fee: "fee"
            case .debit: "debit"
            }
        }
    }

    init?(method: Method, value: Cents) {
        guard value >= 0 else { return nil }
        switch method {
        case .discount: self = .difference(-value)
        case .fee: self = .difference(value)
        case .debit: self = .debit(value)
        }
    }

    func fee(for amount: Cents) -> Cents? {
        switch self {
        case .difference(let fee): return fee
        case .debit(let paid):
            guard paid >= 0, amount >= 0 else { return nil }
            return paid - amount
        }
    }

    static func debit(amount: Cents, fee: Cents) -> Cents? {
        let (paid, overflow) = amount.addingReportingOverflow(fee)
        return overflow ? nil : paid
    }

    static func description(fee: Cents) -> String {
        if fee == 0 { return "无手续费或优惠" }
        return (fee < 0 ? "优惠 ¥" : "手续费 ¥") + LedgerFormat.money(magnitude: fee.magnitude)
    }

    static func principalTitle(for kind: TransactionKind) -> String {
        switch kind {
        case .repayment: "还款金额"
        case .transfer: "转账金额"
        case .lend: "借出本金"
        default: "原金额"
        }
    }
}

/// 记账金额输入支持纯数字与加减算式，结果非负且精确到分。
enum AmountExpression {
    static func hasOperator(_ input: String) -> Bool {
        input.contains("+") || input.contains("-") || input.contains("−")
    }

    static func evaluate(_ input: String) -> Cents? {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")
        guard !normalized.isEmpty else { return nil }
        if !hasOperator(normalized) { return Money.parse(normalized) }

        var operands: [Cents] = []
        var operators: [Character] = []
        var current = ""
        for ch in normalized {
            if ch == "+" || ch == "-" {
                guard !current.isEmpty, let value = Money.parse(current), value >= 0 else { return nil }
                operands.append(value)
                operators.append(ch)
                current = ""
            } else if ch.isWhitespace {
                continue
            } else {
                current.append(ch)
            }
        }
        guard !current.isEmpty, let last = Money.parse(current), last >= 0 else { return nil }
        operands.append(last)

        var total = operands[0]
        for (index, op) in operators.enumerated() {
            let rhs = operands[index + 1]
            let (next, overflow) = op == "+"
                ? total.addingReportingOverflow(rhs)
                : total.subtractingReportingOverflow(rhs)
            guard !overflow else { return nil }
            total = next
        }
        return total >= 0 ? total : nil
    }
}

struct FrequentCategory: Hashable, Identifiable {
    let category: String
    let subcategory: String?
    var id: String { "\(category)/\(subcategory ?? "")" }
    var label: String { subcategory.map { "\(category) › \($0)" } ?? category }

    static func top(in transactions: [LedgerTransaction], flow: CategoryFlow,
                    available: [String: Set<String>], asOf now: Date, limit: Int = 5) -> [Self] {
        let targetKind: TransactionKind = flow == .expense ? .expense : .income
        var stats: [Self: (count: Int, latest: Date)] = [:]
        for tx in LedgerTransaction.effectiveOnly(transactions, asOf: now) where tx.kind == targetKind {
            guard let cat = tx.category, let allowedSubs = available[cat] else { continue }
            let sub = tx.subcategory?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSub = (sub?.isEmpty == false) ? sub : nil
            if let resolvedSub, !allowedSubs.contains(resolvedSub) { continue }
            let item = Self(category: cat, subcategory: resolvedSub)
            let prev = stats[item]
            stats[item] = ((prev?.count ?? 0) + 1, max(prev?.latest ?? .distantPast, tx.date))
        }
        return stats
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                if lhs.value.latest != rhs.value.latest { return lhs.value.latest > rhs.value.latest }
                return lhs.key.label < rhs.key.label
            }
            .prefix(limit)
            .map(\.key)
    }
}

enum LedgerMonthProgress {
    static func fraction(year: Int, month: Int, asOf now: Date, calendar: Calendar = LedgerFormat.calendar) -> Double? {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard parts.year == year, parts.month == month, let day = parts.day,
              let days = calendar.range(of: .day, in: .month, for: now)?.count, days > 0 else { return nil }
        return min(1, max(0, Double(day) / Double(days)))
    }
}

/// 只按账单里出现的路径构建筛选目录，兼容已改名或已从记账菜单移除的历史分类。
struct BillCategoryOptions {
    enum Group: String, CaseIterable {
        case expense = "支出"
        case income = "收入"
        case shared = "收支共用"
        case other = "转账及其他"
    }

    struct Item: Identifiable {
        let name: String
        let group: Group
        let children: [String]
        var id: String { name }

        var icon: String {
            switch name {
            case "还款": "creditcard"
            case "内部转账", "转账": "arrow.left.arrow.right"
            case "退款": "arrow.uturn.backward"
            case "借出": "arrow.up.right"
            case "借入": "arrow.down.left"
            case "职业收入": "banknote"
            case "投资回报": "chart.line.uptrend.xyaxis"
            case "其他收益": "wallet.bifold"
            default: TransactionCategorySymbol.icon(for: name)
            }
        }
    }

    let items: [Item]
    let hasUncategorized: Bool

    init(bills: [LedgerTransaction], selection: BillFilter) {
        var kinds: [String: Set<TransactionKind>] = [:]
        var children: [String: Set<String>] = [:]
        var uncategorized = selection.category == .uncategorized
        for bill in bills {
            guard let name = bill.category, !name.isEmpty else {
                uncategorized = true
                continue
            }
            kinds[name, default: []].insert(bill.kind)
            if let child = bill.subcategory, !child.isEmpty {
                children[name, default: []].insert(child)
            }
        }
        if case .named(let name) = selection.category {
            children[name, default: []].formUnion(selection.subcategories)
            if kinds[name] == nil { kinds[name] = [] }
        }
        hasUncategorized = uncategorized
        items = kinds.map { name, types in
            let group: Group
            switch (types.contains(.expense), types.contains(.income)) {
            case (true, false): group = .expense
            case (false, true): group = .income
            case (true, true): group = .shared
            case (false, false): group = .other
            }
            return Item(name: name, group: group, children: (children[name] ?? []).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func item(for category: BillFilter.Category?) -> Item? {
        guard case .named(let name) = category else { return nil }
        return items.first { $0.name == name }
    }
}

enum BillPeriod: String {
    case week = "周", month = "月", year = "年", statement = "账单周期", all = "全部"

    static func options(account: Bool, statementDay: Int?) -> [Self] {
        var result: [Self] = [.week, .month, .year]
        if account {
            if statementDay != nil { result.append(.statement) }
            result.append(.all)
        }
        return result
    }

    func date(for bill: LedgerTransaction) -> Date {
        self == .statement ? bill.cardPeriodDate : bill.date
    }

    func interval(containing date: Date, calendar: Calendar, statementDay: Int?) -> DateInterval? {
        switch self {
        case .week: calendar.dateInterval(of: .weekOfYear, for: date)
        case .month: calendar.dateInterval(of: .month, for: date)
        case .year: calendar.dateInterval(of: .year, for: date)
        case .statement:
            statementDay.flatMap { CreditCardStatement.billingPeriod(containing: date, dayOfMonth: $0, calendar: calendar) }
        case .all: nil
        }
    }

    /// 账户详情始终提供当前周期，即使本期还没有消费。筛选时只提供有匹配项的周期。
    func intervals(in bills: [LedgerTransaction], calendar: Calendar, statementDay: Int?, current: Date?) -> [DateInterval] {
        if self == .all {
            let dates = bills.lazy.map(\.date)
            guard let first = dates.min() ?? current, let last = dates.max() ?? current,
                  let end = calendar.dateInterval(of: .day, for: last)?.end else { return [] }
            return [DateInterval(start: calendar.startOfDay(for: first), end: end)]
        }
        // 流水按时间读取，相邻账单通常属于同一期，避免逐笔重复计算月末边界。
        var result = Set<DateInterval>()
        var last: DateInterval?
        for bill in bills {
            let anchor = date(for: bill)
            if let last, (last.start..<last.end).contains(anchor) { continue }
            last = interval(containing: anchor, calendar: calendar, statementDay: statementDay)
            if let last { result.insert(last) }
        }
        if let current, let span = interval(containing: current, calendar: calendar, statementDay: statementDay) {
            result.insert(span)
        }
        return result.sorted { $0.start > $1.start }
    }

    func title(for interval: DateInterval, calendar: Calendar) -> String {
        switch self {
        case .week, .statement:
            let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
            let endPattern = calendar.isDate(interval.start, equalTo: lastDay, toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
            return "\(LedgerFormat.date(interval.start))–\(LedgerFormat.date(lastDay, pattern: endPattern))"
        case .month: return LedgerFormat.date(interval.start, pattern: "yyyy年M月")
        case .year: return LedgerFormat.date(interval.start, pattern: "yyyy年")
        case .all: return "全部账单"
        }
    }
}

/// 先在全账本分摊报销，再按筛选、账户和日期挑选贡献金额，避免跨账户或跨月到账丢失。
struct BillSummaryIndex {
    private let byID: [String: LedgerTransaction]

    init(effective: [LedgerTransaction]) {
        byID = Dictionary(uniqueKeysWithValues: effective.map { ($0.id, $0) })
    }

    func totals(for bills: [LedgerTransaction]) -> BillGroupSummary {
        BillGroupSummary.summarizeEffective(bills.compactMap { byID[$0.id] })
    }
}

struct BillGroupSummary: Equatable {
    let expense: Cents
    let income: Cents

    static func summarize(_ bills: [LedgerTransaction], asOf now: Date) -> Self {
        summarizeEffective(LedgerTransaction.effectiveOnly(bills, asOf: now))
    }

    static func summarizeEffective(_ effective: [LedgerTransaction]) -> Self {
        var expense: Cents = 0
        var income: Cents = 0
        for bill in effective {
            if let value = LedgerStats.contribution(bill, to: .expense) { expense += value }
            if let value = LedgerStats.contribution(bill, to: .income) { income += value }
        }
        return Self(expense: expense, income: income)
    }

    var compactText: String? {
        var parts: [String] = []
        if expense != 0 { parts.append("支 \(LedgerFormat.money(expense))") }
        if income != 0 { parts.append("收 \(LedgerFormat.money(income))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum LinkedBillDestination: Identifiable, Equatable {
    case advance(String)
    case loan(String)
    case reimbursement(String)

    var id: String {
        switch self {
        case .advance(let id): "advance:\(id)"
        case .loan(let id): "loan:\(id)"
        case .reimbursement(let id): "reimbursement:\(id)"
        }
    }

    init?(_ transaction: LedgerTransaction) {
        switch transaction.kind {
        case .advanceRecovery:
            guard let id = transaction.advanceSourceID, !id.isEmpty else { return nil }
            self = .advance(id)
        case .loanRecovery:
            guard let id = transaction.loanSourceID, !id.isEmpty else { return nil }
            self = .loan(id)
        case .reimbursement:
            guard let id = transaction.reimbursementClaimID, !id.isEmpty else { return nil }
            self = .reimbursement(id)
        default:
            return nil
        }
    }
}

extension BillFilter.Category {
    var label: String {
        switch self {
        case .named(let name): name
        case .uncategorized: "无分类"
        }
    }
}

enum BillFilterDatePreset: String, CaseIterable, Identifiable {
    case last7Days = "近7天"
    case last30Days = "近30天"
    case thisMonth = "本月"
    case lastMonth = "上月"
    case thisYear = "今年"

    var id: String { rawValue }

    func range(asOf now: Date, calendar: Calendar = LedgerFormat.calendar) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            return start...today
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
            return start...today
        case .thisMonth:
            return Self.intervalRange(calendar.dateInterval(of: .month, for: today), fallback: today, calendar: calendar)
        case .lastMonth:
            let previous = calendar.date(byAdding: .month, value: -1, to: today) ?? today
            return Self.intervalRange(calendar.dateInterval(of: .month, for: previous), fallback: today, calendar: calendar)
        case .thisYear:
            return Self.intervalRange(calendar.dateInterval(of: .year, for: today), fallback: today, calendar: calendar)
        }
    }

    static func matching(_ days: ClosedRange<Date>?, asOf now: Date, calendar: Calendar = LedgerFormat.calendar) -> Self? {
        guard let days else { return nil }
        let start = calendar.startOfDay(for: days.lowerBound)
        let end = calendar.startOfDay(for: days.upperBound)
        return allCases.first { preset in
            let candidate = preset.range(asOf: now, calendar: calendar)
            return calendar.isDate(start, inSameDayAs: candidate.lowerBound)
                && calendar.isDate(end, inSameDayAs: candidate.upperBound)
        }
    }

    private static func intervalRange(_ interval: DateInterval?, fallback: Date, calendar: Calendar) -> ClosedRange<Date> {
        guard let interval,
              let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) else {
            return fallback...fallback
        }
        return calendar.startOfDay(for: interval.start)...calendar.startOfDay(for: lastDay)
    }
}

enum BillFilterKindGroup {
    static let primary: [TransactionKind] = [.expense, .income, .transfer, .repayment, .refund]
    static let secondary: [TransactionKind] = TransactionKind.allCases.filter { !primary.contains($0) }
}

struct BillFilterAccountOptions {
    enum Group: String, CaseIterable {
        case asset = "资产账户"
        case liability = "负债账户"
        case inactive = "已停用"
        case historical = "历史账户"
    }

    struct Item: Identifiable, Equatable {
        let name: String
        let group: Group
        let state: AccountState?
        var id: String { name }
    }

    let items: [Item]

    init(accountStates: [AccountState], transactions: [LedgerTransaction], selected: String?) {
        var seen: Set<String> = []
        var grouped: [Group: [Item]] = [:]
        for state in accountStates where !state.name.isEmpty && seen.insert(state.name).inserted {
            let group: Group = state.isInactive ? .inactive : (state.isLiability ? .liability : .asset)
            grouped[group, default: []].append(Item(name: state.name, group: group, state: state))
        }
        let extraNames = Set(
            transactions.flatMap { [$0.account, $0.toAccount].compactMap { $0 } }
                + [selected].compactMap { $0 }
        )
        .filter { !$0.isEmpty && !seen.contains($0) }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        grouped[.historical] = extraNames.map { Item(name: $0, group: .historical, state: nil) }
        items = Group.allCases.flatMap { grouped[$0] ?? [] }
    }

    func items(in group: Group) -> [Item] {
        items.filter { $0.group == group }
    }

    func state(for name: String) -> AccountState? {
        items.first { $0.name == name }?.state
    }
}

struct BillFilterChip: Identifiable, Equatable {
    enum Field: String, Hashable {
        case days, account, category, kind, tag
    }

    let field: Field
    let title: String
    var id: Field { field }
}

enum BillFilterSummary {
    static func chips(for filter: BillFilter, asOf now: Date, calendar: Calendar = LedgerFormat.calendar) -> [BillFilterChip] {
        var result: [BillFilterChip] = []
        if let days = filter.days {
            let title = BillFilterDatePreset.matching(days, asOf: now, calendar: calendar)?.rawValue
                ?? "\(LedgerFormat.date(days.lowerBound)) 至 \(LedgerFormat.date(days.upperBound))"
            result.append(BillFilterChip(field: .days, title: title))
        }
        if let account = filter.account {
            result.append(BillFilterChip(field: .account, title: "账户 \(account)"))
        }
        if let category = filter.category {
            let children = filter.subcategories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let title = children.isEmpty
                ? "分类 \(category.label)"
                : "\(category.label) / \(children.joined(separator: "、"))"
            result.append(BillFilterChip(field: .category, title: title))
        }
        if let kind = filter.kind {
            result.append(BillFilterChip(field: .kind, title: LedgerFormat.kind(kind)))
        }
        if let tag = filter.tag {
            result.append(BillFilterChip(field: .tag, title: "#\(tag)"))
        }
        return result
    }

    static func removing(_ field: BillFilterChip.Field, from filter: BillFilter) -> BillFilter {
        var copy = filter
        switch field {
        case .days: copy.days = nil
        case .account: copy.account = nil
        case .category:
            copy.category = nil
            copy.subcategories.removeAll()
        case .kind: copy.kind = nil
        case .tag: copy.tag = nil
        }
        return copy
    }
}
