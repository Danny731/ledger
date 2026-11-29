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

    var body: some View {
        let plan = InstallmentLedger.plans(model.transactions).first { $0.id == purchaseID }
        List {
            if let plan {
                let pending = plan.pending(asOf: model.now)
                Section {
                    LedgerValueRow(title: "购买本金", value: LedgerFormat.money(plan.purchase.amount))
                    LedgerValueRow(title: "待还本金", value: LedgerFormat.money(pending.reduce(0) { $0 + $1.amount }))
                    LedgerValueRow(title: "待还手续费", value: LedgerFormat.money(pending.reduce(0) { $0 + $1.fee }))
                    LedgerValueRow(title: "剩余期数", value: "\(pending.count) 期")
                        .accessibilityIdentifier("installments.remaining")
                    if let next = pending.min(by: { $0.effectiveDate < $1.effectiveDate }) {
                        LedgerValueRow(title: "下次还款", value: LedgerFormat.date(next.effectiveDate))
                            .accessibilityIdentifier("installments.next")
                    }
                    Button("查看原支出") { editing = plan.purchase }
                        .accessibilityIdentifier("installments.purchase")
                } footer: {
                    Text("点按未登记的待还期，关联已入账的信用卡还款。")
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
                    Text("已关联信用卡还款").font(.caption).foregroundStyle(LedgerColor.secondary)
                } else if bill.isPending(asOf: now) && bill.installmentPurchaseID != nil {
                    Text("关联信用卡还款").font(.caption).foregroundStyle(LedgerColor.accent)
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
    @State private var bills: [LedgerTransaction] = []
    @State private var selectedID: String?
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let linked = bills.first { $0.id == period.installmentPaymentID }
        let candidates = InstallmentLedger.paymentCandidates(for: period, in: bills, asOf: LedgerClock.now)
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "计划还款日", value: LedgerFormat.date(period.effectiveDate))
                    LedgerValueRow(title: "本期金额", value: LedgerFormat.money(period.paidAmount))
                    if let destination = period.toAccount {
                        LedgerValueRow(title: "还入账户", value: destination)
                    }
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
                do {
                    bills = try LibraryService().loadTransactions(from: context)
                } catch {
                    self.error = error.localizedDescription
                }
            }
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
