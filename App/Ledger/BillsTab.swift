import LedgerCore
import LedgerStore
import SwiftUI

enum BillSort: CaseIterable {
    case date
    case amount

    var label: String { self == .date ? "按时间" : "按金额" }
}

struct BillListHeader: View {
    let title: String?
    @Binding var sort: BillSort

    var body: some View {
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
    }
}

/// 账单和组合筛选结果均可按周、月或年浏览。
struct BillsTab: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var model: AppModel
    var onImportLibrary: () -> Void = {}
    @State private var searchText = ""
    @State private var filter = BillFilter()
    @State private var showFilters = false
    @State private var period: BillPeriod = .month
    @State private var selectedDate: Date?
    @State private var editing: LedgerTransaction?
    @State private var repeatingFrom: LedgerTransaction?
    @State private var refundingFrom: LedgerTransaction?
    @State private var pendingDelete: LedgerTransaction?
    @State private var showPaymentImport = false

    private enum BillPeriod: String, CaseIterable {
        case week = "周"
        case month = "月"
        case year = "年"

        var component: Calendar.Component {
            switch self {
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }

        func title(for interval: DateInterval, calendar: Calendar) -> String {
            switch self {
            case .week:
                let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
                let endPattern = calendar.isDate(interval.start, equalTo: lastDay, toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
                return "\(LedgerFormat.date(interval.start))–\(LedgerFormat.date(lastDay, pattern: endPattern))"
            case .month:
                return LedgerFormat.date(interval.start, pattern: "yyyy年M月")
            case .year:
                return LedgerFormat.date(interval.start, pattern: "yyyy年")
            }
        }
    }

    var body: some View {
        let bills = model.billTransactions
        let matches = matchingBills(in: bills)
        let periods = availablePeriods(in: filter.isActive && !matches.isEmpty ? matches : bills)
        let interval = selectedPeriod(in: periods)
            ?? (filter.isActive ? beijingCalendar.dateInterval(of: period.component, for: model.now) : nil)
        NavigationStack {
            List {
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
                        billGroups(matches, by: .month, pattern: "yyyy年M月")
                    }
                } else if let interval {
                    Section {
                        Picker("账单周期", selection: periodSelection(interval, bills: matches)) {
                            ForEach(BillPeriod.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .ledgerSegmentedStyle()
                        .accessibilityIdentifier("bills.period")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                    periodView(interval, periods: periods, bills: matches)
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
            .searchable(text: $searchText, prompt: "搜索备注、分类、账户、金额、标签")
            .navigationTitle("账单")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AddTransactionButton(model: model) }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showPaymentImport = true } label: { Image(systemName: "square.and.arrow.down.on.square") }
                        .accessibilityLabel("导入支付账单")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showFilters = true } label: {
                        Label("筛选账单", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityValue(filter.isActive ? "已启用" : "")
                    .accessibilityIdentifier("bills.filter.open")
                }
            }
            .sheet(item: $editing) { transaction in
                TransactionForm(mode: .edit(transaction)) { model.reload(context: context) }
            }
            .sheet(item: $repeatingFrom) { source in
                TransactionForm(mode: .repeatEntry(source)) { model.reload(context: context) }
            }
            .sheet(item: $refundingFrom) { target in
                TransactionForm(mode: .create, presetRefundTarget: target) { model.reload(context: context) }
            }
            .sheet(isPresented: $showPaymentImport, onDismiss: { model.reload(context: context) }) {
                PaymentImportSheet(onImported: { model.reload(context: context) })
            }
            .sheet(isPresented: $showFilters) {
                BillFilterSheet(filter: filter, defaultDays: defaultFilterDays(for: interval), transactions: model.billTransactions,
                                accountNames: model.accountStates.map(\.name)) { filter = $0 }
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
    }

    private func availablePeriods(in bills: [LedgerTransaction]) -> [DateInterval] {
        let calendar = beijingCalendar
        return Set(bills.compactMap { calendar.dateInterval(of: period.component, for: $0.date) })
            .sorted { $0.start > $1.start }
    }

    private func selectedPeriod(in periods: [DateInterval]) -> DateInterval? {
        let calendar = beijingCalendar
        if let selectedDate, let interval = calendar.dateInterval(of: period.component, for: selectedDate),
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
                selectedDate = bills.last { dates.contains($0.date) }?.date
            }
            period = newPeriod
        })
    }

    private func periodSwitcher(_ interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction]) -> some View {
        let index = periods.firstIndex(of: interval)
        let previous = index.flatMap { periods.indices.contains($0 + 1) ? periods[$0 + 1] : nil }
        let next = index.flatMap { $0 > 0 ? periods[$0 - 1] : nil }
        let calendar = beijingCalendar

        return HStack(spacing: 8) {
            Menu {
                ForEach(periods, id: \.start) { interval in
                    Button(period.title(for: interval, calendar: calendar)) { select(interval, from: bills) }
                }
            } label: {
                Text(period.title(for: interval, calendar: calendar))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("bills.period.current")
            Spacer(minLength: 0)

            Button {
                if let previous { select(previous, from: bills) }
            } label: {
                Image(systemName: "chevron.left").ledgerTapTarget()
            }
            .buttonStyle(.borderless)
            .disabled(previous == nil)
            .accessibilityLabel("上一个有账单的周期")
            .accessibilityIdentifier(period == .month ? "bills.previousMonth" : "bills.previousPeriod")

            Button {
                if let next { select(next, from: bills) }
            } label: {
                Image(systemName: "chevron.right").ledgerTapTarget()
            }
            .buttonStyle(.borderless)
            .disabled(next == nil)
            .accessibilityLabel("下一个有账单的周期")
            .accessibilityIdentifier(period == .month ? "bills.nextMonth" : "bills.nextPeriod")
        }
    }

    private func select(_ interval: DateInterval, from bills: [LedgerTransaction]) {
        let dates = interval.start..<interval.end
        selectedDate = dates.contains(model.now) ? model.now : bills.last { dates.contains($0.date) }?.date ?? interval.start
    }

    @ViewBuilder private func periodView(_ interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction]) -> some View {
        let calendar = beijingCalendar
        let dates = interval.start..<interval.end
        let visible = bills.filter { dates.contains($0.date) }
        let ids = Set(visible.map(\.id))
        let effective = model.effectiveTransactions.filter { ids.contains($0.id) }
        let summary = LedgerStats.monthly(effective, calendar: calendar)
        summarySection(interval: interval, periods: periods, bills: bills, expense: summary.reduce(0) { $0 + $1.expense },
                       income: summary.reduce(0) { $0 + $1.income }, count: visible.count, filtered: filter.isActive)
        if visible.isEmpty && filter.isActive {
            ContentUnavailableView("没有符合条件的账单", systemImage: "line.3.horizontal.decrease.circle")
        } else if model.billSort == .amount {
            Section {
                ForEach(sortedByAmount(visible)) { transaction in row(transaction, metadataStyle: .fullDate) }
            } header: {
                BillListHeader(title: period.title(for: interval, calendar: calendar), sort: $model.billSort)
            }
        } else {
            billGroups(visible, by: period == .year ? .month : .day,
                       pattern: period == .year ? "M月" : "M月d日")
        }
    }

    private func billGroups(_ bills: [LedgerTransaction], by component: Calendar.Component, pattern: String) -> some View {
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
                if day == days.first {
                    BillListHeader(title: title, sort: $model.billSort)
                } else {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                }
            }
        }
    }

    private func summarySection(interval: DateInterval, periods: [DateInterval], bills: [LedgerTransaction],
                                expense: Cents, income: Cents, count: Int, filtered: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                periodSwitcher(interval, periods: periods, bills: bills)
                    .tint(.white)
                LedgerPair {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(filtered ? "筛选结余" : "本期结余").font(.caption)
                        LedgerSummaryAmount(amount: income - expense, prominent: true)
                            .accessibilityIdentifier("bills.summary.balance")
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
                    stat("支出", amount: expense, icon: "arrow.up.right")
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
            if filtered { Text("收支小计按报表口径，只汇总已生效账单。") }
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
        let interval = selected ?? calendar.dateInterval(of: period.component, for: model.now)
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
                || Money.format(transaction.amount).contains(query)
                || LedgerFormat.money(transaction.amount).contains(query)
                || transaction.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var filterControls: some View {
        Section {
            Button { showFilters = true } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label("已应用筛选", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(.headline)
                    Text(filterDescription)
                        .font(.subheadline)
                        .foregroundStyle(LedgerColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("bills.filter.active")
            Button("清除筛选") { filter = BillFilter() }
                .accessibilityIdentifier("bills.filter.clear")
        }
    }

    // MARK: - 行

    @ViewBuilder
    private func row(_ transaction: LedgerTransaction, metadataStyle: TransactionRow.MetadataStyle) -> some View {
        Button {
            if isEditable(transaction) { editing = transaction }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: rowIcon(transaction))
                        .font(.body.weight(.medium))
                        .foregroundStyle(transaction.kind == .income ? LedgerColor.income : LedgerColor.accent)
                        .frame(width: 36, height: 36)
                        .background((transaction.kind == .income ? LedgerColor.income : LedgerColor.accent).opacity(0.09),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                }
                TransactionRow(transaction: transaction, metadataStyle: metadataStyle, now: model.now)
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("bills.bill.\(transaction.id)")
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if !transaction.awaitsInstallmentPayment && TransactionEntryPolicy.canRepeat(transaction.kind) {
                Button {
                    repeatingFrom = transaction
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
                .tint(LedgerColor.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if transaction.reimbursementClaimID == nil && transaction.loanSourceID == nil
                && !model.loanStatements.contains(where: { $0.id == transaction.id && !$0.recoveries.isEmpty }) {
                Button(role: .destructive) {
                    pendingDelete = transaction
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
            if !TransactionEntryPolicy.eligibleRefunds([transaction], accounts: model.accountStates, asOf: model.now).isEmpty {
                Button {
                    refundingFrom = transaction
                } label: {
                    Label("退款", systemImage: "arrow.uturn.left")
                }
                .tint(.orange)
            }
        }
    }

    private func rowIcon(_ bill: LedgerTransaction) -> String {
        switch bill.kind {
        case .expense: TransactionCategorySymbol.icon(for: bill.category ?? "")
        case .income: "arrow.down.left"
        case .transfer: "arrow.left.arrow.right"
        case .repayment: "creditcard"
        case .refund: "arrow.uturn.backward"
        case .lend: "arrow.up.right"
        case .borrow, .loanRecovery: "arrow.down.to.line"
        case .adjustment, .openingBalance: "wallet.bifold"
        case .reimbursement: "doc.text"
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
        transaction.kind != .reimbursement && transaction.kind != .loanRecovery
    }

    private func confirmDelete() {
        guard let target = pendingDelete else { return }
        try? EditingService().deleteTransaction(target.id, into: context)
        pendingDelete = nil
        model.reload(context: context)
    }
}

struct TransactionRow: View {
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
                Text(title).font(.body)
            } trailing: {
                Text(amountText).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(transaction.kind == .income ? LedgerColor.income : Color.primary)
            }
            if transaction.isPending(asOf: now) || transaction.reimbursable || transaction.refundedAmount != nil
                || transaction.excludedFromStats || transaction.kind == .loanRecovery {
                LedgerFlowLayout(spacing: 6) {
                    if transaction.isPending(asOf: now) { badge(transaction.kind == .repayment ? "待还" : "待生效", LedgerColor.warning) }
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

    private var title: String {
        if !transaction.note.isEmpty { return transaction.note }
        if let category = transaction.category { return category }
        return LedgerFormat.kind(transaction.kind)
    }

    private var amountText: String {
        switch transaction.kind {
        case .income, .refund, .reimbursement, .loanRecovery: return "+\(LedgerFormat.money(transaction.amount))"
        case .expense, .lend: return LedgerFormat.outflow(transaction.paidAmount)
        case .adjustment where transaction.toAccount == nil && transaction.account != nil:
            return LedgerFormat.outflow(transaction.paidAmount)
        case .adjustment where transaction.account == nil && transaction.toAccount != nil:
            return "+\(LedgerFormat.money(transaction.amount))"
        default: return LedgerFormat.money(transaction.amount)
        }
    }
}
