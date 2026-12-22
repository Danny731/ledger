import SwiftData
import LedgerCore
import LedgerStore
import SwiftUI

struct LoansView: View {
    let model: AppModel

    var body: some View {
        List {
            LedgerValueRow(title: "待收本金合计", value: LedgerFormat.money(model.loanStatements.reduce(0) { $0 + $1.outstanding }))
            if model.loanStatements.isEmpty {
                ContentUnavailableView("还没有借出账单", systemImage: "arrow.uturn.backward.circle",
                                       description: Text("通过「记一笔 → 更多 → 借出」记录借出。"))
            } else {
                group("待收", statements: model.loanStatements.filter { $0.outstanding > 0 })
                group("已收清", statements: model.loanStatements.filter { $0.outstanding == 0 })
            }
        }
        .navigationTitle("借款管理")
    }

    @ViewBuilder
    private func group(_ title: String, statements: [LoanStatement]) -> some View {
        if !statements.isEmpty {
            Section(title) {
                ForEach(statements) { statement in
                    NavigationLink {
                        LoanDetailView(model: model, id: statement.id)
                    } label: {
                        RecoveryBillRow(bill: statement.loan, fallbackTitle: "借出", amount: statement.outstanding)
                    }
                    .accessibilityIdentifier("loans.loan.\(statement.id)")
                }
            }
        }
    }
}

struct RecoveryBillRow: View {
    let bill: LedgerTransaction
    let fallbackTitle: String
    let amount: Cents

    var body: some View {
        LedgerPair {
            VStack(alignment: .leading, spacing: 4) {
                Text(bill.note.isEmpty ? fallbackTitle : bill.note)
                Text([LedgerFormat.date(bill.date), bill.account].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(LedgerColor.secondary)
            }
        } trailing: {
            Text(LedgerFormat.money(amount)).monospacedDigit()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct LoanDetailView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    let id: String
    @State private var recording = false
    @State private var linking = false
    @State private var removing: LedgerTransaction?
    @State private var error: String?

    private var statement: LoanStatement? { model.loanStatements.first { $0.id == id } }

    var body: some View {
        List {
            if let statement {
                Section {
                    LedgerValueRow(title: "借出本金", value: LedgerFormat.money(statement.loan.amount))
                    LedgerValueRow(title: "已收回", value: LedgerFormat.money(statement.recovered))
                        .accessibilityIdentifier("loans.received")
                    LedgerValueRow(title: "待收本金", value: LedgerFormat.money(statement.outstanding))
                        .accessibilityIdentifier("loans.outstanding")
                    if statement.outstanding == 0 {
                        Label("本金已收清", systemImage: "checkmark.circle").foregroundStyle(LedgerColor.income)
                    } else {
                        Button("登记收回") { recording = true }
                            .accessibilityIdentifier("loans.record")
                        Button("关联已有收回账单") { linking = true }
                            .accessibilityIdentifier("loans.link")
                    }
                }
                Section("原借出账单") {
                    RecoveryBillRow(bill: statement.loan, fallbackTitle: "借出", amount: statement.loan.amount)
                }
                Section("收回记录") {
                    if statement.recoveries.isEmpty { Text("还没有收回记录").foregroundStyle(LedgerColor.secondary) }
                    ForEach(statement.recoveries) { receipt in
                        RecoveryBillRow(bill: receipt, fallbackTitle: "本金收回", amount: receipt.amount)
                            .accessibilityIdentifier("loans.recovery.\(receipt.id)")
                            .swipeActions(allowsFullSwipe: false) {
                                Button(receipt.loanRecoveryWasIncome == true ? "解除关联" : "删除", role: .destructive) {
                                    removing = receipt
                                }
                            }
                    }
                }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            } else {
                ContentUnavailableView("找不到借出账单", systemImage: "doc")
            }
        }
        .navigationTitle("借出详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $recording) {
            if let statement { RecoveryEditor(model: model, target: .loan(statement)) }
        }
        .sheet(isPresented: $linking) {
            if let statement { RecoveryIncomePicker(model: model, target: .loan(statement)) }
        }
        .alert("移除收回记录？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { receipt in
            Button("取消", role: .cancel) {}
            Button("确认移除", role: .destructive) { remove(receipt) }
        } message: { receipt in
            Text(receipt.loanRecoveryWasIncome == true
                 ? "原账单会恢复为收入，到账账户余额保持原值。"
                 : "这笔本金收回会撤销，到账账户余额和待收本金会相应更新。")
        }
    }

    private func remove(_ receipt: LedgerTransaction) {
        do {
            try LoanService().removeRecovery(receipt.id, from: id, in: context)
            model.reload(context: context)
            error = nil
        } catch let problem { error = problem.localizedDescription }
    }
}

enum RecoveryTarget {
    case loan(LoanStatement)
    case advance(AdvanceStatement)
    var source: LedgerTransaction {
        switch self { case .loan(let s): s.loan; case .advance(let s): s.expense }
    }
    var outstanding: Cents {
        switch self { case .loan(let s): s.outstanding; case .advance(let s): s.outstanding }
    }
    var prefix: String { switch self { case .loan: "loans"; case .advance: "advances" } }
    var pendingTitle: String { switch self { case .loan: "待收本金"; case .advance: "待收垫付款" } }
    var receiptTitle: String { switch self { case .loan: "本金收回"; case .advance: "垫付收回" } }

    func eligible(_ bills: [LedgerTransaction], asOf now: Date) -> [LedgerTransaction] {
        switch self {
        case .loan(let statement): LoanLedger.eligibleIncome(bills, for: statement, asOf: now)
        case .advance(let statement):
            bills.filter { AdvanceLedger.canLink($0, to: statement, asOf: now) }
                .sorted { ($0.date, $0.sequence) > ($1.date, $1.sequence) }
        }
    }
}

struct RecoveryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    let target: RecoveryTarget
    @State private var amount = ""
    @State private var account: String?
    @State private var date = LedgerClock.now
    @State private var error: String?
    @State private var saved = false

    private var parsed: Cents? {
        guard let value = Money.parse(amount), value > 0, value <= target.outstanding else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                LedgerValueRow(title: target.pendingTitle, value: LedgerFormat.money(target.outstanding))
                TextField(target.receiptTitle + "（元）", text: $amount)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("\(target.prefix).amount")
                Picker("到账账户", selection: $account) {
                    Text("请选择").tag(nil as String?)
                    ForEach(model.accountStates.filter { !$0.isInactive }, id: \.name) { Text($0.name).tag(Optional($0.name)) }
                }
                .ledgerPickerStyle()
                .accessibilityIdentifier("\(target.prefix).account")
                LedgerDatePicker(title: "到账日期", selection: $date)
                if !amount.isEmpty && parsed == nil { Text("金额应大于零，且不能超过待收金额。").foregroundStyle(LedgerColor.expense) }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("登记收回")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(saved || parsed == nil || account == nil)
                }
            }
        }
    }

    private func save() {
        guard !saved, let parsed, let account else { return }
        let now = LedgerClock.now
        let calendar = LedgerFormat.calendar
        let start = max(target.source.date, target.source.effectiveDate)
        let recordedAt = calendar.isDate(date, inSameDayAs: now) ? now
            : calendar.isDate(date, inSameDayAs: start) ? start : calendar.startOfDay(for: date)
        do {
            switch target {
            case .loan(let statement):
                try LoanService().record(loanID: statement.id, amount: parsed, account: account, date: recordedAt, asOf: now, in: context)
            case .advance(let statement):
                try AdvanceService().record(statement.id, amount: parsed, account: account, date: recordedAt, asOf: now, in: context)
            }
            saved = true
            model.reload(context: context, now: now)
            dismiss()
        } catch let problem { error = problem.localizedDescription }
    }
}

struct RecoveryIncomePicker: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let target: RecoveryTarget
    @State private var search = ""
    @State private var selected: LedgerTransaction?
    @State private var error: String?
    @State private var saved = false

    private var candidates: [LedgerTransaction] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let eligible = target.eligible(model.transactions, asOf: model.now).filter {
            query.isEmpty || $0.note.localizedCaseInsensitiveContains(query) || $0.account?.localizedCaseInsensitiveContains(query) == true
                || Money.format($0.amount).contains(query) || LedgerFormat.money($0.amount).contains(query)
        }
        return eligible.filter { $0.amount == target.outstanding } + eligible.filter { $0.amount != target.outstanding }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
                if candidates.isEmpty {
                    ContentUnavailableView("没有符合条件的收入账单", systemImage: "doc.text.magnifyingglass",
                                           description: Text("可关联原账单当天起已生效、金额不超过待收的收入账单。"))
                }
                ForEach(candidates) { bill in
                    Button { selected = bill } label: {
                        RecoveryBillRow(bill: bill, fallbackTitle: "收入", amount: bill.amount)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("\(target.prefix).income.\(bill.id)")
                }
            }
            .searchable(text: $search, prompt: "搜索备注、账户或金额")
            .navigationTitle("关联已有收回账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .alert("关联这笔收入？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
                   presenting: selected) { bill in
                Button("取消", role: .cancel) {}
                Button("确认关联") { link(bill) }
            } message: { bill in
                Text("原账单的 \(LedgerFormat.money(bill.amount)) 元将计为\(target.receiptTitle)，不再计入收入。到账账户余额保持原值。")
            }
        }
    }

    private func link(_ bill: LedgerTransaction) {
        guard !saved else { return }
        do {
            switch target {
            case .loan(let statement):
                try LoanService().linkIncome(bill.id, to: statement.id, asOf: LedgerClock.now, in: context)
            case .advance(let statement):
                try AdvanceService().linkIncome(bill.id, to: statement.id, asOf: LedgerClock.now, in: context)
            }
            saved = true
            model.reload(context: context)
            dismiss()
        } catch let problem { error = problem.localizedDescription }
    }
}
