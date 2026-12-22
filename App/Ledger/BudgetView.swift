import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 预算页：总预算 + 分类预算的设置和当月用量。设一次每月沿用。
struct BudgetView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    var isVisible = true
    @State private var statuses: [BudgetService.Status] = []
    @State private var editor: BudgetEditorTarget?
    @State private var errorMessage: String?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private var currentYearMonth: (year: Int, month: Int) {
        let components = calendar.dateComponents([.year, .month], from: model.now)
        return (components.year ?? 2026, components.month ?? 1)
    }

    private var monthPace: Double? {
        let info = currentYearMonth
        return LedgerMonthProgress.fraction(year: info.year, month: info.month, asOf: model.now, calendar: calendar)
    }

    var body: some View {
        List {
            Section {
                if let total = statuses.first(where: \.isTotal) {
                    statusRow(total)
                } else {
                    Button { editor = .total } label: {
                        Label("设置总预算…", systemImage: "plus.circle")
                    }
                }
            } header: {
                Text("总预算 · \(LedgerFormat.month(year: currentYearMonth.year, month: currentYearMonth.month))")
            } footer: {
                if let pace = monthPace {
                    Text("本月已过 \(Int((pace * 100).rounded()))%，进度条竖线表示当前时间进度。")
                        .foregroundStyle(LedgerColor.secondary)
                }
            }
            let categoryStatuses = statuses.filter { !$0.isTotal }
            Section("分类预算") {
                ForEach(categoryStatuses) { status in
                    statusRow(status)
                }
                Button { editor = .newCategory } label: {
                    Label("添加分类预算…", systemImage: "plus.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .onAppear(perform: reload)
        .onChange(of: isVisible) { _, visible in
            if visible { reload() }
        }
        .onChange(of: model.now) { _, _ in
            if isVisible { reload() }
        }
        .sheet(item: $editor, onDismiss: reload) { target in
            BudgetEditor(target: target, categoryNames: expenseCategoryNames,
                         initialAmount: statuses.first { $0.category == target.category }?.budget)
        }
        .alert("预算操作失败", isPresented: .init(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func statusRow(_ status: BudgetService.Status) -> some View {
        let spent = LedgerFormat.money(status.spent)
        let amount = status.budget > 0 ? "\(spent) / \(LedgerFormat.money(status.budget))" : "已用 \(spent)"
        let key = status.isTotal ? "total" : status.category
        return Button {
            editor = status.isTotal ? .total : .category(status.category)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                LedgerPair {
                    Text(status.isTotal ? "月支出" : status.category)
                } trailing: {
                    Text(amount)
                        .monospacedDigit()
                        .foregroundStyle(status.isOver ? LedgerColor.expense : LedgerColor.secondary)
                }
                .font(.subheadline)
                if let progress = status.progress {
                    ProgressView(value: min(max(progress, 0), 1), total: 1)
                        .accessibilityIdentifier("budget.progress.\(key)")
                        .tint(status.isOver ? LedgerColor.expense : LedgerColor.accent)
                        .overlay {
                            if let pace = monthPace {
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(Color.primary.opacity(0.45))
                                        .frame(width: 2, height: 10)
                                        .position(x: max(1, min(geo.size.width - 1, geo.size.width * pace)),
                                                  y: geo.size.height / 2)
                                }
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                        }
                }
                Text(LedgerFormat.budgetAvailability(budget: status.budget, spent: status.spent))
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                    .foregroundStyle(status.isOver ? LedgerColor.expense : LedgerColor.secondary)
                    .accessibilityIdentifier("budget.availability.\(key)")
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .swipeActions(edge: .trailing) {
            if !status.isTotal {
                Button(role: .destructive) { remove(status.category) } label: { Label("删除", systemImage: "trash") }
            }
        }
    }

    private var expenseCategoryNames: [String] {
        let all = (try? context.fetch(FetchDescriptor<LedgerStore.Category>())) ?? []
        return all.filter { $0.flow == CategoryFlow.expense.rawValue }.map(\.name).sorted()
    }

    private func remove(_ category: String) {
        do {
            try BudgetService().removeBudget(category: category, into: context)
            reload()
        } catch { errorMessage = error.localizedDescription }
    }

    private func reload() {
        let info = currentYearMonth
        statuses = (try? BudgetService().statuses(
            for: info.year, month: info.month, transactions: model.transactions, calendar: calendar, asOf: model.now, into: context
        )) ?? []
    }
}

private struct BudgetEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let target: BudgetEditorTarget
    let categoryNames: [String]
    let initialAmount: Cents?
    @State private var selection = ""
    @State private var amountText = ""
    @State private var errorMessage: String?

    private var resolvedCategory: String? {
        target.resolvedCategory(selection: selection, available: categoryNames)
    }
    private var validAmount: Cents? {
        guard let amount = Money.parse(amountText), amount >= 0 else { return nil }
        return amount
    }

    var body: some View {
        NavigationStack {
            Form {
                if target == .newCategory {
                    Picker("支出分类", selection: $selection) {
                        Text("请选择分类").tag("")
                        ForEach(categoryNames, id: \.self) { Text($0).tag($0) }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("budget.category")
                    if categoryNames.isEmpty {
                        Text("请先到「主页 → 资产 → 管理 → 分类管理」添加支出分类。")
                            .font(.footnote).foregroundStyle(LedgerColor.secondary)
                    }
                }
                Section {
                    TextField("每月预算（元）", text: $amountText, prompt: Text("每月预算（元）").foregroundStyle(LedgerColor.secondary))
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("budget.amount")
                } footer: { Text("设定后每月沿用，结余不结转。输入 0 表示不限制预算。") }
                if !amountText.isEmpty && validAmount == nil {
                    Text("请输入非负金额，最多两位小数。")
                        .font(.footnote).foregroundStyle(LedgerColor.expense)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(validAmount == nil || resolvedCategory == nil)
                }
            }
            .onAppear { if let initialAmount { amountText = Money.format(initialAmount) } }
        }
    }

    private func save() {
        guard let amount = validAmount, let category = resolvedCategory else { return }
        do {
            try BudgetService().setBudget(category: category, amount: amount, into: context)
            dismiss()
        } catch { context.rollback(); errorMessage = "保存失败：\(error.localizedDescription)" }
    }
}
