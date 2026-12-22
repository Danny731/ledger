import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

enum BillSort: CaseIterable {
    case date
    case amount

    var label: String { self == .date ? "按时间" : "按金额" }
}

struct BillListHeader: View {
    let title: String?
    var subtitle: String? = nil
    @Binding var sort: BillSort

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary) }
                Spacer(minLength: 0)
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(BillSort.allCases, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sort.label)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LedgerColor.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(LedgerColor.accent.opacity(0.09), in: Capsule())
                    .ledgerTapTarget()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("排序方式")
                .accessibilityValue(sort.label)
                .accessibilityIdentifier("bills.sort")
            }
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColor.secondary)
            }
        }
    }
}

struct BillsTab: View {
    let model: AppModel
    var onImportLibrary: () -> Void = {}
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            BillBrowser(model: model, bills: model.billTransactions, searchText: searchText,
                        onImportLibrary: onImportLibrary) { EmptyView() }
                .searchable(text: $searchText, prompt: "搜索备注、分类、账户、金额、标签")
                .navigationTitle("账单")
        }
    }
}

/// 总账与账户详情共用时间范围、筛选、统计和分组。账户页在传入时已限定可见流水。
struct BillBrowser<Header: View>: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var model: AppModel
    let bills: [LedgerTransaction]
    var accountName: String?
    var isCreditCard = false
    var statementDay: Int?
    var postingIDs: Set<String> = []
    var searchText = ""
    var onImportLibrary: () -> Void = {}
    @ViewBuilder var header: () -> Header
    @State private var filter = BillFilter()
    @State private var showFilters = false
    @State private var batch: ExpenseBatch?
    @State private var selection: BillPeriod?
    @State private var selectedDate: Date?
    @State private var editing: LedgerTransaction?
    @State private var linkedDetail: LinkedBillDestination?
    @State private var repeatingFrom: LedgerTransaction?
    @State private var refundingFrom: LedgerTransaction?
    @State private var pendingDelete: LedgerTransaction?
    @State private var showPaymentImport = false
    @State private var posting: PostingRequest?
    private var period: BillPeriod {
        selection ?? (statementDay == nil ? .month : .statement)
    }

    var body: some View {
        let matches = matchingBills(in: bills)
        let periods = period.intervals(in: filter.isActive && !matches.isEmpty ? matches : bills,
                                       calendar: beijingCalendar, statementDay: statementDay,
                                       current: accountName != nil && (!filter.isActive || matches.isEmpty) ? model.now : nil)
        let interval = selectedPeriod(in: periods)
            ?? (filter.isActive ? period.interval(containing: model.now, calendar: beijingCalendar, statementDay: statementDay) : nil)
        let summary = BillSummaryIndex(effective: model.effectiveTransactions)
        return List {
            header()
            if filter.isActive { filterControls }
            if searching && !filter.isActive {
                if matches.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else if model.billSort == .amount {
                    Section {
                        ForEach(sortedByAmount(matches)) { transaction in row(transaction, metadataStyle: .fullDate) }
                    } header: {
                        BillListHeader(title: nil, sort: $model.billSort)
                    }
                } else {
                    billGroups(matches, by: .month, pattern: "yyyy年M月", summary: summary)
                }
            } else if let customDays = filter.days {
                customRangeView(days: customDays, bills: matches, summary: summary)
            } else if let interval {
                Section {
                    Picker("账单周期", selection: periodSelection(interval, bills: matches)) {
                        ForEach(BillPeriod.options(account: accountName != nil, statementDay: statementDay), id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .ledgerSegmentedStyle()
                    .accessibilityIdentifier("bills.period")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } header: {
                    if let accountName {
                        LedgerPair(alignment: .center) {
                            Text("账户流水")
                        } trailing: {
                            if isCreditCard, let statementDay {
                                Button {
                                    posting = PostingRequest(account: accountName, day: statementDay,
                                                             bills: bills.reversed().filter { postingIDs.contains($0.id) },
                                                             single: false)
                                } label: {
                                    Label("调整账单归属", systemImage: "calendar.badge.clock")
                                        .font(.subheadline).frame(minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("account.posting.open")
                            }
                        }
                    }
                }
                periodView(interval, periods: periods, bills: matches, summary: summary)
            } else {
                ContentUnavailableView {
                    Label("还没有账单", systemImage: "tray")
                } description: {
                    Text("可以先到主页的资产页添加账户，或导入历史账单。")
                } actions: {
                    Button("管理账户", action: model.openAssets).buttonStyle(.bordered).accessibilityIdentifier("empty.accounts")
                    Button("导入历史账单", action: onImportLibrary).buttonStyle(.bordered).accessibilityIdentifier("empty.import")
                }
            }
        }
        .listSectionSpacing(12)
        .onChange(of: statementDay) {
            selection = nil
            selectedDate = nil
        }
        .toolbar {
            if accountName == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let expenses = matches.filter { bill in
                            guard bill.kind == .expense else { return false }
                            if (searching && !filter.isActive) || filter.days != nil { return true }
                            guard let interval else { return false }
                            return (interval.start..<interval.end).contains(bill.date)
                        }
                        batch = ExpenseBatch(bills: model.billSort == .amount ? sortedByAmount(expenses) :
                            expenses.sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) })
                    } label: { Label("批量改分类", systemImage: "checklist") }
                    .accessibilityIdentifier("bills.batch")
                }
                ToolbarItem(placement: .topBarTrailing) { AddTransactionButton(model: model) }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showPaymentImport = true } label: { Image(systemName: "square.and.arrow.down.on.square") }
                        .accessibilityLabel("导入支付账单")
                }
            }
            ToolbarItem(placement: accountName == nil ? .topBarLeading : .topBarTrailing) {
                Button { showFilters = true } label: {
                    Label("筛选账单", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityValue(filter.isActive ? "已启用" : "")
                .accessibilityIdentifier("bills.filter.open")
            }
        }
        .sheet(item: $posting) { request in
            CardPostingSheet(model: model, request: request)
        }
        .sheet(item: $batch) { batch in
            ExpenseBatchEditor(bills: batch.bills) { count in
                model.reload(context: context)
                model.showToast("已修改 \(count) 笔支出的分类")
            }
        }
        .sheet(item: $editing) { transaction in
            TransactionForm(mode: .edit(transaction), onSaved: { model.reload(context: context) })
        }
        .sheet(item: $linkedDetail) { destination in
            LinkedBillDetailSheet(model: model, destination: destination)
        }
        .sheet(item: $repeatingFrom) { source in
            TransactionForm(mode: .repeatEntry(source), onSaved: { model.reload(context: context) })
        }
        .sheet(item: $refundingFrom) { target in
            TransactionForm(mode: .create, presetRefundTarget: target, onSaved: { model.reload(context: context) })
        }
        .sheet(isPresented: $showPaymentImport, onDismiss: { model.reload(context: context) }) {
            PaymentImportSheet(onImported: { model.reload(context: context) })
        }
        .sheet(isPresented: $showFilters) {
            BillFilterSheet(
                filter: filter,
                defaultDays: defaultFilterDays(for: interval),
                transactions: bills,
                accountStates: model.accountStates,
                repaymentBanks: AccountBank.repaymentRecipients(in: model.transactions, asOf: model.now),
                now: model.now,
                fixedAccount: accountName
            ) { filter = $0 }
        }
        .alert("删除这笔账单？", isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) { confirmDelete() }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            if InstallmentLedger.plans(model.transactions).contains(where: { $0.id == pendingDelete?.id }) {
                Text("未登记账户的待还期会一起删除。已有付款账户的还款会保留为单独账单。")
            } else {
                Text("余额和净资产会随之变化。")
            }
        }
    }

    private func selectedPeriod(in periods: [DateInterval]) -> DateInterval? {
        let calendar = beijingCalendar
        if let selectedDate, let interval = period.interval(containing: selectedDate, calendar: calendar, statementDay: statementDay),
           periods.contains(interval) {
            return interval
        }
        return periods.first { $0.start <= model.now } ?? periods.last
    }

    private func periodSelection(_ interval: DateInterval, bills: [LedgerTransaction]) -> Binding<BillPeriod> {
        Binding(get: { period }, set: { newPeriod in
            guard newPeriod != period else { return }
            let dates = interval.start..<interval.end
            if dates.contains(model.now) {
                selectedDate = model.now
            } else if selectedDate.map(dates.contains) != true {
                selectedDate = bills.lazy.map(period.date(for:)).filter(dates.contains).max()
            }
            selection = newPeriod
        })
    }

    private func periodSwitcher(_ interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction]) -> some View {
        let index = periods.firstIndex(of: interval)
        let previous = index.flatMap { periods.indices.contains($0 + 1) ? periods[$0 + 1] : nil }
        let next = index.flatMap { $0 > 0 ? periods[$0 - 1] : nil }
        let calendar = beijingCalendar

        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Menu {
                ForEach(periods, id: \.start) { interval in
                    Button(period.title(for: interval, calendar: calendar)) { select(interval, from: bills) }
                }
            } label: {
                Text(period.title(for: interval, calendar: calendar))
                    .font(.headline)
                    .multilineTextAlignment(.leading)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("bills.period.current")
            HStack(spacing: 8) {
                Button {
                    if let previous { select(previous, from: bills) }
                } label: {
                    Image(systemName: "chevron.left").ledgerTapTarget()
                }
                .buttonStyle(.borderless)
                .disabled(previous == nil)
                .accessibilityLabel("上一个周期")
                .accessibilityIdentifier(period == .month ? "bills.previousMonth" : "bills.previousPeriod")

                Button {
                    if let next { select(next, from: bills) }
                } label: {
                    Image(systemName: "chevron.right").ledgerTapTarget()
                }
                .buttonStyle(.borderless)
                .disabled(next == nil)
                .accessibilityLabel("下一个周期")
                .accessibilityIdentifier(period == .month ? "bills.nextMonth" : "bills.nextPeriod")
            }
            .fixedSize()
        }
    }

    private func select(_ interval: DateInterval, from bills: [LedgerTransaction]) {
        let dates = interval.start..<interval.end
        selectedDate = dates.contains(model.now) ? model.now : bills.lazy.map(period.date(for:)).filter(dates.contains).max() ?? interval.start
    }

    @ViewBuilder private func periodView(_ interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction],
                                         summary: BillSummaryIndex) -> some View {
        let calendar = beijingCalendar
        let dates = interval.start..<interval.end
        let visible = bills.filter { dates.contains(period.date(for: $0)) }
        let totals = summary.totals(for: visible)
        summarySection(interval: interval, periods: periods, bills: bills, expense: totals.expense,
                       income: totals.income, count: visible.count, filtered: filter.isActive)
        if visible.isEmpty {
            Text(filter.isActive ? "没有符合条件的账单" : "本期没有账单")
                .foregroundStyle(LedgerColor.secondary)
        } else if model.billSort == .amount {
            Section {
                ForEach(sortedByAmount(visible)) { transaction in row(transaction, metadataStyle: .fullDate) }
            } header: {
                BillListHeader(title: period.title(for: interval, calendar: calendar), sort: $model.billSort)
            }
        } else {
            let byMonth = period == .year || period == .all
            billGroups(visible, by: byMonth ? .month : .day,
                       pattern: period == .all ? "yyyy年M月" : (byMonth ? "M月" : "M月d日"), summary: summary)
        }
    }

    private func billGroups(_ bills: [LedgerTransaction], by component: Calendar.Component, pattern: String,
                            summary: BillSummaryIndex) -> some View {
        let calendar = beijingCalendar
        let groups = Dictionary(grouping: bills) { calendar.dateInterval(of: component, for: $0.date)?.start ?? $0.date }
        let days = groups.keys.sorted(by: >)
        return ForEach(days, id: \.self) { day in
            Section {
                let bills = groups[day] ?? []
                let ordered = bills.sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) }
                ForEach(ordered) { transaction in
                    row(transaction, metadataStyle: component == .day ? .dayGroup : .dated)
                }
            } header: {
                let title = LedgerFormat.date(day, pattern: pattern)
                let subtotal = summary.totals(for: groups[day] ?? []).compactText
                if day == days.first {
                    BillListHeader(title: title, subtitle: subtotal, sort: $model.billSort)
                } else {
                    LedgerPair {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    } trailing: {
                        if let subtotal {
                            Text(subtotal).font(.caption).monospacedDigit().foregroundStyle(LedgerColor.secondary)
                        }
                    }
                }
            }
        }
    }

    private func summarySection(interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction],
                                expense: Cents, income: Cents, count: Int, filtered: Bool) -> some View {
        let footer: String? = if period == .statement {
            "按信用卡账单归属筛选，列表保留原交易日期。分期按购买金额统计，收支小计与应还金额可能不同。"
        } else if filtered {
            "收支小计按报表口径，只汇总已生效账单。"
        } else {
            nil
        }
        return summaryCardSection(expense: expense, income: income, count: count, filtered: filtered, footer: footer) {
            if period == .all {
                Text("全部账单").font(.headline).frame(minHeight: 44)
            } else {
                periodSwitcher(interval, periods: periods, bills: bills).tint(.white)
            }
        }
    }

    @ViewBuilder
    private func customRangeView(days: ClosedRange<Date>, bills: [LedgerTransaction],
                                 summary: BillSummaryIndex) -> some View {
        let calendar = beijingCalendar
        let totals = summary.totals(for: bills)
        let rangeText = "\(LedgerFormat.date(days.lowerBound)) 至 \(LedgerFormat.date(days.upperBound))"
        let headerTitle = BillFilterDatePreset.matching(days, asOf: model.now, calendar: calendar)
            .map { "\($0.rawValue) · \(rangeText)" } ?? rangeText

        summaryCardSection(
            expense: totals.expense,
            income: totals.income,
            count: bills.count,
            filtered: true,
            footer: "收支小计按报表口径，只汇总已生效账单。"
        ) {
            Button {
                showFilters = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    Text(headerTitle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .opacity(0.8)
                }
                .font(.headline)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tint(.white)
            .accessibilityIdentifier("bills.customRange.title")
        }

        if bills.isEmpty {
            Text("没有符合条件的账单")
                .foregroundStyle(LedgerColor.secondary)
        } else if model.billSort == .amount {
            Section {
                ForEach(sortedByAmount(bills)) { transaction in row(transaction, metadataStyle: .fullDate) }
            } header: {
                BillListHeader(title: headerTitle, sort: $model.billSort)
            }
        } else {
            let spanDays = calendar.dateComponents([.day], from: days.lowerBound, to: days.upperBound).day ?? 0
            let byMonth = spanDays > 62
            let sameYear = calendar.isDate(days.lowerBound, equalTo: days.upperBound, toGranularity: .year)
            let pattern = byMonth ? "yyyy年M月" : (sameYear ? "M月d日" : "yyyy年M月d日")
            billGroups(bills, by: byMonth ? .month : .day, pattern: pattern, summary: summary)
        }
    }

    private func summaryCardSection<Top: View>(
        expense: Cents,
        income: Cents,
        count: Int,
        filtered: Bool,
        footer: String?,
        @ViewBuilder top: () -> Top
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                top()
                LedgerPair {
                    VStack(alignment: .leading, spacing: 4) {
                        Text((filtered ? "筛选" : "本期") + (isCreditCard ? "支出" : "结余")).font(.caption)
                        LedgerSummaryAmount(amount: isCreditCard ? expense : income - expense, prominent: true)
                            .accessibilityIdentifier(isCreditCard ? "bills.summary.支出" : "bills.summary.balance")
                    }
                } trailing: {
                    Text("\(count) 笔")
                        .font(.subheadline.weight(.medium))
                        .accessibilityLabel("\(filtered ? "命中笔数" : "笔数")，\(count)")
                        .accessibilityIdentifier("bills.summary.\(filtered ? "命中笔数" : "笔数")")
                }
                Rectangle().fill(.white.opacity(0.28)).frame(height: 1).accessibilityHidden(true)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                layout {
                    if isCreditCard {
                        stat("结余", amount: income - expense, icon: "equal")
                    } else {
                        stat("支出", amount: expense, icon: "arrow.up.right")
                    }
                    stat("收入", amount: income, icon: "arrow.down.left")
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.bottom, 16).padding(.top, 4)
            .background {
                RoundedRectangle(cornerRadius: 22)
                    .fill(LinearGradient(colors: [Color(red: 0.08, green: 0.19, blue: 0.28),
                                                  Color(red: 0.10, green: 0.31, blue: 0.36)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            if let footer { Text(footer) }
        }
    }

    private func stat(_ label: String, amount: Cents, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: icon).font(.caption)
            LedgerSummaryAmount(amount: amount)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bills.summary.\(label)")
    }

    // MARK: - 跨月搜索与筛选

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searching: Bool { !query.isEmpty }

    private func defaultFilterDays(for selected: DateInterval?) -> ClosedRange<Date> {
        let calendar = beijingCalendar
        let interval = selected ?? period.interval(containing: model.now, calendar: calendar, statementDay: statementDay)
        let today = calendar.startOfDay(for: model.now)
        guard let interval, let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) else { return today...today }
        return interval.start...lastDay
    }

    private var filterDescription: String {
        var parts: [String] = []
        if let days = filter.days {
            parts.append("\(LedgerFormat.date(days.lowerBound)) 至 \(LedgerFormat.date(days.upperBound))")
        }
        if let account = filter.account { parts.append("账户 \(account)") }
        if let category = filter.category {
            let children = filter.subcategories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let path = children.isEmpty ? category.label : "\(category.label) / \(children.joined(separator: "、"))"
            parts.append("分类 \(path)")
        }
        if let kind = filter.kind { parts.append(LedgerFormat.kind(kind)) }
        if let tag = filter.tag { parts.append("#\(tag)") }
        return parts.joined(separator: " · ")
    }

    private func sortedByAmount(_ bills: [LedgerTransaction]) -> [LedgerTransaction] {
        bills.sorted { lhs, rhs in
            let left = max(lhs.amount.magnitude, lhs.paidAmount.magnitude)
            let right = max(rhs.amount.magnitude, rhs.paidAmount.magnitude)
            return (left, lhs.date, lhs.sequence) > (right, rhs.date, rhs.sequence)
        }
    }

    private func matchingBills(in bills: [LedgerTransaction]) -> [LedgerTransaction] {
        let filtered = filter.matching(bills, calendar: beijingCalendar)
        let query = self.query
        guard !query.isEmpty else { return filtered }
        return filtered.filter { transaction in
            transaction.note.localizedCaseInsensitiveContains(query)
                || (transaction.category?.localizedCaseInsensitiveContains(query) ?? false)
                || (transaction.subcategory?.localizedCaseInsensitiveContains(query) ?? false)
                || (transaction.account?.localizedCaseInsensitiveContains(query) ?? false)
                || (transaction.toAccount?.localizedCaseInsensitiveContains(query) ?? false)
                || transaction.matchesBillAmount(query)
                || transaction.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var filterControls: some View {
        let chips = BillFilterSummary.chips(for: filter, asOf: model.now, calendar: beijingCalendar)
        return Section {
            Group {
                if typeSize.isAccessibilitySize {
                    LedgerFlowLayout(spacing: 8) {
                        filterBarContent(chips: chips)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterBarContent(chips: chips)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func filterBarContent(chips: [BillFilterChip]) -> some View {
        let minHeight: CGFloat = typeSize.isAccessibilitySize ? 44 : 32
        Button { showFilters = true } label: {
            Label("筛选", systemImage: "line.3.horizontal.decrease.circle.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: minHeight)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                .foregroundStyle(LedgerColor.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("已应用筛选，\(filterDescription)")
        .accessibilityIdentifier("bills.filter.active")

        ForEach(chips) { chip in
            HStack(spacing: 4) {
                Button {
                    showFilters = true
                } label: {
                    Text(chip.title)
                        .font(.caption.weight(.medium))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bills.filter.chip.\(chip.field.rawValue)")

                Button {
                    filter = BillFilterSummary.removing(chip.field, from: filter)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(LedgerColor.secondary)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除\(chip.title)")
                .accessibilityIdentifier("bills.filter.remove.\(chip.field.rawValue)")
            }
            .frame(minHeight: minHeight)
            .background(LedgerColor.accent.opacity(0.12), in: Capsule())
            .foregroundStyle(LedgerColor.accent)
        }

        Button {
            filter = BillFilter()
        } label: {
            Text("清除")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: minHeight)
                .foregroundStyle(LedgerColor.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除筛选")
        .accessibilityIdentifier("bills.filter.clear")
    }

    // MARK: - 行

    @ViewBuilder
    private func row(_ transaction: LedgerTransaction, metadataStyle: TransactionRow.MetadataStyle) -> some View {
        Button {
            if let destination = LinkedBillDestination(transaction) {
                linkedDetail = destination
            } else if isEditable(transaction) {
                editing = transaction
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    TransactionIconBadge(transaction: transaction)
                }
                VStack(alignment: .leading, spacing: 4) {
                    TransactionRow(transaction: transaction, metadataStyle: metadataStyle, now: model.now)
                    if let statementDay, let postingDate = transaction.cardPostingDate,
                       let cycle = CreditCardStatement.billingPeriod(containing: postingDate, dayOfMonth: statementDay,
                                                                   calendar: beijingCalendar),
                       let end = beijingCalendar.date(byAdding: .day, value: -1, to: cycle.end) {
                        Text("计入 " + LedgerFormat.date(end) + " 账单")
                            .font(.caption).foregroundStyle(LedgerColor.accent)
                    }
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier((accountName == nil ? "bills.bill." : "account.bill.") + transaction.id)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if accountName == nil && !transaction.awaitsInstallmentPayment && TransactionEntryPolicy.canRepeat(transaction.kind) {
                Button {
                    repeatingFrom = transaction
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
                .tint(LedgerColor.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let accountName, let statementDay, postingIDs.contains(transaction.id) {
                Button {
                    posting = PostingRequest(account: accountName, day: statementDay, bills: [transaction], single: true)
                } label: {
                    Label("调整归属", systemImage: "calendar.badge.clock")
                }
                .tint(LedgerColor.accent)
                .accessibilityIdentifier("account.posting.single")
            }
            if accountName == nil && transaction.reimbursementClaimID == nil && transaction.loanSourceID == nil
                && transaction.advanceAmount == nil && transaction.advanceSourceID == nil
                && transaction.pendingOrderID == nil
                && !model.loanStatements.contains(where: { $0.id == transaction.id && !$0.recoveries.isEmpty }) {
                Button(role: .destructive) {
                    pendingDelete = transaction
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
            if accountName == nil && !TransactionEntryPolicy.eligibleRefunds([transaction], accounts: model.accountStates, asOf: model.now).isEmpty {
                Button {
                    refundingFrom = transaction
                } label: {
                    Label("退款", systemImage: "arrow.uturn.left")
                }
                .tint(.orange)
            }
        }
    }

    private var beijingCalendar: Calendar {
        var calendar = LedgerFormat.calendar
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// M5 起全部类型都可编辑。
    private func isEditable(_ transaction: LedgerTransaction) -> Bool {
        transaction.kind != .reimbursement && transaction.kind != .loanRecovery && transaction.kind != .advanceRecovery
    }

    private func confirmDelete() {
        guard let target = pendingDelete else { return }
        try? EditingService().deleteTransaction(target.id, into: context)
        pendingDelete = nil
        model.reload(context: context)
    }
}

struct LinkedBillDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let destination: LinkedBillDestination

    var body: some View {
        NavigationStack {
            Group {
                switch destination {
                case .advance(let id):
                    AdvanceDetail(model: model, id: id)
                case .loan(let id):
                    LoanDetailView(model: model, id: id)
                case .reimbursement(let id):
                    ReimbursementDetail(model: model, id: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("linkedBill.done")
                }
            }
        }
    }
}

private extension LedgerTransaction {
    /// 只有付款方存在时，转账和还款才有实扣金额。
    var showsPaymentAdjustment: Bool {
        fee != 0 && kind.supportsPaymentAdjustment && (!kind.isTransferLike || account != nil)
    }

    func matchesBillAmount(_ query: String) -> Bool {
        func matches(_ value: Cents) -> Bool {
            Money.format(value).contains(query) || LedgerFormat.money(value).contains(query)
        }
        return matches(amount) || (showsPaymentAdjustment && matches(paidAmount))
    }
}

struct TransactionRow: View {
    @Environment(\.advanceBalances) private var balances
    enum MetadataStyle {
        case dayGroup, dated, fullDate

        var datePattern: String? {
            switch self {
            case .dayGroup: nil
            case .dated: "M月d日"
            case .fullDate: "yyyy年M月d日"
            }
        }
    }

    let transaction: LedgerTransaction
    var metadataStyle: MetadataStyle = .dated
    var now: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LedgerPair {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body)
                    if !transaction.note.isEmpty, let categoryPath {
                        Text(categoryPath)
                            .font(.caption)
                            .foregroundStyle(LedgerColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } trailing: {
                Text(amountText).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(amountColor)
            }
            if transaction.isPending(asOf: now) || transaction.reimbursable || transaction.refundedAmount != nil
                || transaction.excludedFromStats || transaction.kind == .loanRecovery || transaction.kind == .advanceRecovery
                || transaction.advanceAmount != nil || transaction.pendingOrderID != nil || transaction.showsPaymentAdjustment {
                LedgerFlowLayout(spacing: 6) {
                    if transaction.showsPaymentAdjustment {
                        let transfer = transaction.kind.isTransferLike
                        let secondaryAmount = transfer ? transaction.paidAmount : transaction.amount
                        Text((transfer ? "实扣 ¥" : "原金额 ¥") + LedgerFormat.money(secondaryAmount))
                            .font(.caption).monospacedDigit().foregroundStyle(LedgerColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        let discount = transaction.fee < 0
                        let adjustment = LedgerFormat.money(magnitude: transaction.fee.magnitude)
                        badge((discount ? "优惠 ¥" : "手续费 ¥") + adjustment, discount ? LedgerColor.income : LedgerColor.warning)
                            .monospacedDigit()
                    }
                    if transaction.isPending(asOf: now) { badge(transaction.kind == .repayment ? "待还" : "待生效", LedgerColor.warning) }
                    if transaction.pendingOrderID != nil { badge("待付订单", LedgerColor.warning) }
                    if transaction.advanceAmount != nil {
                        badge("自付 " + LedgerFormat.money(transaction.netExpense), LedgerColor.secondary)
                        if let due = balances[transaction.id] {
                            if due > 0 { badge("待收 " + LedgerFormat.money(due), LedgerColor.accent) }
                            else { badge(transaction.advanceWaived == nil ? "已收齐" : "已结清", LedgerColor.income) }
                        }
                    }
                    if transaction.kind == .advanceRecovery { badge("垫付收回", LedgerColor.accent) }
                    if transaction.reimbursable { badge("报销", LedgerColor.accent) }
                    if let refunded = transaction.refundedAmount { badge("已退 \(LedgerFormat.money(refunded))", LedgerColor.warning) }
                    if transaction.excludedFromStats { badge("不计收支", Color.primary) }
                    if transaction.kind == .loanRecovery && transaction.note != "本金收回" {
                        badge("本金收回", LedgerColor.accent)
                    }
                }
            }
            let details = metadata
            if !details.isEmpty {
                Text(details)
                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("transaction.metadata")
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var metadata: String {
        var pieces = metadataStyle.datePattern.map { [LedgerFormat.date(transaction.date, pattern: $0)] } ?? []
        if let account = transaction.account { pieces.append(account) }
        if let to = transaction.toAccount { pieces.append("→ " + to) }
        if metadataStyle != .dayGroup { pieces += transaction.tags.map { "#" + $0 } }
        return pieces.joined(separator: " · ")
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var categoryPath: String? {
        guard let subcategory = transaction.subcategory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !subcategory.isEmpty else { return nil }
        let category = transaction.category?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let category, !category.isEmpty, category != subcategory else { return subcategory }
        return "\(category) › \(subcategory)"
    }

    private var title: String {
        if !transaction.note.isEmpty { return transaction.note }
        return categoryPath ?? transaction.category ?? LedgerFormat.kind(transaction.kind)
    }

    private var amountText: String {
        switch transaction.kind {
        case .income, .refund, .reimbursement, .loanRecovery, .advanceRecovery: return "+\(LedgerFormat.money(transaction.amount))"
        case .expense, .lend: return LedgerFormat.outflow(transaction.paidAmount)
        case .adjustment where transaction.toAccount == nil && transaction.account != nil:
            return LedgerFormat.outflow(transaction.paidAmount)
        case .adjustment where transaction.account == nil && transaction.toAccount != nil:
            return "+\(LedgerFormat.money(transaction.amount))"
        default: return LedgerFormat.money(transaction.amount)
        }
    }

    private var amountColor: Color {
        switch transaction.kind {
        case .income, .refund, .reimbursement, .loanRecovery, .advanceRecovery: LedgerColor.income
        case .transfer, .repayment, .openingBalance, .adjustment, .borrow: LedgerColor.secondary
        case .expense, .lend: .primary
        }
    }
}

private struct ExpenseBatch: Identifiable {
    let id = UUID()
    let bills: [LedgerTransaction]
}

private struct ExpenseBatchEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.categoryIcons) private var icons
    let bills: [LedgerTransaction]
    let onSaved: (Int) -> Void
    @State private var selected: Set<String> = []
    @State private var category: String?
    @State private var child: String?
    @State private var confirming = false
    @State private var error: String?
    @Query(filter: #Predicate<LedgerStore.Category> { $0.flow == "expense" },
           sort: \LedgerStore.Category.sortOrder) private var categories: [LedgerStore.Category]

    var body: some View {
        NavigationStack {
            List {
                if bills.isEmpty {
                    ContentUnavailableView("当前列表没有支出", systemImage: "tray")
                } else {
                    Section("改为") {
                        Picker("分类", selection: $category) {
                            Text("请选择").tag(String?.none)
                            ForEach(categories, id: \.name) { item in
                                Label(item.name, systemImage: TransactionCategorySymbol.icon(for: item.name)).tag(Optional(item.name))
                            }
                        }
                        .ledgerPickerStyle()
                        .onChange(of: category) { child = nil }
                        .accessibilityIdentifier("batch.parent")
                        if let category, let item = categories.first(where: { $0.name == category }), !item.subcategories.isEmpty {
                            Picker("子分类", selection: $child) {
                                Text("仅\(category)").tag(String?.none)
                                ForEach(item.subcategories.sorted { $0.sortOrder < $1.sortOrder }, id: \.name) { sub in
                                    Label(sub.name, systemImage: icons.symbol(flow: .expense, parent: category, child: sub.name))
                                        .tag(Optional(sub.name))
                                }
                            }
                            .ledgerPickerStyle()
                            .accessibilityIdentifier("batch.child")
                        }
                    }
                    Section {
                        ForEach(bills) { bill in
                            Button {
                                if !selected.insert(bill.id).inserted { selected.remove(bill.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(bill.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(LedgerColor.accent)
                                    TransactionRow(transaction: bill, metadataStyle: .fullDate)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected.contains(bill.id) ? .isSelected : [])
                            .accessibilityIdentifier("batch.bill.\(bill.id)")
                        }
                    } header: {
                        HStack {
                            Text("已选 \(selected.count) / \(bills.count) 笔")
                            Spacer()
                            Button(selected.count == bills.count ? "取消全选" : "全选") {
                                selected = selected.count == bills.count ? [] : Set(bills.map(\.id))
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
            .navigationTitle("批量改分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { confirming = true }
                        .disabled(category == nil || selected.isEmpty)
                }
            }
            .alert("修改 \(selected.count) 笔支出的分类？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认修改") { save() }
            } message: { Text([category, child].compactMap { $0 }.joined(separator: " › ")) }
            .alert("修改失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func save() {
        guard let category else { return }
        do {
            try EditingService().categorizeExpenses(selected, category: category, subcategory: child, into: context)
            onSaved(selected.count)
            dismiss()
        } catch {
            context.rollback()
            self.error = error.localizedDescription
        }
    }
}

private struct PostingRequest: Identifiable {
    let id = UUID()
    let account: String
    let day: Int
    let bills: [LedgerTransaction]
    let single: Bool
}

/// 单笔和批量共用同一套预览与校验。列表始终显示原消费日期。
private struct CardPostingSheet: View {
    enum Mode: String, CaseIterable {
        case next = "计入下期", posted = "指定日期", automatic = "恢复自动"
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let request: PostingRequest
    @State private var selected: Set<String>
    @State private var mode: Mode
    @State private var postedDay: Date
    @State private var confirming = false
    @State private var error: String?
    @State private var saved = false

    init(model: AppModel, request: PostingRequest) {
        self.model = model
        self.request = request
        let single = request.single ? request.bills.first : nil
        _selected = State(initialValue: Set([single?.id].compactMap { $0 }))
        _mode = State(initialValue: single?.cardPostingDate == nil ? .next : .automatic)
        _postedDay = State(initialValue: single?.cardPostingDate ?? model.now)
    }

    private var target: CardPostingService.Target {
        switch mode {
        case .next: .next
        case .posted: .posted(postedDay)
        case .automatic: .automatic
        }
    }

    private var calendar: Calendar { LedgerFormat.calendar }

    private func cycle(_ date: Date) -> String {
        guard let span = CreditCardStatement.billingPeriod(containing: date, dayOfMonth: request.day, calendar: calendar),
              let closing = calendar.date(byAdding: .day, value: -1, to: span.end) else { return "—" }
        return LedgerFormat.date(closing, pattern: "yyyy.M.d")
    }

    private func destination(_ bill: LedgerTransaction) throws -> Date? {
        try target.postingDate(for: bill, dayOfMonth: request.day, calendar: calendar)
    }

    private func caption(_ bill: LedgerTransaction) -> String {
        let from = cycle(bill.cardPeriodDate)
        guard selected.contains(bill.id) else {
            return "\(from) 账单" + (bill.cardPostingDate == nil ? "" : " · 已调整")
        }
        do {
            let result = try destination(bill)
            if result == bill.cardPostingDate { return "\(from) 账单 · 无变化" }
            return "\(from) → \(cycle(result ?? max(bill.date, bill.effectiveDate))) 账单"
        } catch { return error.localizedDescription }
    }

    private var instruction: String {
        switch mode {
        case .next: "按每笔交易原归属顺延一期，重复操作不会再次顺延。"
        case .posted: "按银行实际入账日确定归属，不能早于所选交易。"
        case .automatic: "清除手动归属，按原交易日期和生效日期计算。"
        }
    }

    var body: some View {
        let chosen = request.bills.filter { selected.contains($0.id) }
        let changes = chosen.filter { bill in
            do { return try destination(bill) != bill.cardPostingDate }
            catch { return false }
        }
        let valid = !changes.isEmpty && chosen.allSatisfy { bill in
            do { _ = try destination(bill); return true } catch { return false }
        }
        let delta = changes.reduce(0) { $0 + ($1.kind == .refund ? -$1.amount : $1.paidAmount) }
        return NavigationStack {
            List {
                Section {
                    Picker("归属方式", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .ledgerSegmentedStyle()
                    .accessibilityIdentifier("posting.mode")
                    if mode == .posted {
                        LedgerDatePicker(title: "银行入账日", selection: $postedDay)
                    }
                    LedgerValueRow(title: "已选 \(chosen.count) 笔", value: "变更净额 ¥" + LedgerFormat.money(delta))
                        .accessibilityIdentifier("posting.total")
                } footer: {
                    Text(instruction + "只调整信用卡账单归属，消费日期、月度收支和账户余额不变。")
                }
                if request.bills.isEmpty {
                    ContentUnavailableView("暂无可调整的交易", systemImage: "calendar",
                                           description: Text("仅支持已生效的普通支出和退款。分期请到分期管理调整。"))
                } else {
                    Section {
                        ForEach(request.bills) { bill in
                            if request.single {
                                billLabel(bill)
                            } else {
                                Button {
                                    if !selected.insert(bill.id).inserted { selected.remove(bill.id) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: selected.contains(bill.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(LedgerColor.accent)
                                            .accessibilityHidden(true)
                                        billLabel(bill)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected.contains(bill.id) ? .isSelected : [])
                                .accessibilityIdentifier("posting.bill." + bill.id)
                            }
                        }
                    } header: {
                        Text(request.single ? "交易明细" : "本卡全部消费与退款 · 可多选")
                    }
                }
            }
            .navigationTitle("调整账单归属")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { confirming = true }
                        .disabled(!valid || saved)
                        .accessibilityIdentifier("posting.apply")
                }
            }
            .alert("调整 \(changes.count) 笔账单的归属？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认调整") { save() }
            } message: {
                Text("\(request.account) · \(mode.rawValue)\n变更净额 ¥\(LedgerFormat.money(delta))。如有相关退款，请确认也选中了需要调整的退款记录。")
            }
            .alert("调整失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func billLabel(_ bill: LedgerTransaction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TransactionRow(transaction: bill, metadataStyle: .fullDate, now: model.now)
            Text(caption(bill))
                .font(.caption).foregroundStyle(selected.contains(bill.id) ? LedgerColor.accent : LedgerColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        guard !saved else { return }
        do {
            guard model.accountStates.first(where: { $0.name == request.account })?.creditStatementDay == request.day
            else { throw CardPostingService.Problem.invalidCard }
            try CardPostingService().apply(selected, account: request.account, target: target,
                                           asOf: LedgerClock.now, in: context)
            saved = true
            model.reload(context: context)
            dismiss()
            model.showToast("账单归属已更新")
        } catch { self.error = error.localizedDescription }
    }
}
