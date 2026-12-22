import Charts
import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 分类和日历共用所选月份，趋势独立选择范围。
struct ReportsTab: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppModel
    @State private var section: ReportSection = .pie
    @State private var displayedMonth: Int?
    @State private var trendRange: TrendRange = .sixMonths

    enum ReportSection: String, CaseIterable, Identifiable {
        case pie, trend, calendar
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pie: return "分类"
            case .trend: return "趋势"
            case .calendar: return "日历"
            }
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private var availableMonths: [Int] {
        var keys = Set<Int>()
        for transaction in model.effectiveTransactions {
            let components = calendar.dateComponents([.year, .month], from: transaction.date)
            if let year = components.year, let month = components.month { keys.insert(year * 100 + month) }
        }
        return keys.sorted(by: >)
    }

    private var monthInfo: (year: Int, month: Int)? {
        guard let key = displayedMonth ?? LedgerMonthSelection.initialKey(availableMonths, asOf: model.now) else { return nil }
        return (key / 100, key % 100)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("报表", selection: $section) {
                    ForEach(ReportSection.allCases) { section in
                        Text(section.label).tag(section)
                    }
                }
                .ledgerSegmentedStyle()
                .accessibilityIdentifier("report.section")
                .padding(.horizontal)

                if section == .trend {
                    Picker("趋势范围", selection: $trendRange) {
                        ForEach(TrendRange.allCases) { range in
                            Text(range.label).tag(range)
                        }
                    }
                    .ledgerSegmentedStyle()
                    .accessibilityIdentifier("report.trend.range")
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    TrendSection(model: model, calendar: calendar, range: trendRange)
                } else if let info = monthInfo {
                    monthSwitcher(info: info)
                    if section == .pie {
                        PieSection(model: model, year: info.year, month: info.month, calendar: calendar)
                    } else {
                        CalendarSection(model: model, year: info.year, month: info.month, calendar: calendar)
                    }
                } else {
                    ContentUnavailableView("没有账单", systemImage: "chart.pie")
                }
            }
            .navigationTitle("报表")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AddTransactionButton(model: model) }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("预算") { BudgetView(model: model).navigationTitle("预算") }
                        .accessibilityLabel("预算")
                }
            }
            .onChange(of: availableMonths, initial: true) { _, keys in
                if displayedMonth == nil || !keys.contains(displayedMonth!) {
                    displayedMonth = LedgerMonthSelection.initialKey(keys, asOf: model.now)
                }
            }
        }
    }

    private func monthSwitcher(info: (year: Int, month: Int)) -> some View {
        let index = availableMonths.firstIndex(of: info.year * 100 + info.month)
        return HStack(spacing: 2) {
            Button {
                guard let index, index + 1 < availableMonths.count else { return }
                displayedMonth = availableMonths[index + 1]
            } label: { Image(systemName: "chevron.left").ledgerTapTarget() }
            .disabled(index == nil || index! + 1 >= availableMonths.count)
            .accessibilityIdentifier("report.previousMonth")

            Menu {
                ForEach(availableMonths, id: \.self) { key in
                    Button(LedgerFormat.month(year: key / 100, month: key % 100)) { displayedMonth = key }
                }
            } label: {
                Text(LedgerFormat.month(year: info.year, month: info.month)).font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }

            Button {
                guard let index, index > 0 else { return }
                displayedMonth = availableMonths[index - 1]
            } label: { Image(systemName: "chevron.right").ledgerTapTarget() }
            .disabled(index == nil || index! <= 0)
            .accessibilityIdentifier("report.nextMonth")
        }
        .padding(.vertical, 6)
    }
}

// MARK: - 饼图

private struct PieSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppModel
    let year: Int
    let month: Int
    let calendar: Calendar
    @State private var bySubcategory = false
    @State private var legendExpanded = false
    @State private var selection: ReportSelection?

    private var breakdown: [CategoryBreakdown] {
        bySubcategory
            ? CategoryStats.expenseBySubcategory(model.effectiveTransactions, calendar: calendar, year: year, month: month)
            : CategoryStats.expenseByCategory(model.effectiveTransactions, calendar: calendar, year: year, month: month)
    }

    var body: some View {
        let breakdown = breakdown
        let chartBreakdown = breakdown.filter { $0.amount > 0 }
        let colorIndices = LedgerPalette.pieColorIndices(for: chartBreakdown.map(\.name))
        let chartColors = colorIndices.map { LedgerColor.category($0) }
        let colorsByName = Dictionary(uniqueKeysWithValues: zip(chartBreakdown.map(\.name), chartColors))
        let plottedTotal = chartBreakdown.reduce(0.0) { $0 + Double($1.amount) }
        List {
            if breakdown.isEmpty {
                ContentUnavailableView("这个月没有支出", systemImage: "chart.pie")
            } else {
                Section {
                    Picker("粒度", selection: $bySubcategory) {
                        Text("分类").tag(false)
                        Text("子分类").tag(true)
                    }
                    .ledgerSegmentedStyle()
                    .accessibilityIdentifier("report.category.granularity")
                }
                Section {
                    if typeSize >= .xxLarge || chartBreakdown.isEmpty {
                        LedgerValueRow(title: "支出", value: LedgerFormat.money(breakdown.reduce(0) { $0 + $1.amount }))
                            .accessibilityIdentifier("report.category.total")
                    }
                    if !chartBreakdown.isEmpty {
                        Chart(chartBreakdown) { item in
                            SectorMark(
                                angle: .value("金额", Double(item.amount) / 100),
                                innerRadius: .ratio(ReportSelection.innerRadiusRatio),
                                angularInset: 1
                            )
                            .foregroundStyle(by: .value("分类", item.name))
                            .cornerRadius(3)
                        }
                        .chartForegroundStyleScale(domain: chartBreakdown.map(\.name), range: chartColors)
                        .accessibilityIdentifier("report.pie")
                        .chartOverlay { proxy in
                            GeometryReader { geometry in
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture { location in
                                        guard let anchor = proxy.plotFrame else { return }
                                        let frame = geometry[anchor]
                                        let point = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
                                        guard let name = ReportSelection.category(at: point, plotSize: frame.size, in: chartBreakdown) else { return }
                                        showBills(for: name)
                                    }
                                    .accessibilityHidden(true)
                            }
                        }
                        .chartBackground { _ in
                            let total = breakdown.reduce(0) { $0 + $1.amount }
                            if typeSize < .xxLarge {
                                VStack(spacing: 2) {
                                    Text(LedgerFormat.money(total)).font(.headline).monospacedDigit()
                                    Text("支出").font(.caption2).foregroundStyle(LedgerColor.secondary)
                                }
                            }
                        }
                        .chartLegend(.hidden)
                        .frame(height: typeSize.isAccessibilitySize ? 280 : 240)

                        ReportPieLegend(items: chartBreakdown, colorsByName: colorsByName,
                                        expanded: $legendExpanded, onSelect: showBills)
                    }
                }
                Section {
                    ForEach(breakdown) { item in
                        let share: Double? = item.amount > 0 && plottedTotal > 0 ? Double(item.amount) / plottedTotal : nil
                        let shareText = share.map { value in
                            value < 0.001 ? "<0.1%" : value.formatted(.percent.precision(.fractionLength(0...1)))
                        }
                        Button {
                            showBills(for: item.name)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                LedgerPair {
                                    HStack(spacing: 8) {
                                        if let color = colorsByName[item.name] {
                                            Circle().fill(color).frame(width: 9, height: 9)
                                                .accessibilityHidden(true)
                                        }
                                        Text(item.name)
                                    }
                                } trailing: {
                                    HStack(alignment: .firstTextBaseline) {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(LedgerFormat.money(item.amount))
                                                .font(.body.weight(.semibold)).monospacedDigit()
                                            Text(shareText.map { "\($0) · \(item.count) 笔" } ?? "\(item.count) 笔")
                                                .font(.caption).foregroundStyle(LedgerColor.secondary)
                                        }
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(LedgerColor.secondary)
                                    }
                                }
                                if let share, let color = colorsByName[item.name] {
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.primary.opacity(0.07))
                                            Capsule().fill(color).frame(width: max(4, geo.size.width * min(1, share)))
                                        }
                                    }
                                    .frame(height: 4)
                                    .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("report.category.\(item.name)")
                    }
                } header: { Text("明细") } footer: {
                    if chartBreakdown.isEmpty {
                        Text("本月只有零额或冲减项。点按分类查看账单。")
                    } else {
                        Text("点按扇区、图例或分类查看支出。分类汇总不含转账和还款手续费。")
                        if breakdown.contains(where: { $0.amount < 0 }) { Text("图表仅绘制正支出，冲减项见明细。") }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: bySubcategory) { legendExpanded = false }
        .onChange(of: year * 100 + month) { legendExpanded = false }
        .sheet(item: $selection) { selection in
            ReportBillsView(model: model, selection: selection)
        }
    }

    private func showBills(for name: String) {
        selection = ReportSelection(year: year, month: month, scope: .category(name, bySubcategory: bySubcategory))
    }
}

private struct ReportPieLegend: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let items: [CategoryBreakdown]
    let colorsByName: [String: Color]
    @Binding var expanded: Bool
    let onSelect: (String) -> Void

    private let previewLimit = 6

    var body: some View {
        let canExpand = items.count > previewLimit
        let showAmounts = canExpand && expanded
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                            count: typeSize.isAccessibilitySize ? 1 : 2)
        let plottedTotal = items.reduce(0.0) { $0 + Double($1.amount) }

        Group {
            if !showAmounts {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(items.prefix(previewLimit)) { item in
                        legendButton(item, plottedTotal: plottedTotal, showAmount: false)
                    }
                }
            }
            if canExpand {
                Button {
                    expanded.toggle()
                } label: {
                    Label(showAmounts ? "收起图例" : "查看全部 \(items.count) 项",
                          systemImage: showAmounts ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(LedgerColor.accent)
                .accessibilityIdentifier("report.legend.toggle")
            }
            if showAmounts {
                ForEach(items) { item in
                    legendButton(item, plottedTotal: plottedTotal, showAmount: true)
                }
            }
        }
    }

    private func legendButton(_ item: CategoryBreakdown, plottedTotal: Double, showAmount: Bool) -> some View {
        // Match the denominator of the ring, which only draws positive contributions.
        let fraction = Double(item.amount) / plottedTotal
        let share = fraction < 0.001 ? "<0.1%" : fraction.formatted(.percent.precision(.fractionLength(0...1)))
        let amount = LedgerFormat.money(item.amount)
        return Button {
            onSelect(item.name)
        } label: {
            LedgerPair {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(colorsByName[item.name] ?? LedgerColor.secondary)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(item.name)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                Text(showAmount ? amount : share)
                    .fontWeight(showAmount ? .semibold : .regular)
                    .monospacedDigit()
                    .foregroundStyle(showAmount ? Color.primary : LedgerColor.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
        .accessibilityValue("\(amount) 元，占 \(share)")
        .accessibilityIdentifier("report.legend.\(item.name)")
    }
}

// MARK: - 趋势

private struct TrendSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppModel
    let calendar: Calendar
    let range: TrendRange
    @State private var selectedMonth: ReportSelection?

    private var monthly: [MonthlySummary] {
        range.summaries(LedgerStats.monthly(model.effectiveTransactions, calendar: calendar),
                        asOf: model.now, calendar: calendar)
    }

    private func chart(_ monthly: [MonthlySummary]) -> some View {
        Chart(TrendPoint.points(monthly)) { point in
            BarMark(x: .value("月份", point.monthKey), y: .value("金额", Double(point.amount) / 100))
                .foregroundStyle(by: .value("类型", point.series.rawValue))
                .position(by: .value("类型", point.series.rawValue))
                .cornerRadius(2)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerFormat.money(point.amount))
        }
        .accessibilityIdentifier("report.trend")
        .chartXAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let key = value.as(String.self) { Text(String(key.suffix(5))).lineLimit(1) }
                }
            }
        }
        .chartForegroundStyleScale(["支出": LedgerColor.expense, "收入": LedgerColor.income])
        .chartLegend(position: .bottom)
    }

    var body: some View {
        let monthly = monthly
        List {
            if monthly.isEmpty {
                ContentUnavailableView("所选范围没有账单", systemImage: "chart.line.uptrend.xyaxis")
            } else {
                Section("月度收支") {
                    if monthly.count > 6 || typeSize.isAccessibilitySize {
                        ScrollView(.horizontal) {
                            chart(monthly)
                                .frame(width: max(280, CGFloat(monthly.count) * (typeSize.isAccessibilitySize ? 140 : 58)),
                                       height: typeSize.isAccessibilitySize ? 300 : 260)
                        }
                        .defaultScrollAnchor(.trailing)
                        .id(range)
                    } else {
                        chart(monthly).frame(height: 260)
                    }
                }
                Section("明细") {
                    ForEach(monthly.reversed(), id: \.yearMonthKey) { month in
                        Button {
                            selectedMonth = ReportSelection(year: month.year, month: month.month, scope: .monthly(.expense))
                        } label: {
                            HStack(spacing: 8) {
                                monthDetail(month)
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("report.trend.month.\(month.yearMonthKey)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .sheet(item: $selectedMonth) { selection in
            ReportBillsView(model: model, selection: selection)
        }
    }

    private func monthDetail(_ month: MonthlySummary) -> some View {
        let title = LedgerFormat.month(year: month.year, month: month.month)
        let expense = LedgerFormat.money(month.expense)
        let income = LedgerFormat.money(month.income)
        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack {
                    Text(title)
                    Spacer()
                    Text("支 \(expense)").monospacedDigit().foregroundStyle(LedgerColor.expense)
                    Text("收 \(income)").monospacedDigit().foregroundStyle(LedgerColor.income)
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.subheadline)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                LedgerValueRow(title: "支出", value: expense).foregroundStyle(LedgerColor.expense)
                LedgerValueRow(title: "收入", value: income).foregroundStyle(LedgerColor.income)
            }
            .accessibilityIdentifier("report.trend.stacked")
        }
    }
}

// MARK: - 日历

private struct CalendarSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppModel
    let year: Int
    let month: Int
    let calendar: Calendar

    private var byDay: [Int: Cents] {
        CategoryStats.expenseByDay(model.effectiveTransactions, calendar: calendar, year: year, month: month)
    }

    private var maxDay: Cents { byDay.values.max() ?? 0 }

    @State private var selection: ReportSelection?

    @ScaledMetric(relativeTo: .caption2) private var scaledDayWidth = 44.0
    private var dayWidth: CGFloat { max(44, scaledDayWidth) }

    private let weekdaySymbols = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        List {
            Section {
                if typeSize >= .xxxLarge {
                    ForEach(MonthCell.cells(year: year, month: month).compactMap { item -> Int? in
                        if case .day(let day) = item { return day }; return nil
                    }, id: \.self) { day in
                        Button { open(day) } label: {
                            LedgerPair { Text("\(day)日") } trailing: {
                                Text(byDay[day].map { LedgerFormat.money($0) } ?? "无支出").monospacedDigit()
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(month)月\(day)日，支出 \(LedgerFormat.money(byDay[day] ?? 0))")
                        .accessibilityIdentifier("calendar.day.\(day)")
                    }
                } else {
                    ScrollView(.horizontal) {
                        let columns = Array(repeating: GridItem(.fixed(dayWidth), spacing: 4), count: 7)
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(MonthCell.cells(year: year, month: month)) { item in
                                switch item {
                                case .weekday(let index):
                                    Text(weekdaySymbols[index]).font(.caption2).foregroundStyle(LedgerColor.secondary)
                                case .padding:
                                    Color.clear.frame(minHeight: 44).accessibilityHidden(true)
                                case .day(let day):
                                    Button { open(day) } label: { cell(day: day) }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("\(month)月\(day)日，支出 \(LedgerFormat.money(byDay[day] ?? 0))")
                                        .accessibilityHint("查看当天的支出账单")
                                        .accessibilityIdentifier("calendar.day.\(day)")
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("少")
                        ForEach([0.25, 0.5, 0.75, 1.0], id: \.self) { intensity in
                            RoundedRectangle(cornerRadius: 2).fill(LedgerColor.heat(intensity, dark: colorScheme == .dark)).frame(width: 18, height: 10)
                        }
                        Text("多")
                }
                    Text("点日期查看完整金额")
                }
                .font(.caption2).foregroundStyle(LedgerColor.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .sheet(item: $selection) { selection in
            ReportBillsView(model: model, selection: selection)
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    private func open(_ day: Int) {
        selection = ReportSelection(year: year, month: month, scope: .day(day))
    }

    private func cell(day: Int) -> some View {
        let amount = byDay[day] ?? 0
        let intensity = maxDay > 0 ? Double(amount) / Double(maxDay) : 0
        return VStack(spacing: 2) {
            Text("\(day)").font(.caption)
            Text(amount > 0 ? LedgerFormat.calendarMoney(amount) : " ")
                .font(.caption2).monospacedDigit().lineLimit(1)
        }
        .frame(minHeight: 56)
        .frame(maxWidth: .infinity)
        .background(amount > 0 ? LedgerColor.heat(intensity, dark: colorScheme == .dark) : Color(.secondarySystemBackground))
        .foregroundStyle(Color.primary)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// 汇总和明细均采用实时的已生效账单；编辑后刷新，不缓存旧金额或笔数。
struct ReportBillsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Bindable var model: AppModel
    let selection: ReportSelection
    @State private var editing: LedgerTransaction?

    var body: some View {
        let transactions = selection.transactions(in: model.effectiveTransactions)
        let ordered = model.billSort == .date ? transactions : transactions.sorted {
            selection.amount(for: $0) > selection.amount(for: $1)
        }
        let total = transactions.reduce(0) { $0 + selection.amount(for: $1) }
        let flow = selection.isIncome ? "收入" : "支出"
        NavigationStack {
            List {
                Section {
                    LedgerValueRow(title: "计入\(flow)", value: LedgerFormat.money(total))
                        .monospacedDigit().accessibilityIdentifier("report.detail.total")
                    Text("\(selection.period) · \(transactions.count) 笔")
                        .font(.subheadline).foregroundStyle(LedgerColor.secondary)
                } footer: {
                    switch selection.scope {
                    case .monthly(.expense):
                        Text("支出扣除退款、报销及朋友承担的部分，计入转账与还款的手续费或优惠。")
                    case .monthly(.income):
                        Text("汇总本月已生效且计入收支的收入账单。")
                    case .category, .day:
                        Text("按扣除退款、报销及朋友分摊后的自付金额汇总。不含“不计收支”、未生效账单和转账手续费。")
                    }
                }
                if transactions.isEmpty {
                    ContentUnavailableView("没有\(flow)账单", systemImage: "tray", description: Text("这个范围内没有计入\(flow)的账单。"))
                        .accessibilityIdentifier("report.detail.empty")
                } else {
                    Section {
                        ForEach(ordered) { transaction in
                            Button { editing = transaction } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    LedgerPair {
                                        Text(rowTitle(transaction))
                                    } trailing: {
                                        Text(LedgerFormat.money(selection.amount(for: transaction))).monospacedDigit()
                                    }
                                    Text([LedgerFormat.date(transaction.date, pattern: model.billSort == .amount ? "yyyy年M月d日" : "M月d日"),
                                          transaction.account, transaction.toAccount.map { "→ " + $0 },
                                          transaction.category, transaction.subcategory].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(LedgerColor.secondary)
                                    if let advance = transaction.advanceAmount {
                                        Text("原垫付 \(LedgerFormat.money(advance)) · 免收 \(LedgerFormat.money(transaction.advanceWaived ?? 0))")
                                            .font(.caption).foregroundStyle(LedgerColor.secondary).monospacedDigit()
                                    }
                                    if let refunded = transaction.refundedAmount {
                                        Text("实付 \(LedgerFormat.money(transaction.paidAmount)) · 已退 \(LedgerFormat.money(refunded))")
                                            .font(.caption).foregroundStyle(LedgerColor.secondary).monospacedDigit()
                                    }
                                    if let reimbursed = transaction.reimbursedAmount, reimbursed > 0 {
                                        Text("已报销 \(LedgerFormat.money(reimbursed))")
                                            .font(.caption).foregroundStyle(LedgerColor.secondary)
                                    }
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("report.bill.\(transaction.id)")
                        }
                    } header: {
                        BillListHeader(title: "\(flow)账单", sort: $model.billSort)
                    }
                }
            }
            .navigationTitle(selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(item: $editing) { transaction in
                TransactionForm(mode: .edit(transaction), onSaved: { model.reload(context: context) })
            }
        }
    }

    private func rowTitle(_ transaction: LedgerTransaction) -> String {
        if transaction.kind == .transfer || transaction.kind == .repayment {
            return LedgerFormat.kind(transaction.kind) + (transaction.fee < 0 ? "优惠" : "手续费")
        }
        return transaction.note.isEmpty ? (transaction.category ?? "未分类") : transaction.note
    }
}
