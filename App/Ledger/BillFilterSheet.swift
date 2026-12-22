import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

struct BillFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: BillFilter
    @State private var includesDates: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var showMoreKinds: Bool
    @State private var showAllTags = false
    private let defaultDays: ClosedRange<Date>
    private let transactions: [LedgerTransaction]
    private let fixedAccount: String?
    private let accountOptions: BillFilterAccountOptions
    private let repaymentBanks: [String: AccountBank]
    private let now: Date
    private let categories: BillCategoryOptions
    private let tags: [String]
    private let onApply: (BillFilter) -> Void

    init(filter: BillFilter, defaultDays: ClosedRange<Date>, transactions: [LedgerTransaction],
         accountStates: [AccountState], repaymentBanks: [String: AccountBank] = [:],
         now: Date = LedgerClock.now, fixedAccount: String? = nil, onApply: @escaping (BillFilter) -> Void) {
        _draft = State(initialValue: filter)
        _includesDates = State(initialValue: filter.days != nil)
        _start = State(initialValue: filter.days?.lowerBound ?? defaultDays.lowerBound)
        _end = State(initialValue: filter.days?.upperBound ?? defaultDays.upperBound)
        _showMoreKinds = State(initialValue: filter.kind.map(BillFilterKindGroup.secondary.contains) ?? false)
        self.defaultDays = defaultDays
        self.transactions = transactions
        self.fixedAccount = fixedAccount
        self.accountOptions = BillFilterAccountOptions(accountStates: accountStates, transactions: transactions, selected: filter.account)
        self.repaymentBanks = repaymentBanks
        self.now = now
        self.categories = BillCategoryOptions(bills: transactions, selection: filter)
        self.tags = Set(transactions.flatMap(\.tags) + [filter.tag].compactMap { $0 })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.onApply = onApply
    }

    private var calendar: Calendar { LedgerFormat.calendar }
    private var firstDay: Date { calendar.startOfDay(for: start) }
    private var lastDay: Date { calendar.startOfDay(for: end) }
    private var valid: Bool { !includesDates || firstDay <= lastDay }
    private var effectiveDraft: BillFilter {
        var next = draft
        next.days = (includesDates && valid) ? (firstDay...lastDay) : nil
        return next
    }
    private var matchedCount: Int {
        effectiveDraft.matching(transactions, calendar: calendar).count
    }

    private var visibleTags: [String] {
        guard !showAllTags, tags.count > 12 else { return tags }
        var slice = Array(tags.prefix(12))
        if let selected = draft.tag, !slice.contains(selected) {
            slice[slice.count - 1] = selected
        }
        return slice
    }

    private var matchCountLabel: some View {
        Group {
            if !effectiveDraft.isActive {
                Text("共 \(transactions.count) 笔账单")
                    .foregroundStyle(LedgerColor.secondary)
            } else if matchedCount == 0 {
                Text("当前条件无匹配账单")
                    .foregroundStyle(LedgerColor.expense)
            } else {
                Text("命中 \(matchedCount) 笔账单")
                    .foregroundStyle(.primary)
            }
        }
        .font(.subheadline.weight(.medium))
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.snappy(duration: 0.2), value: matchedCount)
        .accessibilityIdentifier("bills.filter.matchCount")
    }

    private var accountLabel: some View {
        LedgerPair {
            Text("账户")
        } trailing: {
            if let account = draft.account {
                let bank = accountOptions.state(for: account).flatMap {
                    AccountBank.resolved(for: $0, repaymentBanks: repaymentBanks)
                }
                HStack(spacing: 6) {
                    AccountBadge(name: account, bank: bank, size: 22)
                    Text(account).foregroundStyle(LedgerColor.accent)
                }
            } else {
                Text("全部账户").foregroundStyle(LedgerColor.secondary)
            }
        }
        .frame(minHeight: 44)
    }

    private var categoryLabel: some View {
        LedgerPair {
            Text("分类")
        } trailing: {
            VStack(alignment: .trailing, spacing: 4) {
                if let category = draft.category {
                    Label(category.label, systemImage: categories.item(for: category)?.icon ?? "minus.circle")
                        .foregroundStyle(LedgerColor.accent)
                } else {
                    Text("全部分类").foregroundStyle(LedgerColor.secondary)
                }
                if let item = categories.item(for: draft.category), !item.children.isEmpty {
                    let selected = item.children.filter(draft.subcategories.contains)
                    Text(selected.isEmpty ? "全部子分类" : selected.joined(separator: "、"))
                        .font(.subheadline).foregroundStyle(LedgerColor.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minHeight: 44)
    }

    var body: some View {
        let activePreset = includesDates && valid ? BillFilterDatePreset.matching(firstDay...lastDay, asOf: now, calendar: calendar) : nil
        NavigationStack {
            Form {
                if typeSize.isAccessibilitySize {
                    Section { matchCountLabel }
                }

                Section {
                    LedgerFlowLayout(spacing: 8) {
                        BillFilterChipButton(title: "不限", selected: !includesDates) {
                            includesDates = false
                        }
                        .accessibilityIdentifier("bills.filter.datePreset.none")
                        ForEach(BillFilterDatePreset.allCases) { preset in
                            BillFilterChipButton(title: preset.rawValue, selected: activePreset == preset) {
                                let range = preset.range(asOf: now, calendar: calendar)
                                includesDates = true
                                start = range.lowerBound
                                end = range.upperBound
                            }
                            .accessibilityIdentifier("bills.filter.datePreset.\(preset.rawValue)")
                        }
                    }
                    .padding(.vertical, 2)
                    Toggle("指定日期范围", isOn: $includesDates)
                        .accessibilityIdentifier("bills.filter.dates")
                    if includesDates {
                        LedgerDatePicker(title: "开始日期", selection: $start)
                        LedgerDatePicker(title: "结束日期", selection: $end)
                        if !valid {
                            Text("结束日期应在开始日期当天或之后。")
                                .foregroundStyle(LedgerColor.expense)
                        }
                    }
                } header: {
                    Text("日期")
                } footer: {
                    Text(includesDates ? "按北京时间筛选，包含开始和结束当天，结果页将直接显示完整区间。" : "筛选后可继续切换账单周期。")
                }

                Section("条件") {
                    if let fixedAccount {
                        LedgerValueRow(title: "当前账户", value: fixedAccount)
                            .accessibilityIdentifier("account.filter.fixed")
                    } else {
                        NavigationLink {
                            BillAccountSelection(options: accountOptions, repaymentBanks: repaymentBanks, selected: $draft.account)
                        } label: {
                            accountLabel
                        }
                        .accessibilityIdentifier("bills.filter.account")
                    }
                    NavigationLink {
                        BillCategorySelection(options: categories, draft: $draft)
                    } label: {
                        categoryLabel
                    }
                    .accessibilityIdentifier("bills.filter.category")
                }

                Section("类型") {
                    LedgerFlowLayout(spacing: 8) {
                        BillFilterChipButton(title: "全部", selected: draft.kind == nil) {
                            draft.kind = nil
                        }
                        .accessibilityIdentifier("bills.filter.kind.all")
                        ForEach(BillFilterKindGroup.primary, id: \.self) { kind in
                            BillFilterChipButton(title: LedgerFormat.kind(kind), selected: draft.kind == kind) {
                                draft.kind = (draft.kind == kind) ? nil : kind
                            }
                            .accessibilityIdentifier("bills.filter.kind.option.\(LedgerFormat.kind(kind))")
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showMoreKinds.toggle() }
                    } label: {
                        LedgerPair {
                            Text("更多类型")
                                .foregroundStyle(Color.primary)
                        } trailing: {
                            HStack(spacing: 6) {
                                if !showMoreKinds, let kind = draft.kind, BillFilterKindGroup.secondary.contains(kind) {
                                    Text(LedgerFormat.kind(kind)).foregroundStyle(LedgerColor.accent)
                                }
                                Image(systemName: showMoreKinds ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LedgerColor.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bills.filter.kind.more")

                    if showMoreKinds {
                        LedgerFlowLayout(spacing: 8) {
                            ForEach(BillFilterKindGroup.secondary, id: \.self) { kind in
                                BillFilterChipButton(title: LedgerFormat.kind(kind), selected: draft.kind == kind) {
                                    draft.kind = (draft.kind == kind) ? nil : kind
                                }
                                .accessibilityIdentifier("bills.filter.kind.option.\(LedgerFormat.kind(kind))")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if !tags.isEmpty {
                    Section("标签") {
                        LedgerFlowLayout(spacing: 8) {
                            BillFilterChipButton(title: "全部标签", selected: draft.tag == nil) {
                                draft.tag = nil
                            }
                            .accessibilityIdentifier("bills.filter.tag.all")
                            ForEach(visibleTags, id: \.self) { tag in
                                BillFilterChipButton(title: "#\(tag)", selected: draft.tag == tag) {
                                    draft.tag = (draft.tag == tag) ? nil : tag
                                }
                                .accessibilityIdentifier("bills.filter.tag.option.\(tag)")
                            }
                        }
                        .padding(.vertical, 2)
                        if tags.count > 12 && !showAllTags {
                            Button("展开全部（\(tags.count)）") {
                                showAllTags = true
                            }
                            .foregroundStyle(LedgerColor.accent)
                        }
                    }
                }

                if typeSize.isAccessibilitySize && (effectiveDraft.isActive || includesDates) {
                    Section {
                        Button("重置条件") { resetDraft() }
                            .accessibilityIdentifier("bills.filter.reset")
                    }
                }
            }
            .onChange(of: start) { _, newStart in
                if calendar.startOfDay(for: newStart) > calendar.startOfDay(for: end) {
                    end = newStart
                }
            }
            .onChange(of: end) { _, newEnd in
                if calendar.startOfDay(for: newEnd) < calendar.startOfDay(for: start) {
                    start = newEnd
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 12) {
                        matchCountLabel
                        Spacer(minLength: 8)
                        if effectiveDraft.isActive || includesDates {
                            Button("重置条件") { resetDraft() }
                                .font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("bills.filter.reset")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(effectiveDraft)
                        dismiss()
                    }
                    .disabled(!valid)
                    .accessibilityIdentifier("bills.filter.apply")
                }
            }
        }
    }

    private func resetDraft() {
        draft = BillFilter()
        includesDates = false
        start = defaultDays.lowerBound
        end = defaultDays.upperBound
    }
}

private struct BillFilterChipButton: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: typeSize.isAccessibilitySize ? 44 : 36)
                .foregroundStyle(selected ? LedgerColor.accent : Color.primary)
                .background(selected ? LedgerColor.accent.opacity(0.14) : Color(.tertiarySystemFill),
                            in: Capsule())
                .overlay {
                    if selected {
                        Capsule().strokeBorder(LedgerColor.accent.opacity(0.35), lineWidth: 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct BillAccountSelection: View {
    @Environment(\.dismiss) private var dismiss
    let options: BillFilterAccountOptions
    let repaymentBanks: [String: AccountBank]
    @Binding var selected: String?
    @ScaledMetric(relativeTo: .body) private var badgeSize = 28.0

    var body: some View {
        List {
            Section {
                Button {
                    selected = nil
                    dismiss()
                } label: {
                    LedgerPair {
                        Text("全部账户")
                            .foregroundStyle(selected == nil ? LedgerColor.accent : Color.primary)
                    } trailing: {
                        if selected == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(LedgerColor.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == nil ? .isSelected : [])
                .accessibilityIdentifier("bills.filter.account.all")
            }

            ForEach(BillFilterAccountOptions.Group.allCases, id: \.self) { group in
                let items = options.items(in: group)
                if !items.isEmpty {
                    Section(group.rawValue) {
                        ForEach(items) { item in
                            let bank = item.state.flatMap { AccountBank.resolved(for: $0, repaymentBanks: repaymentBanks) }
                            let cardType = item.state.flatMap { AccountCardType.inferred(for: $0, bank: bank) }
                            let subtitleParts = [cardType?.rawValue, bank?.name].compactMap { $0 }.filter {
                                !item.name.contains($0)
                            }
                            let isSelected = selected == item.name
                            Button {
                                selected = item.name
                                dismiss()
                            } label: {
                                LedgerPair {
                                    HStack(spacing: 10) {
                                        AccountBadge(name: item.name, bank: bank, size: badgeSize)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .foregroundStyle(isSelected ? LedgerColor.accent : Color.primary)
                                            if !subtitleParts.isEmpty {
                                                Text(subtitleParts.joined(separator: " · "))
                                                    .font(.caption)
                                                    .foregroundStyle(LedgerColor.secondary)
                                            }
                                        }
                                    }
                                } trailing: {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(LedgerColor.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("bills.filter.account.option.\(item.name)")
                        }
                    }
                }
            }
        }
        .navigationTitle("选择账户")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct BillCategorySelection: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.categoryIcons) private var icons
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query(sort: \LedgerStore.Category.sortOrder) private var catalog: [LedgerStore.Category]
    let options: BillCategoryOptions
    @Binding var draft: BillFilter

    private var selectedSummaryText: String {
        guard let category = draft.category else { return "已选：全部分类" }
        let item = options.item(for: category)
        let children = item?.children.filter(draft.subcategories.contains) ?? []
        if children.isEmpty {
            return item?.children.isEmpty == false ? "已选：\(category.label) · 全部子分类" : "已选：\(category.label)"
        }
        return "已选：\(category.label) · \(children.joined(separator: "、"))"
    }

    private var summaryBar: some View {
        HStack(spacing: 12) {
            Text(selectedSummaryText)
                .font(.subheadline)
                .foregroundStyle(draft.category == nil ? LedgerColor.secondary : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if draft.category != nil {
                Button("清空") { select(nil) }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(LedgerColor.accent)
                    .frame(minHeight: typeSize.isAccessibilitySize ? 44 : nil)
                    .accessibilityIdentifier("bills.filter.category.clear")
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if typeSize.isAccessibilitySize {
                        summaryBar
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        scopeButton("全部分类", icon: "square.grid.2x2", category: nil, id: "all")
                        if options.hasUncategorized {
                            scopeButton("无分类", icon: "minus.circle", category: .uncategorized, id: "none")
                        }
                    }
                    ForEach(BillCategoryOptions.Group.allCases, id: \.self) { group in
                        let items = items(in: group)
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(group.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                                TransactionCategoryTiles(minimumWidth: 76) {
                                    ForEach(items) { item in
                                        TransactionCategoryTile(title: item.name, icon: item.icon,
                                                                selected: draft.category == .named(item.name),
                                                                showsCheckmark: true) {
                                            select(.named(item.name))
                                        }
                                        .accessibilityHint(item.children.isEmpty ? "" : "可在下方多选子分类")
                                        .accessibilityIdentifier("bills.filter.category.option.\(item.name)")
                                    }
                                }
                                if let item = options.item(for: draft.category), item.group == group, !item.children.isEmpty {
                                    subcategories(item)
                                        .id(BillFilter.Category.named(item.name))
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .top) {
                if !typeSize.isAccessibilitySize {
                    summaryBar
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.bar)
                        .overlay(alignment: .bottom) { Divider() }
                }
            }
            .onChange(of: draft.category, initial: true) {
                guard let item = options.item(for: draft.category), !item.children.isEmpty else { return }
                proxy.scrollTo(BillFilter.Category.named(item.name))
            }
        }
        .navigationTitle("选择分类")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .accessibilityIdentifier("bills.filter.category.done")
            }
        }
    }

    private func select(_ category: BillFilter.Category?) {
        guard draft.category != category else { return }
        draft.category = category
        draft.subcategories.removeAll()
    }

    private func scopeButton(_ title: String, icon: String, category: BillFilter.Category?, id: String) -> some View {
        let selected = draft.category == category
        return Button { select(category) } label: {
            HStack {
                Label(title, systemImage: icon)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(selected ? LedgerColor.accent : Color.primary)
            .background(selected ? LedgerColor.accent.opacity(0.12) : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("bills.filter.category.\(id)")
    }

    private func flow(for group: BillCategoryOptions.Group) -> CategoryFlow {
        group == .income || (group == .shared && draft.kind == .income) ? .income : .expense
    }

    private func items(in group: BillCategoryOptions.Group) -> [BillCategoryOptions.Item] {
        let order = catalog.filter { $0.flow == flow(for: group).rawValue }.map(\.name)
        return options.items.filter { $0.group == group }.sorted {
            (order.firstIndex(of: $0.name) ?? .max) < (order.firstIndex(of: $1.name) ?? .max)
        }
    }

    private func subcategories(_ item: BillCategoryOptions.Item) -> some View {
        let flow = flow(for: item.group)
        let parent = catalog.first { $0.flow == flow.rawValue && $0.name == item.name }
        let order = (parent?.subcategories ?? []).sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
        let children = item.children.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        return VStack(alignment: .leading, spacing: 10) {
            LedgerPair {
                Text("\(item.name) · 子分类").font(.subheadline.weight(.semibold))
            } trailing: {
                Text(draft.subcategories.isEmpty ? "可多选" : "已选 \(draft.subcategories.count) 项")
                    .font(.caption).foregroundStyle(LedgerColor.secondary)
            }
            TransactionCategoryTiles(minimumWidth: 76) {
                TransactionCategoryTile(title: "全部", icon: "square.grid.2x2", selected: draft.subcategories.isEmpty,
                                        showsCheckmark: true) {
                    draft.subcategories.removeAll()
                }
                .accessibilityLabel("全部子分类")
                .accessibilityIdentifier("bills.filter.subcategory.all")
                ForEach(children, id: \.self) { child in
                    TransactionCategoryTile(title: child, icon: icons.symbol(flow: flow, parent: item.name, child: child),
                                            selected: draft.subcategories.contains(child), showsCheckmark: true) {
                        if !draft.subcategories.insert(child).inserted { draft.subcategories.remove(child) }
                    }
                    .accessibilityIdentifier("bills.filter.subcategory.option.\(child)")
                }
            }
        }
        .padding(12)
        .background(LedgerColor.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
    }
}
