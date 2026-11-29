import LedgerCore
import SwiftUI

extension BillFilter.Category {
    var label: String {
        switch self {
        case .named(let name): name
        case .uncategorized: "无分类"
        }
    }
}

struct BillFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BillFilter
    @State private var includesDates: Bool
    @State private var start: Date
    @State private var end: Date
    private let defaultDays: ClosedRange<Date>
    private let accounts: [String]
    private let categories: [BillFilter.Category]
    private let subcategoriesByCategory: [BillFilter.Category: Set<String>]
    private let tags: [String]
    private let onApply: (BillFilter) -> Void

    init(filter: BillFilter, defaultDays: ClosedRange<Date>, transactions: [LedgerTransaction],
         accountNames: [String], onApply: @escaping (BillFilter) -> Void) {
        _draft = State(initialValue: filter)
        _includesDates = State(initialValue: filter.days != nil)
        _start = State(initialValue: filter.days?.lowerBound ?? defaultDays.lowerBound)
        _end = State(initialValue: filter.days?.upperBound ?? defaultDays.upperBound)
        self.defaultDays = defaultDays

        let referencedAccounts = transactions.flatMap { [$0.account, $0.toAccount].compactMap { $0 } }
        accounts = Set(accountNames + referencedAccounts + [filter.account].compactMap { $0 })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        categories = Set(transactions.map { BillFilter.Category($0.category) } + [filter.category].compactMap { $0 })
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        var children: [BillFilter.Category: Set<String>] = [:]
        for bill in transactions {
            if let category = bill.category, !category.isEmpty, let child = bill.subcategory, !child.isEmpty {
                children[.named(category), default: []].insert(child)
            }
        }
        if let category = filter.category {
            children[category, default: []].formUnion(filter.subcategories)
        }
        subcategoriesByCategory = children
        tags = Set(transactions.flatMap(\.tags) + [filter.tag].compactMap { $0 })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.onApply = onApply
    }

    private var calendar: Calendar { LedgerFormat.calendar }
    private var firstDay: Date { calendar.startOfDay(for: start) }
    private var lastDay: Date { calendar.startOfDay(for: end) }
    private var valid: Bool { !includesDates || firstDay <= lastDay }
    private var categorySelection: Binding<BillFilter.Category?> {
        Binding(get: { draft.category }, set: { category in
            guard draft.category != category else { return }
            draft.category = category
            draft.subcategories.removeAll()
        })
    }
    private var subcategories: [String] {
        guard let category = draft.category else { return [] }
        return (subcategoriesByCategory[category] ?? [])
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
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
                    Text(includesDates ? "按北京时间筛选，包含开始和结束当天。" : "筛选结果可按周、月、年切换。")
                }

                Section("条件") {
                    Picker("账户", selection: $draft.account) {
                        Text("全部账户").tag(nil as String?)
                        ForEach(accounts, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("bills.filter.account")
                    Picker("分类", selection: categorySelection) {
                        Text("全部分类").tag(nil as BillFilter.Category?)
                        ForEach(categories, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("bills.filter.category")
                    if !subcategories.isEmpty {
                        NavigationLink {
                            BillSubcategorySelection(options: subcategories, selection: $draft.subcategories)
                        } label: {
                            LedgerPair {
                                Text("子分类")
                            } trailing: {
                                let selected = subcategories.filter { draft.subcategories.contains($0) }
                                Text(selected.isEmpty ? "全部子分类" : selected.joined(separator: "、"))
                                    .foregroundStyle(LedgerColor.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("bills.filter.subcategory")
                    }
                    Picker("类型", selection: $draft.kind) {
                        Text("全部类型").tag(nil as TransactionKind?)
                        ForEach(TransactionKind.allCases, id: \.self) { Text(LedgerFormat.kind($0)).tag(Optional($0)) }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("bills.filter.kind")
                    Picker("标签", selection: $draft.tag) {
                        Text("全部标签").tag(nil as String?)
                        ForEach(tags, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("bills.filter.tag")
                }

                if draft.isActive || includesDates {
                    Section {
                        Button("重置条件") {
                            draft = BillFilter()
                            includesDates = false
                            start = defaultDays.lowerBound
                            end = defaultDays.upperBound
                        }
                    }
                }
            }
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        if includesDates {
                            guard firstDay <= lastDay else { return }
                            draft.days = firstDay...lastDay
                        } else {
                            draft.days = nil
                        }
                        onApply(draft)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}

private struct BillSubcategorySelection: View {
    @Environment(\.dismiss) private var dismiss
    let options: [String]
    @Binding var selection: Set<String>

    var body: some View {
        List {
            Section {
                ForEach(options, id: \.self) { option in
                    let selected = selection.contains(option)
                    Button {
                        if selected { selection.remove(option) }
                        else { selection.insert(option) }
                    } label: {
                        HStack {
                            Text(option)
                            Spacer()
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? LedgerColor.accent : LedgerColor.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("bills.filter.subcategory.option.\(option)")
                }
            } footer: {
                Text("可选择多项。未勾选时包含该分类下的全部账单。")
            }
        }
        .navigationTitle("子分类")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .accessibilityIdentifier("bills.filter.subcategory.done")
            }
        }
    }
}
