import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 定时记账规则管理。
struct RecurringView: View {
    @Environment(\.modelContext) private var context
    var onGenerated: () -> Void
    @State private var rules: [RuleDisplay] = []
    @State private var showEditor = false
    @State private var operationError: String?

    struct RuleDisplay: Identifiable {
        let id: PersistentIdentifier
        let kind: TransactionKind
        let amount: Cents
        let recurrence: Recurrence
        let note: String
        let account: String
        let isPaused: Bool
    }

    var body: some View {
        List {
            if rules.isEmpty {
                ContentUnavailableView {
                    Label("还没有定时记账", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("房租、订阅这类固定账单，到点自动记一笔。")
                } actions: {
                    Button("创建定时规则") { showEditor = true }
                        .ledgerProminentAction()
                        .accessibilityIdentifier("recurring.empty.add")
                }
            } else {
                Section("规则") {
                    ForEach(rules) { rule in
                        VStack(alignment: .leading, spacing: 4) {
                            LedgerPair { Text(kindLabel(rule.kind)).foregroundStyle(.tint) } trailing: {
                                Text(LedgerFormat.money(rule.amount)).monospacedDigit()
                            }
                            if rule.isPaused { Text("已暂停").font(.caption).foregroundStyle(LedgerColor.secondary) }
                            Text("\(recurrenceLabel(rule.recurrence)) · \(rule.account)\(rule.note.isEmpty ? "" : " · \(rule.note)")")
                                .font(.caption).foregroundStyle(LedgerColor.secondary)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { delete(rule) } label: { Label("删除", systemImage: "trash") }
                            Button { togglePause(rule) } label: {
                                Label(rule.isPaused ? "恢复" : "暂停", systemImage: rule.isPaused ? "play.fill" : "pause.fill")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
        }
        .navigationTitle("定时记账")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showEditor = true } label: { Image(systemName: "plus") }
            }
        }
        .onAppear(perform: reload)
        .alert("规则操作失败", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
            Button("好", role: .cancel) { operationError = nil }
        } message: { Text(operationError ?? "") }
        .sheet(isPresented: $showEditor, onDismiss: reload) {
            RecurringRuleEditor { onGenerated() }
        }
    }

    private func reload() {
        let all = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        rules = all.compactMap { rule in
            guard let recurrence = Recurrence(rawValue: rule.recurrence) else { return nil }
            return RuleDisplay(
                id: rule.persistentModelID, kind: rule.ruleKind, amount: rule.amount,
                recurrence: recurrence, note: rule.note, account: rule.account, isPaused: rule.isPaused
            )
        }
    }

    private func delete(_ rule: RuleDisplay) {
        perform {
            if let target = try context.fetch(FetchDescriptor<RecurringRule>()).first(where: { $0.persistentModelID == rule.id }) {
                context.delete(target)
                try context.save()
            }
        }
    }

    private func togglePause(_ rule: RuleDisplay) {
        perform {
            if let target = try context.fetch(FetchDescriptor<RecurringRule>()).first(where: { $0.persistentModelID == rule.id }) {
                target.isPaused.toggle()
                try context.save()
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { context.rollback(); operationError = error.localizedDescription }
        reload()
    }

    private func kindLabel(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        default: return kind.rawValue
        }
    }

    private func recurrenceLabel(_ recurrence: Recurrence) -> String {
        switch recurrence {
        case .monthly(let day): return "每月 \(day) 日"
        case .weekly(let weekday): return "每周\(weekdayText(weekday))"
        case .yearly(let monthDay): return "每年 \(monthDay / 100) 月 \(monthDay % 100) 日"
        }
    }

    private func weekdayText(_ weekday: Int) -> String {
        ["一", "二", "三", "四", "五", "六", "日"][weekday - 1]
    }
}

/// 新建规则表单。
struct RecurringRuleEditor: View {
    var onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var kind: TransactionKind = .expense
    @State private var amountText = ""
    @State private var note = ""
    @State private var account: String?
    @State private var frequency = "monthly"
    @State private var monthlyDay = 1
    @State private var weeklyWeekday = 1
    @State private var yearlyMonth = 1
    @State private var yearlyDay = 1
    @State private var startDate = LedgerClock.now
    @State private var accountStates: [AccountState] = []
    @State private var errorMessage: String?
    @State private var didSave = false

    private var recurrence: Recurrence? {
        switch frequency {
        case "monthly": return .monthly(day: monthlyDay)
        case "weekly": return .weekly(weekday: weeklyWeekday)
        case "yearly": return .yearly(monthDay: yearlyMonth * 100 + min(yearlyDay, 28))
        default: return nil
        }
    }

    private var isValid: Bool {
        Money.parse(amountText).map { $0 >= 0 } == true && recurrence != nil
            && accountStates.contains { $0.name == account && !$0.isInactive }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("类型", selection: $kind) {
                    Text("支出").tag(TransactionKind.expense)
                    Text("收入").tag(TransactionKind.income)
                }
                .ledgerSegmentedStyle()
                Section {
                    HStack {
                        TextField("金额", text: $amountText, prompt: Text("金额").foregroundStyle(LedgerColor.secondary)).keyboardType(.decimalPad)
                        Text("元").foregroundStyle(LedgerColor.secondary)
                    }
                    Picker("账户", selection: $account) {
                        Text("请选择").tag(String?.none)
                        ForEach(accountStates.filter { !$0.isInactive }, id: \.name) { state in
                            Text(state.name).tag(String?.some(state.name))
                        }
                    }
                    .ledgerPickerStyle()
                    TextField("备注（可选）", text: $note, prompt: Text("备注（可选）").foregroundStyle(LedgerColor.secondary))
                }
                Section("重复") {
                    Picker("频率", selection: $frequency) {
                        Text("每月").tag("monthly")
                        Text("每周").tag("weekly")
                        Text("每年").tag("yearly")
                    }
                    .ledgerPickerStyle()
                    switch frequency {
                    case "monthly":
                        Stepper("每月 \(monthlyDay) 日", value: $monthlyDay, in: 1...28)
                    case "weekly":
                        Picker("星期", selection: $weeklyWeekday) {
                            ForEach(1...7, id: \.self) { day in
                                Text("周\(["一", "二", "三", "四", "五", "六", "日"][day - 1])").tag(day)
                            }
                        }
                    default:
                        Stepper("\(yearlyMonth) 月 \(yearlyDay) 日", value: $yearlyDay, in: 1...28)
                        Stepper("月份：\(yearlyMonth)", value: $yearlyMonth, in: 1...12)
                    }
                    LedgerDatePicker(title: "开始日期", selection: $startDate)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("新建定时记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(!isValid || didSave)
                }
            }
            .onAppear {
                accountStates = (try? LibraryService().loadAccountStates(from: context)) ?? []
            }
        }
    }

    private func save() {
        guard !didSave, isValid, let amount = Money.parse(amountText), let account, let recurrence else { return }
        let rule = RecurringRule(
            kind: kind, amount: amount, note: note, account: account,
            recurrence: recurrence.rawValue, startDate: startDate
        )
        context.insert(rule)
        do {
            _ = try RecurringService().catchUp(asOf: LedgerClock.now, into: context)
            if context.hasChanges { try context.save() }
            didSave = true
            onSaved()
            dismiss()
        } catch { context.rollback(); errorMessage = "保存失败：\(error.localizedDescription)" }
    }
}
