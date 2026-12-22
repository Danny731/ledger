import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

struct InstallmentsView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    @State private var editing: LedgerTransaction?

    var body: some View {
        let plans = InstallmentLedger.plans(model.transactions)
        let active = plans.filter { !$0.pending(asOf: model.now).isEmpty }
        let legacy = InstallmentLedger.legacyRepayments(model.transactions)
        List {
            if plans.isEmpty && legacy.isEmpty {
                ContentUnavailableView("还没有分期", systemImage: "calendar",
                                       description: Text("在「记一笔」选择负债账户后，可以为支出设置分期。"))
            } else {
                group("待还", plans: active)
                group("已入账", plans: plans.filter { $0.pending(asOf: model.now).isEmpty })
                if !legacy.isEmpty {
                    Section {
                        ForEach(legacy) { bill in
                            Button { editing = bill } label: {
                                InstallmentPeriodRow(bill: bill, title: bill.note, now: model.now)
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        Text("历史排期")
                    } footer: {
                        Text("早期排期可逐笔查看。这些账单缺少原支出的关联信息。")
                    }
                }
            }
        }
        .navigationTitle("分期管理")
        .sheet(item: $editing) { bill in
            TransactionForm(mode: .edit(bill)) { model.reload(context: context) }
        }
    }

    @ViewBuilder private func group(_ title: String, plans: [InstallmentPlan]) -> some View {
        if !plans.isEmpty {
            Section(title) {
                ForEach(plans) { plan in
                    let pending = plan.pending(asOf: model.now)
                    NavigationLink {
                        InstallmentDetailView(model: model, purchaseID: plan.id)
                    } label: {
                        LedgerPair {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.purchase.note.isEmpty ? (plan.purchase.category ?? "分期支出") : plan.purchase.note)
                                Text("\(plan.repayments.count - pending.count)/\(plan.repayments.count) 期已入账")
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                        } trailing: {
                            Text(LedgerFormat.money(pending.reduce(0) { $0 + $1.paidAmount }))
                                .monospacedDigit()
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("installments.plan.\(plan.id)")
                }
            }
        }
    }
}

private struct InstallmentDetailView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    let purchaseID: String
    @State private var editing: LedgerTransaction?
    @State private var billingPeriod: LedgerTransaction?

    var body: some View {
        let plan = InstallmentLedger.plans(model.transactions).first { $0.id == purchaseID }
        List {
            if let plan {
                let pending = plan.pending(asOf: model.now)
                let billedPending = pending.filter { $0.installmentBilledDate != nil }
                    .reduce(0) { $0 + $1.paidAmount }
                let nextUnbilled = plan.repayments.first {
                    $0.isInstallmentSchedule && $0.installmentBilledDate == nil && $0.installmentPaymentID == nil
                }
                Section {
                    LedgerValueRow(title: "购买本金", value: LedgerFormat.money(plan.purchase.amount))
                    LedgerValueRow(title: "待还本金", value: LedgerFormat.money(pending.reduce(0) { $0 + $1.amount }))
                    LedgerValueRow(title: "待还手续费", value: LedgerFormat.money(pending.reduce(0) { $0 + $1.fee }))
                    if billedPending > 0 {
                        LedgerValueRow(title: "已计入待还", value: LedgerFormat.money(billedPending))
                    }
                    LedgerValueRow(title: "剩余期数", value: "\(pending.count) 期")
                        .accessibilityIdentifier("installments.remaining")
                    if let next = pending.min(by: { $0.effectiveDate < $1.effectiveDate }) {
                        LedgerValueRow(title: "下次还款", value: LedgerFormat.date(next.effectiveDate))
                            .accessibilityIdentifier("installments.next")
                    }
                    if let nextUnbilled {
                        Button("计入下一期账单") {
                            billingPeriod = nextUnbilled
                        }
                        .accessibilityIdentifier("installments.billNext")
                    }
                    Button("查看原支出") { editing = plan.purchase }
                        .accessibilityIdentifier("installments.purchase")
                } footer: {
                    Text("点按未登记的待还期，可计入信用卡账单或关联已入账的信用卡还款。")
                }
                Section("还款排期") {
                    ForEach(plan.repayments) { bill in
                        Button { editing = bill } label: {
                            InstallmentPeriodRow(bill: bill, title: bill.note.isEmpty ? "分期还款" : bill.note, now: model.now)
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("installments.period.\(bill.id)")
                    }
                }
            } else {
                ContentUnavailableView("找不到分期计划", systemImage: "calendar")
            }
        }
        .navigationTitle("分期详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { bill in
            TransactionForm(mode: .edit(bill)) { model.reload(context: context) }
        }
        .sheet(item: $billingPeriod) { period in
            InstallmentBillDateSheet(period: period) { model.reload(context: context) }
        }
    }
}

private struct InstallmentBillDateSheet: View {
    let period: LedgerTransaction
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.ledgerToast) private var showToast
    @State private var billedDate = LedgerClock.now
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "分期期数", value: period.note.isEmpty ? "分期还款" : period.note)
                    LedgerValueRow(title: "本期金额", value: LedgerFormat.money(period.paidAmount))
                    LedgerDatePicker(title: "计入日期", selection: $billedDate)
                } footer: {
                    Text("按计入日期归入对应信用卡账期的预估未出账单或已出账估算。")
                }
                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle("计入信用卡账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认计入") {
                        guard !saved else { return }
                        do {
                            try EditingService().setInstallmentBilledDate(period.id, date: billedDate, into: context)
                            saved = true
                            showToast("已计入信用卡账单")
                            onSaved()
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .disabled(saved)
                    .accessibilityIdentifier("installments.billSheet.confirm")
                }
            }
        }
    }
}

private struct InstallmentPeriodRow: View {
    let bill: LedgerTransaction
    let title: String
    let now: Date

    var body: some View {
        LedgerPair {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text("\(LedgerFormat.date(bill.effectiveDate)) · \(bill.isPending(asOf: now) ? "待还" : "已入账")")
                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                if bill.installmentPaymentID != nil {
                    if let billed = bill.installmentBilledDate {
                        Text("已于 \(LedgerFormat.date(billed, pattern: "M月d日")) 计入账单 · 已关联信用卡还款")
                            .font(.caption).foregroundStyle(LedgerColor.secondary)
                    } else {
                        Text("已关联信用卡还款").font(.caption).foregroundStyle(LedgerColor.secondary)
                    }
                } else if let billed = bill.installmentBilledDate {
                    Text("已于 \(LedgerFormat.date(billed, pattern: "M月d日")) 计入账单 · 关联信用卡还款")
                        .font(.caption).foregroundStyle(LedgerColor.accent)
                } else if bill.isPending(asOf: now) && bill.installmentPurchaseID != nil {
                    Text("待计入账单 · 关联信用卡还款").font(.caption).foregroundStyle(LedgerColor.secondary)
                } else if let account = bill.account, let to = bill.toAccount {
                    Text("\(account) → \(to)").font(.caption).foregroundStyle(LedgerColor.secondary)
                }
            }
        } trailing: {
            Text(LedgerFormat.money(bill.paidAmount)).monospacedDigit()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct InstallmentPaymentSheet: View {
    let period: LedgerTransaction
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.ledgerToast) private var showToast
    @State private var bills: [LedgerTransaction] = []
    @State private var selectedID: String?
    @State private var billedDate: Date
    @State private var editingAmount = false
    @State private var error: String?
    @State private var saved = false

    init(period: LedgerTransaction, onSaved: @escaping () -> Void) {
        self.period = period
        self.onSaved = onSaved
        _billedDate = State(initialValue: period.installmentBilledDate ?? LedgerClock.now)
    }

    var body: some View {
        let current = bills.first { $0.id == period.id } ?? period
        let linked = bills.first { $0.id == current.installmentPaymentID }
        let candidates = InstallmentLedger.paymentCandidates(for: current, in: bills, asOf: LedgerClock.now)
        let hasSubsequentUnbilled: Bool = {
            guard let plan = InstallmentLedger.plans(bills).first(where: { $0.id == current.installmentPurchaseID }),
                  let index = plan.repayments.firstIndex(where: { $0.id == current.id }) else { return false }
            return plan.repayments.dropFirst(index + 1).contains {
                $0.isInstallmentSchedule && $0.installmentBilledDate == nil && $0.installmentPaymentID == nil
            }
        }()
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "计划还款日", value: LedgerFormat.date(current.effectiveDate))
                    LedgerValueRow(title: "本期金额", value: LedgerFormat.money(current.paidAmount))
                    if let destination = current.toAccount {
                        LedgerValueRow(title: "还入账户", value: destination)
                    }
                    Button("修改本期金额") { editingAmount = true }
                        .disabled(saved)
                        .accessibilityIdentifier("installments.amount.edit")
                }
                Section {
                    LedgerDatePicker(title: "计入日期", selection: $billedDate)
                    if let existing = current.installmentBilledDate {
                        Button("更新计入日期") { bill(on: billedDate) }
                            .disabled(saved || LedgerFormat.calendar.isDate(existing, inSameDayAs: billedDate))
                        if linked == nil {
                            Button("撤回计入账单", role: .destructive) { bill(on: nil) }
                                .disabled(saved)
                                .accessibilityIdentifier("installments.bill.clear")
                        }
                    } else {
                        Button("计入信用卡账单") { bill(on: billedDate) }
                            .disabled(saved)
                            .accessibilityIdentifier("installments.bill.confirm")
                    }
                } header: {
                    Text("信用卡账单")
                } footer: {
                    Text(current.installmentBilledDate == nil
                        ? "未计入账单的分期不会进入预估未出账单。"
                        : "已按计入日期纳入对应账期的账单估算。")
                }
                if let linked {
                    Section("已关联的信用卡还款") {
                        TransactionRow(transaction: linked)
                        Button("解除关联", role: .destructive) { save(paymentID: nil) }
                            .disabled(saved)
                    }
                } else {
                    Section("选择信用卡还款") {
                        if candidates.isEmpty {
                            Text("暂无金额足够的已入账还款。统一还卡后，先在账单中记录实际还款。")
                                .foregroundStyle(LedgerColor.secondary)
                        }
                        ForEach(candidates) { bill in
                            Button {
                                selectedID = bill.id
                            } label: {
                                LedgerPair {
                                    TransactionRow(transaction: bill)
                                } trailing: {
                                    Image(systemName: selectedID == bill.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(LedgerColor.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedID == bill.id ? .isSelected : [])
                            .accessibilityIdentifier("installments.payment.candidate.\(bill.id)")
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle("关联信用卡还款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(linked == nil ? "取消" : "关闭") { dismiss() } }
                if linked == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确认关联") {
                            if let selectedID { save(paymentID: selectedID) }
                        }
                        .disabled(selectedID == nil || saved)
                    }
                }
            }
            .task {
                reloadBills()
            }
            .sheet(isPresented: $editingAmount) {
                InstallmentAmountSheet(period: current, hasSubsequentUnbilled: hasSubsequentUnbilled) {
                    reloadBills()
                    if let selectedID {
                        let refreshed = bills.first { $0.id == period.id } ?? period
                        let validIDs = Set(InstallmentLedger.paymentCandidates(for: refreshed, in: bills, asOf: LedgerClock.now).map(\.id))
                        if !validIDs.contains(selectedID) {
                            self.selectedID = nil
                        }
                    }
                    onSaved()
                }
            }
        }
    }

    private func reloadBills() {
        do {
            bills = try LibraryService().loadTransactions(from: context)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func bill(on date: Date?) {
        guard !saved else { return }
        do {
            try EditingService().setInstallmentBilledDate(period.id, date: date, into: context)
            saved = true
            showToast(date == nil ? "已撤回计入账单" : "已计入信用卡账单")
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(paymentID: String?) {
        guard !saved else { return }
        do {
            let editing = EditingService()
            if let paymentID {
                try editing.linkInstallmentPayment(period.id, to: paymentID, asOf: LedgerClock.now, into: context)
            } else {
                try editing.unlinkInstallmentPayment(period.id, into: context)
            }
            saved = true
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct InstallmentAmountSheet: View {
    let period: LedgerTransaction
    let hasSubsequentUnbilled: Bool
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.ledgerToast) private var showToast
    @State private var principalText: String
    @State private var feeText: String
    @State private var applyToSubsequentUnbilled = false
    @State private var error: String?
    @State private var saved = false

    init(period: LedgerTransaction, hasSubsequentUnbilled: Bool, onSaved: @escaping () -> Void) {
        self.period = period
        self.hasSubsequentUnbilled = hasSubsequentUnbilled
        self.onSaved = onSaved
        _principalText = State(initialValue: Money.format(period.amount))
        _feeText = State(initialValue: period.fee == 0 ? "" : Money.format(period.fee))
    }

    private var parsedPrincipal: Cents? {
        Money.parse(principalText).flatMap { $0 >= 0 ? $0 : nil }
    }

    private var parsedFee: Cents? {
        feeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? 0
            : Money.parse(feeText).flatMap { $0 >= 0 ? $0 : nil }
    }

    private var previewTotal: Cents? {
        guard let principal = parsedPrincipal, let fee = parsedFee else { return nil }
        let (total, overflow) = principal.addingReportingOverflow(fee)
        return overflow || total < 0 ? nil : total
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("本期金额") {
                    LedgerPair {
                        Text("本金")
                    } trailing: {
                        TextField("0.00", text: $principalText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("installments.amount.principal")
                    }
                    LedgerPair {
                        Text("手续费")
                    } trailing: {
                        TextField("0.00（可选）", text: $feeText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("installments.amount.fee")
                    }
                    if let previewTotal {
                        LedgerValueRow(title: "本期合计", value: LedgerFormat.money(previewTotal))
                    }
                }

                if hasSubsequentUnbilled {
                    Section {
                        Toggle("同步到后续未计入的各期", isOn: $applyToSubsequentUnbilled)
                            .accessibilityIdentifier("installments.amount.applySubsequent")
                    } footer: {
                        Text("只更新排期在当前期之后、尚未计入账单且未关联还款的各期，不影响原消费记录。")
                    }
                }

                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle("修改本期金额")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(previewTotal == nil || saved)
                        .accessibilityIdentifier("installments.amount.save")
                }
            }
        }
    }

    private func save() {
        guard !saved, let principal = parsedPrincipal, let fee = parsedFee else { return }
        do {
            try EditingService().updateInstallmentPeriodAmount(
                period.id,
                amount: principal,
                fee: fee,
                applyToSubsequentUnbilled: hasSubsequentUnbilled && applyToSubsequentUnbilled,
                into: context
            )
            saved = true
            showToast("已更新分期金额")
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
