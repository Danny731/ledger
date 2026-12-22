import SwiftData
import LedgerCore
import LedgerStore
import SwiftUI

struct AdvanceOptions: Codable, Equatable {
    enum Mode: String, CaseIterable, Codable {
        case full = "全额垫付", equal = "平均分摊", custom = "自定义"
    }
    var mode: Mode = .full
    var people = "2"
    var amount = ""

    func receivable(total: Cents) -> Cents? {
        let split: AdvanceSplit
        switch mode {
        case .full: split = .full
        case .equal: split = .equal(people: Int(people) ?? 0)
        case .custom: split = .custom(Money.parse(amount) ?? 0)
        }
        return split.receivable(total: total)
    }
}

struct AdvanceSetup: View {
    @Environment(\.dismiss) private var dismiss
    let total: Cents
    let canClear: Bool
    @State var options: AdvanceOptions
    let apply: (AdvanceOptions?, Cents?) throws -> Void
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let due = options.receivable(total: total)
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "实付净额", value: LedgerFormat.money(total))
                    Picker("分摊方式", selection: $options.mode) {
                        ForEach(AdvanceOptions.Mode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .ledgerSegmentedStyle()
                    if options.mode == .equal {
                        LedgerPair {
                            Text("参与人数（含自己）")
                        } trailing: {
                            HStack(spacing: 4) {
                                let count = Int(options.people) ?? 0
                                Button {
                                    options.people = String(max(2, count - 1))
                                } label: {
                                    Image(systemName: "minus.circle").ledgerTapTarget()
                                }
                                .disabled(count <= 2)
                                .accessibilityLabel("减少人数")
                                .accessibilityIdentifier("advance.minus")
                                TextField("人数", text: $options.people)
                                    .multilineTextAlignment(.center).keyboardType(.numberPad)
                                    .monospacedDigit()
                                    .frame(minWidth: 55, maxWidth: 90, minHeight: 44)
                                    .accessibilityIdentifier("advance.people")
                                Button {
                                    options.people = String(max(2, count + 1))
                                } label: {
                                    Image(systemName: "plus.circle").ledgerTapTarget()
                                }
                                .disabled(count >= total)
                                .accessibilityLabel("增加人数")
                                .accessibilityIdentifier("advance.plus")
                            }
                            .buttonStyle(.borderless)
                        }
                    } else if options.mode == .custom {
                        LedgerPair {
                            Text("朋友应付总额（元）")
                        } trailing: {
                            TextField("0.00", text: $options.amount)
                                .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                                .frame(minWidth: 85, minHeight: 44)
                                .accessibilityIdentifier("advance.custom")
                        }
                    }
                } footer: {
                    if options.mode == .equal {
                        Text("人数包含自己，每人分摊到分，除不尽的零头由自己承担。")
                    }
                }
                Section {
                    if let due {
                        LedgerValueRow(title: "自己承担", value: LedgerFormat.money(total - due))
                            .accessibilityIdentifier("advance.self")
                        LedgerValueRow(title: "待收金额", value: LedgerFormat.money(due))
                            .accessibilityIdentifier("advance.due")
                    } else {
                        Text(options.mode == .equal ? "至少两人，每人应分摊一分以上。" : "应付金额需大于零且不超过实付净额。")
                            .foregroundStyle(LedgerColor.expense)
                    }
                } footer: {
                    Text("仅自己承担的部分计入支出，待收款计入净资产。收回后不计收入。")
                }
                if canClear {
                    Button("取消垫付", role: .destructive) { save(nil, nil) }
                }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("垫付设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { save(options, due) }.disabled(saved || due == nil)
                        .accessibilityIdentifier("advance.apply")
                }
            }
        }
    }

    private func save(_ value: AdvanceOptions?, _ due: Cents?) {
        guard !saved else { return }
        do {
            try apply(value, due)
            saved = true
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct AdvancesView: View {
    let model: AppModel
    @State private var showPicker = false

    var body: some View {
        List {
            Section {
                LedgerValueRow(title: "待收垫付合计", value: LedgerFormat.money(model.report?.advanceReceivable ?? 0))
                    .accessibilityIdentifier("advances.total")
                Button { showPicker = true } label: {
                    Label("补标历史支出", systemImage: "plus.circle")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("advances.mark")
            } footer: {
                Text("记一笔时可在账户旁选「垫付」。已有到账记录时，请直接关联原收入。")
            }
            if model.advanceStatements.isEmpty {
                ContentUnavailableView("还没有垫付", systemImage: "person.2")
            }
            group("待收", items: model.advanceStatements.filter { $0.outstanding > 0 })
            group("已结清", items: model.advanceStatements.filter { $0.outstanding == 0 })
        }
        .navigationTitle("垫付管理")
        .sheet(isPresented: $showPicker) { AdvanceExpensePicker(model: model) }
    }

    @ViewBuilder
    private func group(_ title: String, items: [AdvanceStatement]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { statement in
                    NavigationLink {
                        AdvanceDetail(model: model, id: statement.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            RecoveryBillRow(bill: statement.expense, fallbackTitle: statement.expense.category ?? "支出",
                                            amount: statement.outstanding > 0 ? statement.outstanding : statement.original)
                            Text("自付 \(LedgerFormat.money(statement.expense.netExpense)) · 已收 \(LedgerFormat.money(statement.recovered))" +
                                 (statement.waived > 0 ? " · 已免收 \(LedgerFormat.money(statement.waived))" : ""))
                                .font(.caption).foregroundStyle(LedgerColor.secondary)
                        }
                    }
                    .accessibilityIdentifier("advances.item.\(statement.id)")
                }
            }
        }
    }
}

private struct AdvanceExpensePicker: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @State private var selected: LedgerTransaction?
    @State private var query = ""
    @State private var marked = false

    var body: some View {
        let bills = model.transactions.filter { bill in
            AdvanceLedger.canMark(bill, asOf: model.now) &&
            (query.isEmpty || [bill.note, bill.category ?? "", bill.subcategory ?? "", bill.account ?? "",
                               Money.format(bill.amount), LedgerFormat.date(bill.date)]
                .contains { $0.localizedCaseInsensitiveContains(query) })
        }.sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) }
        NavigationStack {
            List {
                if bills.isEmpty {
                    ContentUnavailableView("没有符合条件的支出", systemImage: "doc.text.magnifyingglass",
                                           description: Text("请选择已生效、有付款账户、尚未标记报销或垫付的支出。"))
                }
                ForEach(bills) { bill in
                    Button { selected = bill } label: {
                        TransactionRow(transaction: bill, metadataStyle: .fullDate, now: model.now)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("advances.expense.\(bill.id)")
                }
            }
            .searchable(text: $query, prompt: "搜索备注、分类、账户、金额或日期")
            .navigationTitle("补标历史支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .sheet(item: $selected, onDismiss: { if marked { dismiss() } }) { bill in
                AdvanceSetup(total: bill.netExpense, canClear: false, options: AdvanceOptions()) { _, amount in
                    guard let amount else { return }
                    try AdvanceService().mark(bill.id, amount: amount, asOf: LedgerClock.now, in: context)
                    marked = true
                    model.reload(context: context)
                }
            }
        }
    }
}

struct AdvanceDetail: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let id: String
    enum Action { case waive, undo, cancel, remove(LedgerTransaction) }
    @State private var action: Action?
    @State private var recording = false
    @State private var linking = false
    @State private var error: String?
    private var statement: AdvanceStatement? { model.advanceStatements.first { $0.id == id } }

    var body: some View {
        List {
            if let s = statement {
                Section {
                    LedgerValueRow(title: "待收垫付款", value: LedgerFormat.money(s.outstanding))
                        .accessibilityIdentifier("advances.outstanding")
                    LedgerValueRow(title: "原垫付", value: LedgerFormat.money(s.original))
                    LedgerValueRow(title: "已收回", value: LedgerFormat.money(s.recovered))
                    if s.waived > 0 { LedgerValueRow(title: "已免收", value: LedgerFormat.money(s.waived)) }
                    LedgerValueRow(title: "自己承担", value: LedgerFormat.money(s.expense.netExpense))
                        .accessibilityIdentifier("advances.self")
                    if s.outstanding > 0 {
                        Button("登记收回") { recording = true }.accessibilityIdentifier("advances.record")
                        Button("关联已有收回账单") { linking = true }.accessibilityIdentifier("advances.link")
                    } else {
                        Label(s.waived > 0 ? "已结清" : "已收齐", systemImage: "checkmark.circle")
                            .foregroundStyle(LedgerColor.income)
                    }
                }
                Section("原支出") { TransactionRow(transaction: s.expense, metadataStyle: .fullDate, now: model.now) }
                if !s.recoveries.isEmpty {
                    Section("收回记录") {
                        ForEach(s.recoveries) { bill in
                            RecoveryBillRow(bill: bill, fallbackTitle: "垫付收回", amount: bill.amount)
                                .accessibilityIdentifier("advances.recovery.\(bill.id)")
                                .swipeActions(allowsFullSwipe: false) {
                                    Button(bill.advanceWasIncome == true ? "解除关联" : "删除", role: .destructive) {
                                        action = .remove(bill)
                                    }
                                }
                        }
                    }
                }
                Section {
                    if s.outstanding > 0 {
                        Button("免收剩余款项") { action = .waive }.accessibilityIdentifier("advances.waive")
                    }
                    if s.waived > 0 { Button("撤销免收") { action = .undo } }
                    if s.recoveries.isEmpty { Button("取消垫付", role: .destructive) { action = .cancel } }
                }
            } else {
                ContentUnavailableView("找不到垫付记录", systemImage: "doc")
            }
        }
        .navigationTitle("垫付详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $recording) {
            if let statement { RecoveryEditor(model: model, target: .advance(statement)) }
        }
        .sheet(isPresented: $linking) {
            if let statement { RecoveryIncomePicker(model: model, target: .advance(statement)) }
        }
        .alert("确认调整垫付？", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
               presenting: action) { choice in
            Button("取消", role: .cancel) {}
            Button("确认调整", role: .destructive) { perform(choice) }
        } message: { choice in
            switch choice {
            case .waive: Text("剩余 ¥\(LedgerFormat.money(statement?.outstanding ?? 0)) 将计入原消费月份的支出，净资产相应减少。")
            case .undo: Text("免收部分将重新计入待收款，并从原支出中扣除。")
            case .cancel: Text("取消垫付后，原支出将全部由自己承担。")
            case .remove(let receipt):
                Text(receipt.advanceWasIncome == true ? "解除关联将恢复原收入，账户余额不变。" : "删除本次收回将扣回到账款项，并恢复待收金额。")
            }
        }
        .alert("调整失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func perform(_ choice: Action) {
        do {
            let service = AdvanceService()
            switch choice {
            case .waive: try service.waiveRemainder(id, asOf: LedgerClock.now, in: context)
            case .undo: try service.undoWaiver(id, in: context)
            case .cancel: try service.cancel(id, in: context)
            case .remove(let receipt): try service.removeRecovery(receipt.id, from: id, in: context)
            }
            model.reload(context: context)
            if case .cancel = choice { dismiss() }
        } catch { self.error = error.localizedDescription }
    }
}
