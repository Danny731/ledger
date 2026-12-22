import LedgerCore
import LedgerStore
import SwiftUI

struct ToolsTab: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppModel

    var body: some View {
        let pending = model.reimbursementStatements.reduce(0) { $0 + $1.pending }
        let unclaimed = ReimbursementService.eligible(model.transactions, asOf: model.now).count
        let outstanding = model.report?.loanReceivable ?? 0
        let advances = model.report?.advanceReceivable ?? 0
        let pendingOrders = model.pendingOrderTotal
        let pendingOrderCount = model.activePendingOrderCount
        let schedules = InstallmentLedger.plans(model.transactions).flatMap { $0.repayments }
            + InstallmentLedger.legacyRepayments(model.transactions)
        let next = schedules.filter { $0.isPending(asOf: model.now) }.map(\.effectiveDate).min()
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                            count: typeSize.isAccessibilitySize ? 1 : 2)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("账务待办")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LedgerColor.secondary)
                            .padding(.horizontal, 4)
                        LazyVGrid(columns: columns, spacing: 12) {
                            NavigationLink {
                                ReimbursementsView(model: model)
                            } label: {
                                ToolCard(
                                    title: "报销", icon: "doc.text", tint: LedgerColor.accent,
                                    empty: "暂无待报销",
                                    value: pending > 0 ? "待到账 ¥\(LedgerFormat.money(pending))" : nil,
                                    detail: unclaimed > 0 ? "\(unclaimed) 笔待报销" : nil
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.reimbursements")

                            NavigationLink {
                                LoansView(model: model)
                            } label: {
                                ToolCard(
                                    title: "借款管理", icon: "arrow.uturn.backward.circle", tint: LedgerColor.income,
                                    empty: "暂无待收",
                                    value: outstanding > 0 ? "待收 ¥\(LedgerFormat.money(outstanding))" : nil
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.loans")

                            NavigationLink {
                                InstallmentsView(model: model)
                            } label: {
                                ToolCard(
                                    title: "分期管理", icon: "calendar", tint: LedgerColor.warning,
                                    empty: "暂无待还",
                                    value: next.map {
                                        let label = $0 < LedgerFormat.calendar.startOfDay(for: model.now) ? "已到期" : "下次到期"
                                        return "\(label)\n\(LedgerFormat.date($0))"
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.installments")

                            NavigationLink {
                                AdvancesView(model: model)
                            } label: {
                                ToolCard(title: "垫付管理", icon: "person.2", tint: LedgerColor.category(named: "娱乐"),
                                         empty: "暂无待收", value: advances > 0 ? "待收 ¥\(LedgerFormat.money(advances))" : nil)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.advances")

                            NavigationLink {
                                PendingOrdersView(model: model)
                            } label: {
                                ToolCard(
                                    title: "待付订单", icon: "calendar.badge.clock", tint: LedgerColor.expense,
                                    empty: "暂无待付",
                                    value: pendingOrders > 0 ? "待付 ¥\(LedgerFormat.money(pendingOrders))" : nil,
                                    detail: pendingOrderCount > 0 ? "\(pendingOrderCount) 笔待付" : nil
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.pendingOrders")

                            NavigationLink {
                                CurrencyConverterView(model: model)
                            } label: {
                                ToolCard(
                                    title: "汇率换算", icon: "arrow.left.arrow.right", tint: LedgerColor.accent,
                                    empty: "换算与记账", value: nil
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("tools.currency")
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("账簿管理")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LedgerColor.secondary)
                            .padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            managementRow(title: "分类管理", icon: "tag", tint: LedgerColor.category(named: "餐饮")) {
                                CategoriesTab(model: model)
                            }
                            Divider().padding(.leading, 52)
                            managementRow(title: "定时记账", icon: "clock.arrow.circlepath", tint: LedgerColor.accent) {
                                RecurringView(onGenerated: { model.reload(context: context) })
                            }
                            Divider().padding(.leading, 52)
                            managementRow(title: "购物清单", icon: "cart", tint: LedgerColor.category(named: "购物")) {
                                ShoppingListView(onBought: { model.reload(context: context) })
                            }
                            Divider().padding(.leading, 52)
                            managementRow(title: "备份与恢复", icon: "externaldrive", tint: LedgerColor.secondary) {
                                BackupView(onLibraryChanged: { model.reload(context: context) })
                            }
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.06)) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("工具")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AddTransactionButton(model: model) }
            }
        }
    }

    private func managementRow<Destination: View>(title: String, icon: String, tint: Color,
                                                  @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LedgerColor.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ToolCard: View {
    let title: String
    let icon: String
    let tint: Color
    let empty: String
    let value: String?
    var detail: String? = nil

    var body: some View {
        let hasActive = value != nil || detail != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Spacer()
                if hasActive {
                    Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                if let status = value ?? detail {
                    Text(status)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .fixedSize(horizontal: false, vertical: true)
                    if value != nil, let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(LedgerColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(empty)
                        .font(.caption)
                        .foregroundStyle(LedgerColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(hasActive ? tint.opacity(0.24) : Color.primary.opacity(0.06))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ReimbursementsView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    @State private var adding = false
    @State private var addingExpense = false

    private var eligibleCount: Int {
        ReimbursementService.eligible(model.transactions, asOf: model.now).count
    }

    var body: some View {
        let count = eligibleCount
        List {
            if model.reimbursementStatements.isEmpty {
                ContentUnavailableView {
                    Label("还没有报销单", systemImage: "doc.text")
                } description: {
                    Text(count > 0 ? "将同一趟出差的支出加入一张报销单。" : "先记一笔要报销的支出。已有支出可在编辑账单时开启「报销」。")
                } actions: {
                    if count > 0 {
                        Button("从 \(count) 笔待报销支出建单") { adding = true }
                            .ledgerProminentAction()
                            .accessibilityIdentifier("reimbursements.empty.create")
                    } else {
                        Button("记一笔报销支出") { addingExpense = true }
                            .ledgerProminentAction()
                            .accessibilityIdentifier("reimbursements.empty.record")
                    }
                }
            } else {
                Section {
                    let pending = model.reimbursementStatements.reduce(0) { $0 + $1.pending }
                    LedgerValueRow(title: "待到账合计", value: pending > 0 ? LedgerFormat.money(pending) : "暂无")
                    if count > 0 {
                        Text("\(count) 笔标记为报销的支出可加入报销单")
                            .font(.footnote).foregroundStyle(LedgerColor.secondary)
                    }
                }
                ForEach(model.reimbursementStatements) { statement in
                    NavigationLink {
                        ReimbursementDetail(model: model, id: statement.id)
                    } label: {
                        LedgerPair {
                            Text(statement.title)
                        } trailing: {
                            Text(statement.isClosed ? "已结清" : "待到账 \(LedgerFormat.money(statement.pending))")
                                .foregroundStyle(LedgerColor.secondary)
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
        }
        .navigationTitle("报销")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Label("新建报销单", systemImage: "plus") }
                    .accessibilityIdentifier("reimbursements.add")
            }
        }
        .sheet(isPresented: $adding) { ReimbursementEditor(model: model) }
        .sheet(isPresented: $addingExpense) {
            TransactionForm(mode: .create, presetReimbursable: true) {
                model.reload(context: context)
            }
        }
    }
}

private struct ReimbursementEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    @State private var title = ""
    @State private var selections: Set<String> = []
    @State private var error: String?
    @State private var saved = false

    private var candidates: [LedgerTransaction] { ReimbursementService.eligible(model.transactions, asOf: model.now) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("报销单名称", text: $title, prompt: Text("如上海出差"))
                    .accessibilityIdentifier("reimbursements.title")
                Section("选择支出") {
                    if candidates.isEmpty {
                        Text("暂无可选支出。请先在支出账单上打开“报销”。")
                            .foregroundStyle(LedgerColor.secondary)
                    }
                    ForEach(candidates) { bill in
                        Button {
                            if selections.remove(bill.id) == nil { selections.insert(bill.id) }
                        } label: {
                            LedgerPair {
                                ReimbursementExpenseRow(bill: bill)
                            } trailing: {
                                Image(systemName: selections.contains(bill.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(LedgerColor.accent)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(selections.contains(bill.id) ? .isSelected : [])
                        .accessibilityIdentifier("reimbursements.expense.\(bill.id)")
                    }
                }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("新建报销单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saved || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selections.isEmpty)
                }
            }
        }
    }

    private func save() {
        guard !saved else { return }
        do {
            try ReimbursementService().create(title: title, expenseIDs: selections, asOf: LedgerClock.now, in: context)
            saved = true
            model.reload(context: context)
            dismiss()
        } catch let problem { error = problem.localizedDescription }
    }
}

private struct ReimbursementExpenseRow: View {
    let bill: LedgerTransaction

    var body: some View {
        LedgerPair {
            VStack(alignment: .leading, spacing: 4) {
                Text(bill.note.isEmpty ? (bill.category ?? "支出") : bill.note)
                Text(LedgerFormat.date(bill.date)).font(.caption).foregroundStyle(LedgerColor.secondary)
            }
        } trailing: {
            Text(LedgerFormat.money(bill.paidAmount - (bill.refundedAmount ?? 0))).monospacedDigit()
        }
    }
}

struct ReimbursementDetail: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let id: String
    @State private var recording = false
    @State private var confirmClose = false
    @State private var pendingRemoval: LedgerTransaction?
    @State private var confirmRemoveClaim = false
    @State private var error: String?

    private var statement: ReimbursementStatement? { model.reimbursementStatements.first { $0.id == id } }

    var body: some View {
        List {
            if let statement {
                Section {
                    LedgerValueRow(title: "状态", value: statement.isClosed ? "已结清" : (statement.received > 0 ? "部分到账" : "待到账"))
                        .accessibilityIdentifier("reimbursements.status")
                    totalRow("垫付金额", statement.total, id: "total")
                    totalRow("已到账", statement.received, id: "received")
                    totalRow("待到账", statement.pending, id: "pending")
                    if statement.selfPaid > 0 { totalRow("自付金额", statement.selfPaid, id: "selfPaid") }
                    if !statement.isClosed {
                        Button("登记到账") { recording = true }.accessibilityIdentifier("reimbursements.record")
                        Button("手动结清") { confirmClose = true }.accessibilityIdentifier("reimbursements.close")
                    } else if statement.closedAt != nil {
                        Button("重新打开") { update { try ReimbursementService().reopen(id, in: context) } }
                    }
                }
                Section("原支出") {
                    ForEach(statement.expenses) { bill in ReimbursementExpenseRow(bill: bill) }
                }
                Section("到账记录") {
                    if statement.receipts.isEmpty { Text("还没有到账记录").foregroundStyle(LedgerColor.secondary) }
                    ForEach(statement.receipts) { receipt in
                        LedgerPair {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(receipt.account ?? "到账账户")
                                Text(LedgerFormat.date(receipt.date)).font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                        } trailing: {
                            Text("+\(LedgerFormat.money(receipt.amount))").monospacedDigit()
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button("删除", role: .destructive) { pendingRemoval = receipt }
                        }
                    }
                }
                if statement.receipts.isEmpty {
                    Section { Button("移除报销单", role: .destructive) { confirmRemoveClaim = true } }
                }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            } else {
                ContentUnavailableView("找不到报销单", systemImage: "doc")
            }
        }
        .navigationTitle(statement?.title ?? "报销单")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $recording) {
            if let statement { ReimbursementReceiptEditor(model: model, statement: statement) }
        }
        .alert("手动结清？", isPresented: $confirmClose) {
            Button("取消", role: .cancel) {}
            Button("确认结清") { update { try ReimbursementService().close(id, asOf: LedgerClock.now, in: context) } }
        } message: {
            Text("未到账的 \(LedgerFormat.money(statement?.pending ?? 0)) 元将记为自付。")
        }
        .alert("删除到账记录？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { receipt in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                update { try ReimbursementService().removeReceipt(receipt.id, from: id, in: context) }
            }
        } message: { _ in Text("该笔到账对账户余额和支出的影响会撤销。") }
        .alert("移除报销单？", isPresented: $confirmRemoveClaim) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                update {
                    try ReimbursementService().removeUnpaidClaim(id, in: context)
                    dismiss()
                }
            }
        } message: { Text("原支出会回到可加入报销单的清单。") }
    }

    private func totalRow(_ label: String, _ amount: Cents, id: String) -> some View {
        LedgerValueRow(title: label, value: LedgerFormat.money(amount)).accessibilityIdentifier("reimbursements.\(id)")
    }

    private func update(_ operation: () throws -> Void) {
        do {
            try operation()
            error = nil
            model.reload(context: context)
        } catch let problem { error = problem.localizedDescription }
    }
}

private struct ReimbursementReceiptEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    let statement: ReimbursementStatement
    @State private var amount = ""
    @State private var account: String?
    @State private var date = LedgerClock.now
    @State private var error: String?
    @State private var saved = false

    private var parsed: Cents? {
        guard let value = Money.parse(amount), value > 0, value <= statement.pending else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                LedgerValueRow(title: "待到账", value: LedgerFormat.money(statement.pending))
                TextField("到账金额（元）", text: $amount)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("reimbursements.amount")
                Picker("到账账户", selection: $account) {
                    Text("请选择").tag(nil as String?)
                    ForEach(model.accountStates.filter { !$0.isInactive }, id: \.name) { Text($0.name).tag(Optional($0.name)) }
                }
                .ledgerPickerStyle()
                .accessibilityIdentifier("reimbursements.account")
                LedgerDatePicker(title: "到账日期", selection: $date)
                if !amount.isEmpty && parsed == nil {
                    Text("请输入有效金额，最多为待到账金额。").foregroundStyle(LedgerColor.expense)
                }
                if let error { Text(error).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("登记到账")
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
        // 日期选择器只编辑日期，今天的到账按当前时刻生效。
        let recordedAt = calendar.isDate(date, inSameDayAs: now) ? now : calendar.startOfDay(for: date)
        do {
            try ReimbursementService().recordReceipt(claimID: statement.id, amount: parsed, account: account,
                                                     date: recordedAt, asOf: now, in: context)
            saved = true
            model.reload(context: context, now: now)
            dismiss()
        } catch let problem { error = problem.localizedDescription }
    }
}
