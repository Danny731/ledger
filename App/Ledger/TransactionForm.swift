import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 记一笔 / 编辑账单。M5：全部类型（含退款、借出、借入）、标签、报销。
struct TransactionForm: View {
    enum Mode {
        case create
        case repeatEntry(LedgerTransaction)
        case edit(LedgerTransaction)
    }

    struct CategoryChoice: Identifiable, Hashable {
        let flow: CategoryFlow
        let name: String
        let subcategories: [String]
        var id: String { "\(flow.rawValue)/\(name)" }
    }

    struct QuickDraft: Codable, Equatable {
        let kind: TransactionKind
        let amount: String
        let fee: String
        let date: Date
        let category: String?
        let subcategory: String?
        let note: String
        let tags: String
        let account: String?
        let toAccount: String?
        let excludedFromStats: Bool
        let excludedFromBudget: Bool
        let reimbursable: Bool
        let refundTargetID: String?
        let installmentEnabled: Bool
        let installmentCount: String
        let installmentFee: String
        let installmentBillFirstPeriod: Bool?
        var advance: AdvanceOptions?
        var adjustment: PaymentAdjustment?
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.categoryIcons) private var categoryIcons
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let mode: Mode
    var presetAccount: String?
    var presetForeignExpense: ForeignExpense?
    /// 预填的退款目标（从账单列表的「退款」动作进入时提供）。
    var presetRefundTarget: LedgerTransaction?
    var presetReimbursable = false
    var restoredQuickDraft: QuickDraft?
    var onQuickDraftChanged: ((QuickDraft?) -> Void)?
    var onSaved: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.ledgerToast) private var showToast
    @State private var kind: TransactionKind = .expense
    @State private var amountText = ""
    @State private var adjustment: PaymentAdjustment?
    @State private var adjustmentMethod: PaymentAdjustment.Method?
    @State private var date = LedgerClock.now
    @State private var category: String?
    @State private var subcategory: String?
    @State private var choosingSubcategory: CategoryChoice?
    @State private var note = ""
    @State private var tagsText = ""
    @State private var account: String?
    @State private var toAccount: String?
    @State private var choosingAccount: AccountSide?
    @State private var repaymentBanks: [String: AccountBank] = [:]
    @ScaledMetric(relativeTo: .body) private var compactBadgeSize = 24.0
    private enum AccountSide: String, Identifiable {
        case source, destination
        var id: Self { self }
    }
    @State private var excludedFromStats = false
    @State private var excludedFromBudget = false
    @State private var reimbursable = false
    @State private var refundTarget: LedgerTransaction?
    @State private var showRefundPicker = false
    @State private var advance: AdvanceOptions?
    @State private var showAdvance = false
    @State private var installmentEnabled = false
    @State private var installmentCountText = "3"
    @State private var installmentFeeText = ""
    @State private var installmentBillFirstPeriod = true
    @State private var accountStates: [AccountState] = []
    @State private var categories: [CategoryChoice] = []
    @State private var allTransactions: [LedgerTransaction] = []
    @State private var validationMessage: String?
    @State private var moreExpanded = false
    @State private var keypadExpanded = true
    @State private var loaded = false
    @State private var didSave = false
    @State private var showQuickDateSheet = false
    @State private var initialQuickDraft: QuickDraft?
    private enum Field: Hashable { case amount, note, tags, installmentFee }
    @FocusState private var focusedField: Field?
    @AppStorage("lastTransactionAccount") private var lastAccount = ""

    private var editableKinds: [TransactionKind] {
        [.expense, .income, .transfer, .repayment, .refund, .lend, .borrow]
    }

    private var isTransferLike: Bool {
        kind == .transfer || kind == .repayment || kind == .openingBalance || kind == .adjustment
    }

    private var canInstallment: Bool {
        original == nil && kind == .expense && account.map { isLiability($0) } == true
    }

    private func isLiability(_ name: String) -> Bool {
        accountStates.first { $0.name == name }?.isLiability ?? false
    }

    private var parsedAmount: Cents? { AmountExpression.evaluate(amountText) }

    private var supportsAdjustment: Bool {
        kind.supportsPaymentAdjustment && foreignExpense == nil
            && !(isTransferLike && original?.kind == kind && account == nil && original?.account == nil)
    }

    private var parsedFee: Cents? {
        guard supportsAdjustment else { return original?.kind == kind ? original?.fee : 0 }
        guard let adjustment else { return 0 }
        guard let amount = parsedAmount else { return nil }
        return adjustment.fee(for: amount)
    }

    private var debit: Cents? {
        guard let amount = parsedAmount, let fee = parsedFee else { return nil }
        return PaymentAdjustment.debit(amount: amount, fee: fee)
    }

    @ViewBuilder private var adjustmentControls: some View {
        if supportsAdjustment && (!amountText.isEmpty || adjustment != nil) {
            PaymentAdjustmentBar(amount: parsedAmount, fee: parsedFee, debit: debit,
                                 locked: original?.advanceAmount != nil, isSet: adjustment != nil) { method in
                focusedField = nil
                if let method { adjustmentMethod = method }
                else { adjustment = nil }
            }
        }
    }


    private var original: LedgerTransaction? {
        if case .edit(let transaction) = mode { return transaction }
        return nil
    }
    private var foreignExpense: ForeignExpense? { presetForeignExpense ?? original?.foreignExpense }
    private var isQuickEntry: Bool {
        if case .create = mode { return presetRefundTarget == nil && presetForeignExpense == nil }
        return false
    }
    private var supportsKeypad: Bool {
        typeSize <= .large && verticalSizeClass != .compact
    }
    private var usesAmountDock: Bool {
        isQuickEntry && !typeSize.isAccessibilitySize && verticalSizeClass != .compact
    }
    private var canSave: Bool { inputHint == nil && !didSave }
    private var linksRefund: Bool { original == nil && kind == .refund }
    private var isInstallmentRepayment: Bool { original?.installmentPurchaseID != nil }
    private var isInstallmentPurchase: Bool {
        guard let original, original.kind == .expense else { return false }
        return allTransactions.contains { $0.installmentPurchaseID == original.id }
    }
    private var selectableAccountNames: [String] { TransactionEntryPolicy.accountNames(accountStates, original: original) }

    private var quickDraft: QuickDraft? {
        guard onQuickDraftChanged != nil else { return nil }
        return QuickDraft(kind: kind, amount: amountText, fee: parsedFee.map(Money.format) ?? "", date: date, category: category,
                          subcategory: subcategory, note: note, tags: tagsText, account: account,
                          toAccount: toAccount, excludedFromStats: excludedFromStats, excludedFromBudget: excludedFromBudget,
                          reimbursable: reimbursable, refundTargetID: refundTarget?.id,
                          installmentEnabled: installmentEnabled, installmentCount: installmentCountText,
                          installmentFee: installmentFeeText,
                          installmentBillFirstPeriod: installmentBillFirstPeriod, advance: advance, adjustment: adjustment)
    }

    private var advanceTotal: Cents {
        guard let amount = parsedAmount, let fee = parsedFee else { return 0 }
        let (paid, overflow) = amount.addingReportingOverflow(fee)
        let refunded = original?.refundedAmount ?? 0
        return !overflow && paid > refunded ? paid - refunded : 0
    }

    private var advanceDue: Cents? { advance?.receivable(total: advanceTotal) }
    private var canMarkAdvance: Bool {
        guard kind == .expense, !reimbursable else { return false }
        return original.map { AdvanceLedger.canMark($0, asOf: LedgerClock.now) } ?? true
    }

    @ViewBuilder private var advanceButton: some View {
        if canMarkAdvance {
            Button {
                focusedField = nil
                showAdvance = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.2").accessibilityHidden(true)
                    if let due = advanceDue {
                        Text("垫付 ¥" + LedgerFormat.money(due)).monospacedDigit()
                    } else { Text("垫付") }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(LedgerColor.accent.opacity(advance == nil ? 0.06 : 0.15), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .foregroundStyle(LedgerColor.accent)
            .disabled(advanceTotal == 0 && advance == nil)
            .accessibilityIdentifier("transaction.advance")
        }
    }

    private var inputHint: String? {
        guard let amount = parsedAmount, amount >= 0 else { return "请输入金额，最多两位小数。" }
        if foreignExpense != nil && amount <= 0 { return "请输入实际人民币扣款。" }
        if supportsAdjustment {
            guard let fee = parsedFee, let debit else { return "实际扣款超出可记账范围。" }
            if debit < 0 && !(original?.kind == kind && original?.amount == amount && original?.fee == fee) {
                return "优惠不能超过原金额。"
            }
        }
        if advance != nil && LedgerFormat.calendar.startOfDay(for: date) > LedgerClock.now {
            return "垫付日期不能晚于今天。"
        }
        if advance != nil && (!canMarkAdvance || advanceDue == nil) { return "请核对垫付金额和实付金额。" }
        if linksRefund {
            guard let target = refundTarget else { return "请选择要退款的支出。" }
            guard !TransactionEntryPolicy.eligibleRefunds([target], accounts: accountStates, asOf: LedgerClock.now).isEmpty else {
                return "这笔支出尚未生效、已退满或没有有效退款账户。"
            }
            return amount <= target.refundableAmount ? nil : "退款金额超过剩余可退金额。"
        }
        if let hint = TransactionEntryPolicy.accountHint(kind: kind, account: account, toAccount: toAccount, original: original) { return hint }
        if installmentEnabled && canInstallment {
            guard let count = Int(installmentCountText), count > 0 else { return "请选择分期期数。" }
            guard installmentFeeText.isEmpty || (Money.parse(installmentFeeText).map { $0 >= 0 } == true) else {
                return "请输入有效的每期手续费。"
            }
        }
        return nil
    }

    var body: some View {
        if let original, original.installmentPurchaseID != nil,
           original.isInstallmentSchedule || original.isPending(asOf: LedgerClock.now) {
            InstallmentPaymentSheet(period: original, onSaved: onSaved)
        } else {
            transactionForm
        }
    }

    private var transactionForm: some View {
        NavigationStack {
            Form {
                if foreignExpense == nil {
                    Group {
                        if typeSize.isAccessibilitySize {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) { kindControls }
                        } else {
                            HStack(spacing: 8) { kindControls }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .disabled(isInstallmentRepayment || isInstallmentPurchase || original?.advanceAmount != nil || original?.pendingOrderID != nil)
                }
                if let foreignExpense {
                    Section("外币消费") { ForeignExpenseSummary(expense: foreignExpense) }
                }

                if isQuickEntry {
                    categorySection
                }
                if !usesAmountDock {
                    Section {
                        if isQuickEntry, categoryFlow != nil { categorySummary }
                        if foreignExpense != nil { Text("实际人民币扣款").font(.subheadline) }
                        HStack {
                            if supportsAdjustment && isTransferLike {
                                Text(PaymentAdjustment.principalTitle(for: kind)).font(.subheadline)
                            }
                            amountField
                            Text("元").foregroundStyle(LedgerColor.secondary)
                        }
                        adjustmentControls
                    }
                }

                if linksRefund {
                    Section {
                        if let target = refundTarget {
                            RefundTargetSummary(transaction: target)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("refund.selected")
                        } else {
                            Button("选择要退款的支出…") { showRefundPicker = true }
                                .accessibilityIdentifier("refund.chooseTarget")
                        }
                        if let target = refundTarget, let amount = parsedAmount {
                            let remaining = target.refundableAmount
                            if amount > remaining {
                                Text("超过可退金额（\(LedgerFormat.money(remaining))）").font(.footnote).foregroundStyle(LedgerColor.expense)
                            }
                        }
                    } header: {
                        HStack {
                            Text("退款对象")
                            Spacer()
                            if refundTarget != nil {
                                Button("换一笔") { showRefundPicker = true }
                                    .ledgerTapTarget()
                            }
                        }
                    }
                } else if !usesAmountDock {
                    Section {
                        accountButton(.source)
                            .disabled(isInstallmentPurchase || original?.advanceAmount != nil)
                        advanceButton
                        if let original, original.advanceAmount != nil {
                            Text("已标记垫付。请在「工具 → 垫付管理」登记收回或取消垫付。")
                                .font(.footnote).foregroundStyle(LedgerColor.secondary)
                        }
                        if let original, original.pendingOrderID != nil {
                            Text("已关联待付订单。如需删除或解除关联，请前往「工具 → 待付订单」。")
                                .font(.footnote).foregroundStyle(LedgerColor.secondary)
                        }
                        if isTransferLike {
                            accountButton(.destination)
                                .disabled(isInstallmentRepayment)
                        }
                        if kind == .refund {
                            Text("编辑退款流水不会自动更改原支出的已退金额，请核对原支出。")
                                .font(.footnote).foregroundStyle(LedgerColor.secondary)
                        }
                    }
                    if !isQuickEntry { categorySection }
                }

                Section {
                    if !usesAmountDock { noteField }
                    LedgerDatePicker(title: "日期", selection: $date, usesDateEditor: true)
                        .disabled(original?.advanceAmount != nil)
                }
                Section {
                    DisclosureGroup("更多选项", isExpanded: $moreExpanded) {
                        TextField("标签（空格或逗号分隔）", text: $tagsText, prompt: Text("标签（空格或逗号分隔）").foregroundStyle(LedgerColor.secondary))
                            .focused($focusedField, equals: .tags)
                        Toggle("不计收支", isOn: $excludedFromStats)
                        Toggle("不计预算", isOn: $excludedFromBudget)
                        if kind == .expense {
                            Toggle("报销", isOn: $reimbursable)
                                .disabled(advance != nil || original?.advanceAmount != nil)
                        }
                    }
                    .accessibilityIdentifier("transaction.more")
                }
                if canInstallment {
                    Section {
                        Toggle("分期", isOn: $installmentEnabled)
                        if installmentEnabled {
                            Picker("期数", selection: $installmentCountText) {
                                ForEach([3, 6, 12, 24], id: \.self) { count in
                                    Text("\(count) 期").tag(String(count))
                                }
                            }
                            .ledgerPickerStyle()
                            HStack {
                                TextField("每期手续费", text: $installmentFeeText, prompt: Text("每期手续费").foregroundStyle(LedgerColor.secondary))
                                    .focused($focusedField, equals: .installmentFee)
                                    .keyboardType(.decimalPad)
                                Text("元").foregroundStyle(LedgerColor.secondary)
                            }
                            if let amount = parsedAmount, let count = Int(installmentCountText), count > 0 {
                                let base = amount / count
                                let extra = amount % count
                                Text("首期 \(LedgerFormat.money(base + extra))，之后每期 \(LedgerFormat.money(base))（不含手续费）")
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                            Toggle("首期立即计入账单", isOn: $installmentBillFirstPeriod)
                                .accessibilityIdentifier("transaction.installment.billFirst")
                        }
                    } header: {
                        Text("分期")
                    } footer: {
                        Text("购买当天全额入账。每期可在信用卡详情或分期管理中计入账单并关联还款。")
                    }
                }
                if !usesAmountDock, let inputHint {
                    Section { Text(inputHint).font(.footnote).foregroundStyle(LedgerColor.secondary) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsAmountDock {
                    quickAmountDock
                } else if focusedField != nil {
                    HStack {
                        Spacer()
                        keyboardDone
                    }
                    .padding(.horizontal)
                    .background(.bar)
                }
            }
            .navigationTitle(modeTitle)
            .navigationBarTitleDisplayMode(.inline)
            .alert("保存失败", isPresented: Binding(
                get: { validationMessage != nil },
                set: { if !$0 { validationMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(validationMessage ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !showsAmountDock {
                        Button("保存") { save() }.disabled(!canSave)
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                load()
                initialQuickDraft = restoredQuickDraft == nil ? quickDraft : nil
                loaded = true
                if original == nil && !isQuickEntry { focusedField = .amount }
            }
            .onChange(of: quickDraft) { _, draft in
                guard loaded, !didSave else { return }
                onQuickDraftChanged?(draft == initialQuickDraft ? nil : draft)
            }
            .onChange(of: account) { _, new in
                if !canInstallment { installmentEnabled = false }
                if toAccount == new { toAccount = nil }
            }
            .sheet(item: $adjustmentMethod) { method in
                if let amount = parsedAmount {
                    PaymentAdjustmentEditor(kind: kind, amount: amount, payer: account, recipient: toAccount,
                                            currentFee: parsedFee, method: method) { adjustment = $0 }
                }
            }
            .sheet(isPresented: $showAdvance) {
                AdvanceSetup(total: advanceTotal, canClear: advance != nil, options: advance ?? AdvanceOptions()) { value, _ in
                    advance = value
                }
            }
            .sheet(isPresented: $showRefundPicker) {
                RefundTargetPicker(transactions: refundableExpenses) { target in
                    refundTarget = target
                    if account == nil { account = target.account }
                }
            }
            .sheet(item: $choosingAccount) { side in
                let allowed = Set(selectableAccountNames)
                TransactionAccountSheet(
                    title: accountTitle(side),
                    accounts: accountStates.filter { allowed.contains($0.name) && (side == .source || $0.name != account) },
                    repaymentBanks: repaymentBanks,
                    selection: side == .source ? account : toAccount
                ) { name in
                    if side == .source { account = name } else { toAccount = name }
                    choosingAccount = nil
                }
            }
            .sheet(item: $choosingSubcategory) { choice in
                TransactionSubcategorySheet(
                    choice: choice, selection: category == choice.name ? subcategory : nil
                ) { child in
                    category = choice.name
                    subcategory = child
                    choosingSubcategory = nil
                }
            }
            .sheet(isPresented: $showQuickDateSheet) {
                NavigationStack {
                    Form {
                        if typeSize.isAccessibilitySize {
                            DatePicker("选择日期", selection: $date, displayedComponents: .date)
                                .datePickerStyle(.wheel)
                                .labelsHidden()
                        } else {
                            DatePicker("选择日期", selection: $date, displayedComponents: .date)
                                .datePickerStyle(.graphical)
                                .labelsHidden()
                        }
                    }
                    .navigationTitle("选择日期")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showQuickDateSheet = false }
                        }
                    }
                }
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            }
            .sensoryFeedback(.success, trigger: didSave)
            .sensoryFeedback(.error, trigger: validationMessage != nil)
        }
    }

    private var amountField: some View {
        TextField(kind == .refund ? "退款金额" : "金额", text: $amountText,
                  prompt: Text(isQuickEntry ? "0.00" : (kind == .refund ? "退款金额" : "金额"))
                    .foregroundStyle(LedgerColor.secondary))
            .keyboardType(.decimalPad)
            .font(typeSize.isAccessibilitySize ? .title3.weight(.semibold) : .largeTitle.weight(.semibold))
            .monospacedDigit()
            .focused($focusedField, equals: .amount)
            .accessibilityIdentifier("transaction.amount")
            .disabled(isInstallmentRepayment || isInstallmentPurchase || original?.advanceAmount != nil)
    }

    private var showsAmountDock: Bool {
        usesAmountDock && (focusedField == nil || focusedField == .amount || focusedField == .note)
    }

    private var noteField: some View {
        TextField("备注（可选）", text: $note,
                  prompt: Text("备注（可选）").foregroundStyle(LedgerColor.secondary),
                  axis: usesAmountDock ? .vertical : .horizontal)
            .lineLimit(focusedField == .note ? 1...3 : 1...1)
            .focused($focusedField, equals: .note)
            .accessibilityIdentifier("transaction.note")
    }

    private var keyboardDone: some View {
        Button("完成") { focusedField = nil }
            .ledgerTapTarget()
            .accessibilityIdentifier("transaction.dismissKeyboard")
    }

    private var categorySummary: some View {
        Text([category ?? "未分类", subcategory].compactMap { $0 }.joined(separator: " › "))
            .font(.footnote)
            .foregroundStyle(LedgerColor.secondary)
            .accessibilityIdentifier("transaction.categorySummary")
    }

    private var quickAmountDock: some View {
        VStack(spacing: 6) {
            if !linksRefund {
                HStack(spacing: 8) {
                    accountButton(.source, compact: true)
                    advanceButton
                    if isTransferLike { accountButton(.destination, compact: true) }
                }
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "pencil")
                        .foregroundStyle(LedgerColor.secondary)
                        .accessibilityHidden(true)
                    noteField.frame(minHeight: 44)
                }
                .font(.subheadline)
                .padding(.horizontal, 10)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                if focusedField == .note {
                    keyboardDone
                } else {
                    quickDateMenu
                }
            }
            LedgerPair {
                HStack(alignment: .center, spacing: 8) {
                    if supportsKeypad && focusedField == nil {
                        Button {
                            keypadExpanded.toggle()
                        } label: {
                            Image(systemName: keypadExpanded ? "chevron.down" : "keyboard")
                                .ledgerTapTarget()
                        }
                        .accessibilityLabel(keypadExpanded ? "收起数字键盘" : "展开数字键盘")
                        .accessibilityIdentifier("transaction.keypad.toggle")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if categoryFlow != nil {
                                categorySummary.lineLimit(2)
                            } else if supportsAdjustment {
                                Text(PaymentAdjustment.principalTitle(for: kind))
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                            if AmountExpression.hasOperator(amountText), let evaluated = parsedAmount {
                                Text("= ¥\(LedgerFormat.money(evaluated))")
                                    .font(.footnote.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(LedgerColor.accent)
                                    .accessibilityIdentifier("transaction.evaluatedAmount")
                            }
                        }
                        HStack(spacing: 4) {
                            Text("¥").font(.title3).foregroundStyle(LedgerColor.secondary)
                                .accessibilityHidden(true)
                            amountField
                        }
                    }
                }
            } trailing: {
                HStack(spacing: 12) {
                    if focusedField == .amount { keyboardDone }
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .ledgerProminentAction()
                        .disabled(!canSave)
                }
            }
            if focusedField != .note { adjustmentControls }
            if let inputHint, !amountText.isEmpty {
                Text(inputHint)
                    .font(.footnote)
                    .foregroundStyle(LedgerColor.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if supportsKeypad && keypadExpanded && focusedField == nil {
                TransactionNumberPad(amount: $amountText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var categorySection: some View {
        if let flow = categoryFlow {
            let choices = categories.filter { $0.flow == flow }
            if !choices.isEmpty || category != nil {
                Section(flow == .expense ? "支出分类" : "收入分类") {
                    if isQuickEntry {
                        let available = Dictionary(uniqueKeysWithValues: choices.map { ($0.name, Set($0.subcategories)) })
                        let frequent = FrequentCategory.top(in: allTransactions, flow: flow,
                                                            available: available, asOf: LedgerClock.now)
                        VStack(alignment: .leading, spacing: 6) {
                            if !frequent.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(frequent) { item in
                                            let selected = category == item.category && subcategory == item.subcategory
                                            let tint = selected ? LedgerColor.accent : LedgerColor.category(named: item.category)
                                            Button {
                                                category = item.category
                                                subcategory = item.subcategory
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: categoryIcons.symbol(flow: flow, parent: item.category, child: item.subcategory))
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(tint)
                                                    Text(item.label)
                                                        .font(.caption.weight(selected ? .semibold : .medium))
                                                        .foregroundStyle(selected ? LedgerColor.accent : Color.primary)
                                                }
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(selected ? LedgerColor.accent.opacity(0.13) : Color(.secondarySystemGroupedBackground),
                                                            in: Capsule())
                                                .overlay {
                                                    if selected {
                                                        Capsule().strokeBorder(LedgerColor.accent, lineWidth: 1)
                                                    }
                                                }
                                            }
                                            .buttonStyle(.plain)
                                            .sensoryFeedback(.selection, trigger: selected)
                                            .accessibilityIdentifier("transaction.frequent.\(item.id)")
                                        }
                                    }
                                }
                            }
                            TransactionCategoryGrid(choices: choices, selection: category) { choice in
                                if let choice, !choice.subcategories.isEmpty {
                                    focusedField = nil
                                    choosingSubcategory = choice
                                } else {
                                    category = choice?.name
                                    subcategory = nil
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        Picker("分类", selection: Binding(get: { category }, set: { category = $0; subcategory = nil })) {
                            Text("无").tag(String?.none)
                            ForEach(choices) { choice in
                                Text(choice.name).tag(String?.some(choice.name))
                            }
                        }
                        .ledgerPickerStyle()
                    }
                    if let choice = choices.first(where: { $0.name == category }), !choice.subcategories.isEmpty {
                        if isQuickEntry {
                            Button {
                                focusedField = nil
                                choosingSubcategory = choice
                            } label: {
                                LedgerPair {
                                    Text("子分类")
                                } trailing: {
                                    HStack(spacing: 6) {
                                        Image(systemName: categoryIcons.symbol(flow: flow, parent: choice.name, child: subcategory))
                                            .accessibilityHidden(true)
                                        Text(subcategory ?? "仅\(choice.name)")
                                        Image(systemName: "chevron.up").accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("transaction.subcategory")
                        } else {
                            Picker("子分类", selection: $subcategory) {
                                Text("无").tag(String?.none)
                                ForEach(choice.subcategories, id: \.self) { name in
                                    Label(name, systemImage: categoryIcons.symbol(flow: flow, parent: choice.name, child: name)).tag(String?.some(name))
                                }
                            }
                            .ledgerPickerStyle()
                            .accessibilityIdentifier("transaction.subcategory")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var kindControls: some View {
        ForEach([TransactionKind.expense, .income, .transfer], id: \.rawValue) { choice in
            Button { selectKind(choice) } label: {
                Text(label(for: choice)).fontWeight(kind == choice ? .semibold : .regular).frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .padding(.vertical, 4)
                    .background(kind == choice ? LedgerColor.accent.opacity(0.12) : Color.clear, in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(kind == choice ? LedgerColor.accent : Color.primary)
            .accessibilityAddTraits(kind == choice ? .isSelected : [])
            .accessibilityIdentifier("transaction.kind.\(choice.rawValue)")
        }
        Menu {
            ForEach(editableKinds.filter { ![.expense, .income, .transfer].contains($0) }, id: \.rawValue) { choice in
                Button(label(for: choice)) { selectKind(choice) }
            }
        } label: {
            if typeSize.isAccessibilitySize {
                Text([.expense, .income, .transfer].contains(kind) ? "更多" : label(for: kind))
                    .font(.body).frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Label([.expense, .income, .transfer].contains(kind) ? "更多" : label(for: kind), systemImage: "chevron.down")
                    .font(.subheadline).ledgerTapTarget()
            }
        }
        .accessibilityIdentifier("transaction.kind.more")
    }

    private var quickDateMenu: some View {
        let now = LedgerClock.now
        let calendar = LedgerFormat.calendar
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: now) ?? now
        let label: String = {
            if calendar.isDate(date, inSameDayAs: now) { return "今天" }
            if calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
            if calendar.isDate(date, inSameDayAs: twoDaysAgo) { return "前天" }
            return LedgerFormat.date(date, pattern: "M月d日")
        }()
        return Menu {
            Button("今天") { date = now }
            Button("昨天") { date = yesterday }
            Button("前天") { date = twoDaysAgo }
            Divider()
            Button("选择日期…") {
                focusedField = nil
                showQuickDateSheet = true
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "calendar").font(.caption)
                Text(label).font(.caption.weight(.medium))
            }
            .foregroundStyle(calendar.isDate(date, inSameDayAs: now) ? LedgerColor.secondary : LedgerColor.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityLabel("记账日期，\(label)")
        .accessibilityIdentifier("transaction.quickDate")
    }

    private var modeTitle: String {
        switch mode {
        case .create: "记一笔"
        case .repeatEntry: "再记一笔"
        case .edit: "编辑账单"
        }
    }

    private func accountTitle(_ side: AccountSide) -> String {
        if side == .source { return isTransferLike ? "转出账户" : "账户" }
        return kind == .repayment ? "还入账户" : "转入账户"
    }

    private func accountButton(_ side: AccountSide, compact: Bool = false) -> some View {
        let name = side == .source ? account : toAccount
        let state = accountStates.first { $0.name == name }
        let bank = state.flatMap { AccountBank.resolved(for: $0, repaymentBanks: repaymentBanks) }
        let label = name.map { state?.isInactive == true ? "\($0)（已停用）" : $0 } ?? "请选择"
        return Button {
            focusedField = nil
            choosingAccount = side
        } label: {
            Group {
                if compact {
                    HStack(spacing: 8) {
                        AccountBadge(name: name ?? "", bank: bank, size: compactBadgeSize)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(accountTitle(side)).font(.caption).foregroundStyle(LedgerColor.secondary)
                            Text(name == nil ? "请选择账户" : label)
                                .font(.subheadline.weight(.medium)).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minHeight: 44)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(LedgerColor.accent)
                } else {
                    LedgerPair {
                        Text(accountTitle(side))
                    } trailing: {
                        HStack(spacing: 7) {
                            if let name { AccountBadge(name: name, bank: bank, size: compactBadgeSize) }
                            Text(label)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2).accessibilityHidden(true)
                        }
                        .foregroundStyle(LedgerColor.accent)
                    }
                    .frame(minHeight: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accountTitle(side))，\(label)")
        .accessibilityIdentifier(side == .source ? "transaction.account" : "transaction.toAccount")
    }

    private var activeAccountNames: [String] {
        accountStates.filter { !$0.isInactive }.map(\.name)
    }

    /// 可退款的支出：未退满、时间在今天之前（含）。
    private var refundableExpenses: [LedgerTransaction] {
        TransactionEntryPolicy.eligibleRefunds(allTransactions, accounts: accountStates, asOf: LedgerClock.now)
    }

    private var categoryFlow: CategoryFlow? {
        switch kind {
        case .expense: return .expense
        case .income: return .income
        default: return nil
        }
    }

    private func label(for kind: TransactionKind) -> String {
        LedgerFormat.kind(kind)
    }

    private func load() {
        accountStates = (try? LibraryService().loadAccountStates(from: context)) ?? []
        allTransactions = (try? LibraryService().loadTransactions(from: context)) ?? []
        repaymentBanks = AccountBank.repaymentRecipients(in: allTransactions, asOf: LedgerClock.now)
        let all = (try? context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        categories = all.map { choice in
            CategoryChoice(
                flow: CategoryFlow(rawValue: choice.flow) ?? .expense,
                name: choice.name,
                subcategories: choice.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
            )
        }

        if !categories.contains(where: { $0.flow == .expense }) && accountStates.isEmpty {
            categories += ExpenseCatalog.presets.map {
                CategoryChoice(flow: .expense, name: $0.name, subcategories: $0.children)
            }
        }
        switch mode {
        case .create:
            let preferred = presetAccount ?? lastAccount
            account = activeAccountNames.contains(preferred) ? preferred : nil
            reimbursable = presetReimbursable
            moreExpanded = presetReimbursable
            if let presetForeignExpense { amountText = presetForeignExpense.estimatedCents.map(Money.format) ?? "" }
            if let preset = presetRefundTarget {
                kind = .refund
                refundTarget = preset
                account = preset.account
            }
            if let draft = restoredQuickDraft {
                kind = draft.kind
                amountText = draft.amount
                if draft.kind.supportsPaymentAdjustment {
                    adjustment = draft.adjustment
                    if adjustment == nil, let legacy = Money.parse(draft.fee), legacy != 0 {
                        adjustment = .difference(legacy)
                    }
                }
                date = draft.date
                if draft.kind == .expense, let parent = draft.category,
                   !categories.contains(where: { choice in
                       choice.flow == .expense && choice.name == parent &&
                       (draft.subcategory.map { choice.subcategories.contains($0) } ?? true)
                   }) {
                    let path = ExpenseCatalog.mappedPath(parent: parent, child: draft.subcategory ?? "")
                    category = path.0
                    subcategory = path.1.isEmpty ? nil : path.1
                } else {
                    category = draft.category
                    subcategory = draft.subcategory
                }
                note = draft.note
                tagsText = draft.tags
                account = draft.account
                toAccount = draft.toAccount
                excludedFromStats = draft.excludedFromStats
                excludedFromBudget = draft.excludedFromBudget
                reimbursable = draft.reimbursable
                advance = draft.advance
                refundTarget = allTransactions.first { $0.id == draft.refundTargetID }
                installmentEnabled = draft.installmentEnabled && canInstallment
                installmentCountText = draft.installmentCount
                installmentFeeText = draft.installmentFee
                installmentBillFirstPeriod = draft.installmentBillFirstPeriod ?? true
            }
        case .repeatEntry(let source):
            let draft = TransactionEntryPolicy.repeatDraft(from: source, accounts: accountStates, now: LedgerClock.now)
            kind = draft.kind
            amountText = Money.format(draft.amount)
            date = draft.date
            account = draft.account
            toAccount = draft.toAccount
            category = draft.category
            subcategory = draft.subcategory
            note = draft.note
        case .edit(let transaction):
            kind = transaction.kind
            amountText = Money.format(transaction.amount)
            if transaction.fee != 0, transaction.kind.supportsPaymentAdjustment {
                adjustment = .difference(transaction.fee)
            }
            date = transaction.date
            category = transaction.category
            subcategory = transaction.subcategory
            note = transaction.note
            tagsText = transaction.tags.joined(separator: " ")
            account = transaction.account
            toAccount = transaction.toAccount
            excludedFromStats = transaction.excludedFromStats
            excludedFromBudget = transaction.excludedFromBudget
            reimbursable = transaction.reimbursable
            moreExpanded = !transaction.tags.isEmpty
                || transaction.excludedFromStats || transaction.excludedFromBudget || transaction.reimbursable
        }
        if let category, let flow = categoryFlow {
            // 保留旧账单上的分类，即使历史数据缺少对应的分类目录项。
            let index = categories.firstIndex { $0.flow == flow && $0.name == category }
            if let index {
                let existing = categories[index]
                if let subcategory, !existing.subcategories.contains(subcategory) {
                    categories[index] = CategoryChoice(flow: flow, name: category, subcategories: existing.subcategories + [subcategory])
                }
            } else {
                categories.append(CategoryChoice(flow: flow, name: category, subcategories: [subcategory].compactMap { $0 }))
            }
        }
    }

    private func selectKind(_ newKind: TransactionKind) {
        guard kind != newKind else { return }
        kind = newKind
        adjustment = nil
        category = nil
        subcategory = nil
        toAccount = nil
        refundTarget = nil
        installmentEnabled = false
        if kind != .expense {
            reimbursable = false
            advance = nil
        }
        validationMessage = nil
    }

    private func save() {
        guard !didSave, inputHint == nil, let amount = parsedAmount, let fee = parsedFee else { return }
        let useInstallment = installmentEnabled && canInstallment
        let now = LedgerClock.now
        let timestamp = LedgerEntryDate.timestamp(for: date, original: original?.date, now: now, calendar: LedgerFormat.calendar)
        let draft = TransactionDraft(
            kind: kind, amount: amount, fee: fee,
            date: timestamp,
            category: category, subcategory: subcategory, note: note,
            tags: XiaoqingImporter.splitTags(tagsText),
            account: linksRefund ? refundTarget?.account : account,
            toAccount: toAccount,
            excludedFromStats: excludedFromStats, excludedFromBudget: excludedFromBudget,
            reimbursable: reimbursable,
            refundTargetID: linksRefund ? refundTarget?.id : nil, foreignExpense: foreignExpense, advanceAmount: advanceDue
        )
        do {
            if useInstallment, let count = Int(installmentCountText) {
                _ = try EditingService().addInstallment(
                    draft,
                    installment: .init(
                        periodCount: count,
                        feePerPeriod: installmentFeeText.isEmpty ? 0 : (Money.parse(installmentFeeText) ?? 0),
                        billFirstPeriodImmediately: installmentBillFirstPeriod
                    ),
                    into: context
                )
            } else {
                switch mode {
                case .create, .repeatEntry:
                    _ = try EditingService().addTransaction(draft, into: context)
                case .edit(let existing):
                    try EditingService().updateTransaction(existing.id, with: draft, asOf: now, into: context)
                }
            }
            if original == nil, kind != .refund, let account, activeAccountNames.contains(account) {
                lastAccount = account
            }
            didSave = true
            let prefix = original == nil ? "已记" : "已保存"
            if supportsAdjustment, fee != 0, let debit {
                let detail = isTransferLike ? "¥" + LedgerFormat.money(amount) + " · 实扣 ¥" + LedgerFormat.money(debit)
                    : "¥" + LedgerFormat.money(debit) + " · " + PaymentAdjustment.description(fee: fee)
                showToast("\(prefix)\(label(for: kind)) " + detail)
            } else {
                showToast("\(prefix)\(label(for: kind)) ¥\(LedgerFormat.money(amount))")
            }
            onSaved()
            dismiss()
        } catch {
            context.rollback()
            validationMessage = error.localizedDescription
        }
    }
}

private struct PaymentAdjustmentBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let amount: Cents?
    let fee: Cents?
    let debit: Cents?
    let locked: Bool
    let isSet: Bool
    let choose: (PaymentAdjustment.Method?) -> Void

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))
        layout {
            if let fee, fee != 0 {
                shortcut(fee < 0 ? .discount : .fee, title: PaymentAdjustment.description(fee: fee))
            } else if !locked {
                shortcut(.discount, title: "优惠")
                shortcut(.fee, title: "手续费")
            }
            shortcut(.debit, title: "实扣 " + (debit.map { "¥" + LedgerFormat.money($0) } ?? "—"))
            if isSet && !locked {
                Button { choose(nil) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(LedgerColor.secondary).ledgerTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除优惠和手续费")
                .accessibilityIdentifier("transaction.adjustment.clear")
            }
        }
    }

    private func shortcut(_ method: PaymentAdjustment.Method, title: String) -> some View {
        let compact = !typeSize.isAccessibilitySize && method != .debit && (fee ?? 0) == 0
        return Button { choose(method) } label: {
            HStack(spacing: 4) {
                if method == .discount { Image(systemName: "tag").accessibilityHidden(true) }
                Text(title).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(method == .discount ? LedgerColor.income : LedgerColor.accent)
            .padding(.horizontal, 6)
            .frame(minWidth: compact ? 76 : 44, maxWidth: compact ? nil : .infinity, minHeight: 44)
            .background((method == .discount ? LedgerColor.income : LedgerColor.accent).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked || amount == nil)
        .accessibilityIdentifier("transaction.adjustment." + method.identifier)
    }
}

private struct PaymentAdjustmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let kind: TransactionKind
    let amount: Cents
    let payer: String?
    let recipient: String?
    let currentFee: Cents?
    @State var method: PaymentAdjustment.Method
    let apply: (PaymentAdjustment?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var adjustment: PaymentAdjustment? {
        guard let value = AmountExpression.evaluate(text) else { return nil }
        return PaymentAdjustment(method: method, value: value)
    }
    private var fee: Cents? { adjustment?.fee(for: amount) }
    private var paid: Cents? { fee.flatMap { PaymentAdjustment.debit(amount: amount, fee: $0) } }
    private var usePad: Bool { typeSize <= .large && verticalSizeClass != .compact }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: PaymentAdjustment.principalTitle(for: kind), value: "¥" + LedgerFormat.money(amount))
                        .accessibilityIdentifier("payment.principal")
                    if let currentFee, currentFee != 0 {
                        LedgerValueRow(title: "原设置", value: PaymentAdjustment.description(fee: currentFee))
                    }
                }
                Section {
                    Picker("填写方式", selection: $method) {
                        ForEach(PaymentAdjustment.Method.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .ledgerSegmentedStyle()
                    .onChange(of: method) { text = "" }
                    HStack {
                        Text("¥")
                        TextField(method == .debit ? "实际扣款" : method.rawValue + "金额", text: $text, prompt: Text("0.00"))
                            .keyboardType(.decimalPad)
                            .focused($focused)
                            .accessibilityIdentifier("payment.input")
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark.circle.fill").font(.body)
                                    .foregroundStyle(LedgerColor.secondary).ledgerTapTarget()
                            }
                            .buttonStyle(.plain).accessibilityLabel("清空输入")
                        }
                    }
                    .font(.title2.weight(.semibold)).monospacedDigit()
                } footer: {
                    Text(method == .debit ? "按实际扣款与原金额的差额自动计算优惠或手续费。" : "直接输入正数，无需填写正负号。")
                }
                Section {
                    if let paid, let fee, paid >= 0 {
                        Text(PaymentAdjustment.description(fee: fee))
                            .foregroundStyle(fee < 0 ? LedgerColor.income : LedgerColor.accent)
                            .accessibilityIdentifier("payment.difference")
                        LedgerValueRow(title: (payer ?? "付款账户") + " · 实扣", value: "¥" + LedgerFormat.money(paid))
                            .accessibilityIdentifier("payment.debit")
                    } else if !text.isEmpty {
                        Text((paid ?? 0) < 0 ? "优惠不能超过原金额。" : "请输入有效金额，最多两位小数。")
                            .foregroundStyle(LedgerColor.expense)
                    }
                    if kind.isTransferLike {
                        LedgerValueRow(title: (recipient ?? "收款账户") + " · 入账", value: "¥" + LedgerFormat.money(amount))
                            .accessibilityIdentifier("payment.received")
                    }
                }
            }
            .navigationTitle("优惠与手续费")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if usePad && !focused {
                    TransactionNumberPad(amount: $text, keypadID: "payment.keypad")
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        guard let adjustment, let paid, paid >= 0 else { return }
                        apply(paid == amount ? nil : adjustment)
                        dismiss()
                    }
                    .disabled((paid ?? -1) < 0)
                    .accessibilityIdentifier("payment.confirm")
                }
            }
            .onAppear { if !usePad { focused = true } }
        }
    }
}

private struct TransactionAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var badgeSize = 34.0
    let title: String
    let accounts: [AccountState]
    let repaymentBanks: [String: AccountBank]
    let selection: String?
    let onSelect: (String?) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(accounts, id: \.name) { state in
                    let bank = AccountBank.resolved(for: state, repaymentBanks: repaymentBanks)
                    let selected = selection == state.name
                    Button {
                        onSelect(state.name)
                    } label: {
                        HStack(spacing: 12) {
                            AccountBadge(name: state.name, bank: bank, size: badgeSize)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(state.name).fontWeight(.medium)
                                if let bank, !state.name.contains(bank.name) {
                                    Text(bank.name).font(.caption).foregroundStyle(LedgerColor.secondary)
                                }
                                if state.isInactive {
                                    Text("已停用").font(.caption).foregroundStyle(LedgerColor.secondary)
                                }
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark").foregroundStyle(LedgerColor.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.name)
                    .accessibilityValue([bank?.name, state.isInactive ? "已停用" : nil].compactMap { $0 }.joined(separator: "，"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if selection != nil {
                    Button("清除选择") { onSelect(nil) }
                }
            }
            .navigationTitle("选择" + title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// 选择前后都按账单实付显示，退款上限沿用保存时的校验口径。
private struct RefundTargetSummary: View {
    let transaction: LedgerTransaction

    private var breakdown: String? {
        var parts: [String] = []
        if transaction.fee != 0 {
            parts.append("原金额 ¥" + LedgerFormat.money(transaction.amount))
        }
        if let refunded = transaction.refundedAmount, refunded > 0 {
            parts.append("已退 ¥" + LedgerFormat.money(refunded))
        }
        guard !parts.isEmpty || transaction.advanceAmount != nil else { return nil }
        parts.append("可退 ¥" + LedgerFormat.money(transaction.refundableAmount))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LedgerPair {
                Text(transaction.note.isEmpty ? (transaction.category ?? "支出") : transaction.note)
            } trailing: {
                Text("¥" + LedgerFormat.money(transaction.paidAmount))
                    .font(.body.weight(.semibold)).monospacedDigit()
                    .layoutPriority(1)
            }
            Text([LedgerFormat.date(transaction.date), transaction.account].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(LedgerColor.secondary)
            if let breakdown {
                Text(breakdown)
                    .font(.footnote).monospacedDigit().foregroundStyle(LedgerColor.accent)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 从支出列表里选退款对象。
private struct RefundTargetPicker: View {
    let transactions: [LedgerTransaction]
    let onSelect: (LedgerTransaction) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if transactions.isEmpty {
                    ContentUnavailableView("暂无可退款的支出", systemImage: "arrow.uturn.left",
                                           description: Text("尚未生效、已退满或没有有效账户的支出不能退款。"))
                }
                ForEach(transactions) { transaction in
                    Button {
                        onSelect(transaction)
                        dismiss()
                    } label: {
                        RefundTargetSummary(transaction: transaction)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("refund.target.\(transaction.id)")
                }
            }
            .navigationTitle("选择支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
