import LedgerCore
import LedgerStore
import SwiftUI

struct AccountReconciliationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    let account: String
    @State private var actualText = ""
    @State private var errorMessage: String?
    @State private var didSave = false
    @FocusState private var enteringAmount: Bool

    private var bookBalance: Cents { model.report?.balances[account] ?? 0 }
    private var actualBalance: Cents? { Money.parse(actualText) }
    private var preview: AccountReconciliation? {
        guard let actualBalance else { return nil }
        return AccountReconciliation(bookBalance: bookBalance, actualBalance: actualBalance)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "账面余额", value: LedgerFormat.money(bookBalance))
                        .accessibilityIdentifier("reconcile.book")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("实际余额")
                        TextField("实际余额", text: $actualText, prompt: Text("输入金额（元）"))
                            .keyboardType(.numbersAndPunctuation)
                            .submitLabel(.done)
                            .focused($enteringAmount)
                            .onSubmit { enteringAmount = false }
                            .autocorrectionDisabled()
                            .monospacedDigit()
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("reconcile.actual")
                    }
                } header: {
                    Text(account).textCase(nil)
                } footer: {
                    Text("按账簿的符号输入。欠款用负数表示，最多两位小数。")
                }

                Section {
                    if let preview {
                        LedgerValueRow(title: "差额", value: signedAmount(preview.difference))
                            .accessibilityIdentifier("reconcile.difference")
                        if preview.difference == 0 {
                            Label("余额一致", systemImage: "checkmark.circle")
                                .foregroundStyle(LedgerColor.income)
                        }
                    }
                    if let message = errorMessage ?? inputError {
                        Text(message)
                            .foregroundStyle(LedgerColor.expense)
                            .accessibilityIdentifier("reconcile.error")
                    }
                } footer: {
                    Text("确认后，差额会记为一笔余额调整。")
                }
            }
            .navigationTitle("账户对账")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认校准", action: save)
                        .disabled(didSave || preview == nil || preview?.difference == 0)
                        .accessibilityIdentifier("reconcile.confirm")
                }
            }
            .onChange(of: actualText) { errorMessage = nil }
        }
    }

    private var inputError: String? {
        if actualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if actualBalance == nil { return "请输入有效金额，最多两位小数。" }
        if preview == nil { return "差额超出金额范围。" }
        return nil
    }

    private func signedAmount(_ cents: Cents) -> String {
        let amount = LedgerFormat.money(cents)
        return cents > 0 ? "+" + amount : amount
    }

    private func save() {
        guard !didSave, let preview, preview.difference != 0 else { return }
        let now = LedgerClock.now
        do {
            try AccountReconciliationService().apply(preview, to: account, asOf: now, in: context)
            didSave = true
            model.reload(context: context, now: now)
            dismiss()
        } catch AccountReconciliationService.CalibrationError.balanceChanged {
            model.reload(context: context, now: now)
            errorMessage = AccountReconciliationService.CalibrationError.balanceChanged.localizedDescription
        } catch {
            errorMessage = "保存失败。\(error.localizedDescription)"
        }
    }
}
