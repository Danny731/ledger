import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI
import UIKit

struct AccountBadge: View {
    let name: String
    let bank: AccountBank?
    let size: CGFloat

    var body: some View {
        Group {
            if let asset = AccountIcon.asset(for: name, bank: bank),
               let image = UIImage(named: asset + ".png", in: .main, compatibleWith: nil) {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image(systemName: "wallet.bifold")
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(LedgerColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.primary.opacity(0.06))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
    }
}

struct CreditCardDue {
    let statement: CreditCardStatement
    let remaining: Cents
    let isEstimated: Bool
    let unbilledAmount: Cents?
    let nextStatementDate: Date?

    var isPaidOff: Bool { remaining == 0 }

    var title: String {
        if isPaidOff { return "本期已还清" }
        return isEstimated ? "已出账剩余应还（估算）" : "已出账剩余应还"
    }

    static func current(for account: AccountState, transactions: [LedgerTransaction], asOf now: Date) -> Self? {
        let calendar = LedgerFormat.calendar
        let estimated = account.creditStatementDay.flatMap {
            CreditCardStatement.estimateBalances(for: account.name, dayOfMonth: $0, transactions: transactions,
                                                 asOf: now, calendar: calendar)
        }
        let manual = account.creditStatement
        let useEstimate = estimated.map { estimate in
            manual.map { calendar.startOfDay(for: $0.date) < estimate.statement.date } ?? true
        } ?? false
        guard let statement = useEstimate ? estimated?.statement : manual else { return nil }
        let remaining = statement.remainingDue(for: account.name, transactions: transactions, asOf: now, calendar: calendar)
        return Self(statement: statement, remaining: remaining, isEstimated: useEstimate,
                    unbilledAmount: estimated?.unbilledAmount(using: useEstimate ? nil : manual),
                    nextStatementDate: estimated?.nextStatementDate)
    }
}

struct AccountBalanceRow: View {
    let state: AccountState
    let balance: Cents
    let bank: AccountBank?
    let creditDue: CreditCardDue?
    @ScaledMetric(relativeTo: .footnote) private var iconSize = 36.0

    var body: some View {
        let cardType = AccountCardType.inferred(for: state, bank: bank)
        LedgerPair {
            HStack(spacing: 10) {
                AccountBadge(name: state.name, bank: bank, size: iconSize)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.name).fontWeight(.medium)
                    LedgerFlowLayout(spacing: 6) {
                        if let type = cardType {
                            let color = type == .credit ? LedgerColor.accent : LedgerColor.income
                            Text(type.rawValue)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(color.opacity(0.12), in: Capsule())
                        }
                        if let bank, !state.name.contains(bank.name) {
                            Text(bank.name).font(.caption).foregroundStyle(LedgerColor.secondary)
                        }
                    }
                    if state.excludedFromNetWorth {
                        Text("不计净资产").font(.caption).foregroundStyle(LedgerColor.secondary)
                    }
                }
            }
        } trailing: {
            if cardType == .credit {
                VStack(alignment: .leading, spacing: 3) {
                    Text(creditDue?.title ?? "已出账剩余应还")
                        .font(.caption)
                        .foregroundStyle(creditDue?.isPaidOff == true ? LedgerColor.income : LedgerColor.secondary)
                    if let creditDue {
                        if !creditDue.isPaidOff {
                            Text("¥\(LedgerFormat.money(creditDue.remaining))").fontWeight(.semibold).monospacedDigit()
                        }
                    } else {
                        Text("待录入账单").font(.subheadline).foregroundStyle(LedgerColor.accent)
                    }
                    if let unbilled = creditDue?.unbilledAmount {
                        Text("预估未出账单").font(.caption).foregroundStyle(LedgerColor.secondary)
                            .padding(.top, 3)
                        Text("¥\(LedgerFormat.money(unbilled))").fontWeight(.medium).monospacedDigit()
                        if let nextDate = creditDue?.nextStatementDate {
                            Text("下期账单日 \(LedgerFormat.date(nextDate, pattern: "M月d日"))")
                                .font(.caption).foregroundStyle(LedgerColor.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("¥\(LedgerFormat.money(balance))").fontWeight(.semibold).monospacedDigit()
            }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

struct AccountOrderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State var accounts: [AccountState]
    let repaymentBanks: [String: AccountBank]
    let onSaved: () -> Void
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(accounts, id: \.name) { account in
                        HStack(spacing: 12) {
                            AccountBadge(name: account.name,
                                         bank: AccountBank.resolved(for: account, repaymentBanks: repaymentBanks),
                                         size: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.name)
                                Text(account.isInactive ? "已停用" : (account.isLiability ? "负债账户" : "资产账户"))
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                    }
                    .onMove { offsets, destination in
                        accounts.move(fromOffsets: offsets, toOffset: destination)
                    }
                } footer: {
                    Text("拖动右侧把手调整资产列表和记账时的账户顺序。")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("账户排序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .alert("排序保存失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func save() {
        do {
            try EditingService().setAccountOrder(accounts.map(\.name), into: context)
            onSaved()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct AccountManagementView: View {
    var body: some View {
        List {
            Section("账簿管理") {
                NavigationLink(value: HomeRoute.categories) {
                    Label("分类管理", systemImage: "tag")
                }
                NavigationLink(value: HomeRoute.recurring) {
                    Label("定时记账", systemImage: "clock.arrow.circlepath")
                }
                NavigationLink(value: HomeRoute.shopping) {
                    Label("购物清单", systemImage: "cart")
                }
                NavigationLink(value: HomeRoute.backup) {
                    Label("备份与恢复", systemImage: "externaldrive")
                }
            }
        }
        .navigationTitle("管理")
    }
}

struct AccountDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @State var name: String
    @State private var showSettings = false
    @State private var rename = false
    @State private var didDelete = false
    @State private var reconcile = false
    @State private var showCreditStatement = false
    @State private var showCreditStatementDay = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?
    @State private var editing: LedgerTransaction?
    private var state: AccountState? { model.accountStates.first { $0.name == name } }
    private var bank: AccountBank? {
        state.flatMap { AccountBank.resolved(for: $0, repaymentBanks:
            AccountBank.repaymentRecipients(in: model.transactions, asOf: model.now)) }
    }
    private var isCreditCard: Bool {
        state.map { AccountCardType.inferred(for: $0, bank: bank) == .credit } ?? false
    }
    private var creditDue: CreditCardDue? {
        guard isCreditCard, let state else { return nil }
        return CreditCardDue.current(for: state, transactions: model.transactions, asOf: model.now)
    }
    @ScaledMetric(relativeTo: .body) private var badgeSize = 40.0
    private var hasTransactions: Bool {
        model.transactions.contains { $0.account == name || $0.toAccount == name }
    }

    private var visibleTransactions: [LedgerTransaction] {
        let activity = model.billTransactions.filter { $0.account == name || $0.toAccount == name }
            .sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
        // 现有账户模型用负债账户标记信用卡及同类账户。
        guard state?.isLiability == true else { return activity }
        let pendingRepayments = activity.filter { $0.kind == .repayment && $0.isPending(asOf: model.now) }
        let legacyInstallments = InstallmentLedger.legacyRepayments(pendingRepayments)
        let hiddenIDs = Set(pendingRepayments.filter { $0.installmentPurchaseID != nil }.map(\.id) + legacyInstallments.map(\.id))
        return activity.filter { !hiddenIDs.contains($0.id) }
    }

    var body: some View {
        List {
            if let state {
                Section {
                    LedgerPair {
                        HStack(spacing: 12) {
                            AccountBadge(name: name, bank: bank, size: badgeSize)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name).font(.headline)
                                Text(state.isInactive ? "已停用" : (state.isLiability ? "负债账户" : "资产账户"))
                                    .font(.subheadline).foregroundStyle(LedgerColor.secondary)
                            }
                        }
                    } trailing: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(isCreditCard ? "账面余额" : "余额").font(.caption).foregroundStyle(LedgerColor.secondary)
                            Text("¥\(LedgerFormat.money(model.report?.balances[name] ?? 0))")
                                .font(.title3.weight(.semibold)).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("account.balance")
                    }
                    if isCreditCard {
                        let due = creditDue
                        Button { showCreditStatement = true } label: {
                            LedgerPair {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(due?.title ?? "已出账剩余应还")
                                        .foregroundStyle(due?.isPaidOff == true ? LedgerColor.income : LedgerColor.accent)
                                    if let due {
                                        Text("账单日 \(LedgerFormat.date(due.statement.date)) · 出账 ¥\(LedgerFormat.money(due.statement.amount))")
                                            .font(.caption).foregroundStyle(LedgerColor.secondary)
                                    }
                                }
                            } trailing: {
                                if let due {
                                    if !due.isPaidOff {
                                        Text("¥\(LedgerFormat.money(due.remaining))").monospacedDigit()
                                    }
                                } else {
                                    Text("录入本期账单")
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("account.creditStatement")
                        if let due, let unbilled = due.unbilledAmount, let nextDate = due.nextStatementDate {
                            LedgerPair {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("预估未出账单")
                                    Text("下期账单日 \(LedgerFormat.date(nextDate))")
                                        .font(.caption).foregroundStyle(LedgerColor.secondary)
                                }
                            } trailing: {
                                Text("¥\(LedgerFormat.money(unbilled))").monospacedDigit()
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("account.creditUnbilled")
                        }
                        Button { showCreditStatementDay = true } label: {
                            LedgerValueRow(title: "每月账单日",
                                           value: state.creditStatementDay.map { "\($0) 日" } ?? "设置")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("account.creditStatementDay")
                    }
                    if !state.isInactive {
                        AddTransactionButton(model: model, presetAccount: state.name, fillsWidth: true)
                            .ledgerProminentAction()
                    }
                    Button { reconcile = true } label: {
                        Label("对账与余额校准", systemImage: "checklist")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("account.reconcile")
                }
                let activity = visibleTransactions
                Section("账户流水（\(activity.count) 笔）") {
                    if activity.isEmpty { Text("还没有账单").foregroundStyle(LedgerColor.secondary) }
                    ForEach(activity) { transaction in
                        Button { if transaction.kind != .reimbursement && transaction.kind != .loanRecovery { editing = transaction } } label: {
                            TransactionRow(transaction: transaction, now: model.now)
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("account.bill.\(transaction.id)")
                    }
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Label("账户设置", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("account.settings")
                }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if didDelete { dismiss() }
        }) {
            accountSettings
        }
        .sheet(isPresented: $reconcile) {
            AccountReconciliationSheet(model: model, account: name)
        }
        .sheet(isPresented: $showCreditStatement) {
            let due = creditDue
            CreditCardStatementEditor(account: name, statement: due?.isEstimated == false ? due?.statement : nil,
                                      defaultDate: due?.statement.date ?? model.now, now: model.now) {
                model.reload(context: context)
            }
        }
        .sheet(isPresented: $showCreditStatementDay) {
            CreditCardStatementDayEditor(account: name, day: state?.creditStatementDay) {
                model.reload(context: context)
            }
        }
        .sheet(item: $editing) { transaction in
            TransactionForm(mode: .edit(transaction), onSaved: { model.reload(context: context) })
        }
    }

    private var accountSettings: some View {
        NavigationStack {
            Form {
                if let state {
                    Section {
                        Picker("所属银行", selection: Binding(get: { state.bankName }, set: { bankName in
                            update { try EditingService().setBank(bankName, for: name, into: context) }
                        })) {
                            Text("自动识别").tag(nil as String?)
                            ForEach(AccountBank.supported, id: \.name) { bank in
                                Text(bank.name).tag(Optional(bank.name))
                            }
                        }
                        .ledgerPickerStyle()
                        .accessibilityIdentifier("account.bank")
                        Button("重命名账户") { rename = true }
                        Toggle("负债账户", isOn: Binding(get: { state.isLiability }, set: { value in
                            update { try EditingService().setAccount(name, isLiability: value, into: context) }
                        }))
                        .accessibilityIdentifier("account.liability")
                        Toggle("计入净资产", isOn: Binding(get: { !state.excludedFromNetWorth }, set: { value in
                            update { try EditingService().setAccount(name, excludedFromNetWorth: !value, into: context) }
                        }))
                        .accessibilityIdentifier("account.netWorth")
                        Toggle("启用账户", isOn: Binding(get: { !state.isInactive }, set: { value in
                            update { try EditingService().setAccount(name, inactive: !value, into: context) }
                        }))
                        .accessibilityIdentifier("account.active")
                        Button("删除账户", role: .destructive) {
                            if !hasTransactions { confirmDelete = true }
                            else { errorMessage = "这个账户有账单记录，请改为停用。" }
                        }
                    } footer: { Text("停用后保留历史账单和余额，记新账时不再可选。有账单的账户不能删除。") }
                }
            }
            .navigationTitle("账户设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSettings = false }
                        .accessibilityIdentifier("account.settings.done")
                }
            }
            .sheet(isPresented: $rename) {
                AccountNameEditor(model: model, originalName: name) { name = $0 }
            }
        }
        .alert("删除这个账户？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) {
                update {
                    if try EditingService().deleteAccountIfEmpty(name, into: context) {
                        didDelete = true
                        showSettings = false
                    } else {
                        errorMessage = "这个账户有账单记录，请改为停用。"
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("账户操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func update(_ operation: () throws -> Void) {
        do { try operation() }
        catch { context.rollback(); errorMessage = error.localizedDescription }
        model.reload(context: context)
    }
}

private struct CreditCardStatementEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let account: String
    let now: Date
    let onSaved: () -> Void
    @State private var date: Date
    @State private var amount: String
    @State private var errorMessage: String?

    init(account: String, statement: CreditCardStatement?, defaultDate: Date, now: Date, onSaved: @escaping () -> Void) {
        self.account = account
        self.now = now
        self.onSaved = onSaved
        _date = State(initialValue: statement?.date ?? defaultDate)
        _amount = State(initialValue: statement.map { Money.format($0.amount) } ?? "")
    }

    private var statement: CreditCardStatement? {
        let day = LedgerFormat.calendar.startOfDay(for: date)
        guard day <= now, let cents = Money.parse(amount), cents >= 0 else { return nil }
        return CreditCardStatement(date: day, amount: cents)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LedgerDatePicker(title: "账单日", selection: $date, usesDateEditor: true)
                    TextField("账单金额（元）", text: $amount)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("account.creditStatement.amount")
                } footer: {
                    Text("填入银行出账时的应还总额。账单日之后已入账的还款会从中扣减。")
                }
                if LedgerFormat.calendar.startOfDay(for: date) > now {
                    Text("请选择今天或更早的账单日。").foregroundStyle(LedgerColor.expense)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("本期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let statement else { return }
                        do {
                            try EditingService().setCreditStatement(statement, for: account, into: context)
                            onSaved()
                            dismiss()
                        } catch {
                            context.rollback()
                            errorMessage = error.localizedDescription
                        }
                    }
                    .disabled(statement == nil)
                }
            }
        }
    }
}

private struct CreditCardStatementDayEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let account: String
    @State var day: Int?
    let onSaved: () -> Void
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("每月账单日", selection: $day) {
                        Text("手动录入").tag(nil as Int?)
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day) 日").tag(Optional(day))
                        }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("account.creditStatementDay.picker")
                } footer: {
                    Text("按最近一个已经结束的账单日估算。月份没有选定日期时，使用当月最后一天。")
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("每月账单日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try EditingService().setCreditStatementDay(day, for: account, into: context)
                            onSaved()
                            dismiss()
                        } catch {
                            context.rollback()
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
    }
}

/// 新建和重命名都保留无效输入，避免关闭后才发现账户没有保存。
struct AccountNameEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    var originalName: String?
    var onRenamed: (String) -> Void = { _ in }
    @State private var name = ""
    @State private var isLiability = false
    @State private var errorMessage: String?
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool { model.accountStates.contains { $0.name == trimmed && $0.name != originalName } }

    var body: some View {
        NavigationStack {
            Form {
                TextField("账户名称", text: $name, prompt: Text("账户名称").foregroundStyle(LedgerColor.secondary)).accessibilityIdentifier("account.name")
                if originalName == nil { Toggle("负债账户", isOn: $isLiability) }
                if duplicate { Text("这个账户名称已经存在。请使用其他名称。").foregroundStyle(LedgerColor.expense) }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle(originalName == nil ? "新建账户" : "重命名账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(trimmed.isEmpty || duplicate)
                }
            }
            .onAppear { name = originalName ?? "" }
        }
    }

    private func save() {
        guard !trimmed.isEmpty, !duplicate else { return }
        do {
            if let originalName { try EditingService().renameAccount(originalName, to: trimmed, into: context); onRenamed(trimmed) }
            else { try EditingService().addAccount(name: trimmed, isLiability: isLiability, into: context) }
            model.reload(context: context)
            dismiss()
        } catch { context.rollback(); errorMessage = "保存失败：\(error.localizedDescription)" }
    }
}
