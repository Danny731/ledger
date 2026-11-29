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
    }

    @Environment(\.dynamicTypeSize) private var typeSize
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
    @State private var kind: TransactionKind = .expense
    @State private var amountText = ""
    @State private var feeText = ""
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
    @State private var installmentEnabled = false
    @State private var installmentCountText = "3"
    @State private var installmentFeeText = ""
    @State private var accountStates: [AccountState] = []
    @State private var categories: [CategoryChoice] = []
    @State private var allTransactions: [LedgerTransaction] = []
    @State private var validationMessage: String?
    @State private var moreExpanded = false
    @State private var keypadExpanded = true
    @State private var loaded = false
    @State private var didSave = false
    @State private var initialQuickDraft: QuickDraft?
    private enum Field: Hashable { case amount, fee, note, tags, installmentFee }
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

    private var parsedAmount: Cents? { Money.parse(amountText) }

    private var parsedFee: Cents? { kind == .refund || feeText.isEmpty ? 0 : Money.parse(feeText) }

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
        return QuickDraft(kind: kind, amount: amountText, fee: feeText, date: date, category: category,
                          subcategory: subcategory, note: note, tags: tagsText, account: account,
                          toAccount: toAccount, excludedFromStats: excludedFromStats, excludedFromBudget: excludedFromBudget,
                          reimbursable: reimbursable, refundTargetID: refundTarget?.id,
                          installmentEnabled: installmentEnabled, installmentCount: installmentCountText,
                          installmentFee: installmentFeeText)
    }

    private var inputHint: String? {
        guard let amount = parsedAmount, amount >= 0 else { return "请输入金额，最多两位小数。" }
        if foreignExpense != nil && amount <= 0 { return "请输入实际人民币扣款。" }
        guard parsedFee != nil else { return "手续费格式不正确，最多两位小数。" }
        if linksRefund {
            guard let target = refundTarget else { return "请选择要退款的支出。" }
            guard !TransactionEntryPolicy.eligibleRefunds([target], accounts: accountStates, asOf: LedgerClock.now).isEmpty else {
                return "这笔支出尚未生效、已退满或没有有效退款账户。"
            }
            return amount <= target.amount - (target.refundedAmount ?? 0) ? nil : "退款金额超过剩余可退金额。"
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
                    .disabled(isInstallmentRepayment || isInstallmentPurchase)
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
                            amountField
                            Text("元").foregroundStyle(LedgerColor.secondary)
                        }
                    }
                }

                if linksRefund {
                    Section("退款对象") {
                        if let target = refundTarget {
                            LedgerPair {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(target.note.isEmpty ? (target.category ?? "支出") : target.note)
                                    Text("\(LedgerFormat.date(target.date)) · \(LedgerFormat.money(target.amount))（已退 \(LedgerFormat.money(target.refundedAmount ?? 0))）")
                                        .font(.caption).foregroundStyle(LedgerColor.secondary)
                                }
                            } trailing: {
                                Button("换一笔") { showRefundPicker = true }
                                    .font(.caption).ledgerTapTarget()
                            }
                        } else {
                            Button("选择要退款的支出…") { showRefundPicker = true }
                                .accessibilityIdentifier("refund.chooseTarget")
                        }
                        if let target = refundTarget, let amount = parsedAmount {
                            let remaining = target.amount - (target.refundedAmount ?? 0)
                            if amount > remaining {
                                Text("超过可退金额（\(LedgerFormat.money(remaining))）").font(.footnote).foregroundStyle(LedgerColor.expense)
                            }
                        }
                    }
                } else if !usesAmountDock {
                    Section {
                        accountButton(.source)
                            .disabled(isInstallmentPurchase)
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
                }
                Section {
                    DisclosureGroup("更多选项", isExpanded: $moreExpanded) {
                        if kind != .refund && foreignExpense == nil {
                            TextField("手续费（负数为优惠）", text: $feeText, prompt: Text("手续费（负数为优惠）").foregroundStyle(LedgerColor.secondary))
                                .focused($focusedField, equals: .fee)
                                .keyboardType(.numbersAndPunctuation)
                        }
                        TextField("标签（空格或逗号分隔）", text: $tagsText, prompt: Text("标签（空格或逗号分隔）").foregroundStyle(LedgerColor.secondary))
                            .focused($focusedField, equals: .tags)
                        Toggle("不计收支", isOn: $excludedFromStats)
                        Toggle("不计预算", isOn: $excludedFromBudget)
                        if kind == .expense { Toggle("报销", isOn: $reimbursable) }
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
                        }
                    } header: {
                        Text("分期")
                    } footer: {
                        Text("购买当天全额入账。还信用卡后，在分期管理里关联当期还款。")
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
            .disabled(isInstallmentRepayment || isInstallmentPurchase)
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
        VStack(spacing: 8) {
            if !linksRefund {
                HStack(spacing: 8) {
                    accountButton(.source, compact: true)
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
                if focusedField == .note { keyboardDone }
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
                        if categoryFlow != nil {
                            categorySummary.lineLimit(2)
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
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var categorySection: some View {
        if let flow = categoryFlow {
            let choices = categories.filter { $0.flow == flow }
            if !choices.isEmpty || category != nil {
                Section(flow == .expense ? "支出分类" : "收入分类") {
                    if isQuickEntry {
                        TransactionCategoryGrid(choices: choices, selection: category) { choice in
                            if let choice, !choice.subcategories.isEmpty {
                                focusedField = nil
                                choosingSubcategory = choice
                            } else {
                                category = choice?.name
                                subcategory = nil
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 8, trailing: 0))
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
                                    Text(name).tag(String?.some(name))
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
                feeText = draft.fee
                date = draft.date
                category = draft.category
                subcategory = draft.subcategory
                note = draft.note
                tagsText = draft.tags
                account = draft.account
                toAccount = draft.toAccount
                excludedFromStats = draft.excludedFromStats
                excludedFromBudget = draft.excludedFromBudget
                reimbursable = draft.reimbursable
                refundTarget = allTransactions.first { $0.id == draft.refundTargetID }
                installmentEnabled = draft.installmentEnabled && canInstallment
                installmentCountText = draft.installmentCount
                installmentFeeText = draft.installmentFee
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
        case .edit(let transaction):
            kind = transaction.kind
            amountText = Money.format(transaction.amount)
            feeText = transaction.fee == 0 ? "" : Money.format(transaction.fee)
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
            moreExpanded = transaction.fee != 0 || !transaction.tags.isEmpty
                || transaction.excludedFromStats || transaction.excludedFromBudget || transaction.reimbursable
        }
    }

    private func selectKind(_ newKind: TransactionKind) {
        guard kind != newKind else { return }
        kind = newKind
        category = nil
        subcategory = nil
        toAccount = nil
        refundTarget = nil
        installmentEnabled = false
        if kind != .expense { reimbursable = false }
        validationMessage = nil
    }

    private func save() {
        guard !didSave, inputHint == nil, let amount = parsedAmount, let fee = parsedFee else { return }
        let useInstallment = installmentEnabled && canInstallment
        let now = LedgerClock.now
        let timestamp = LedgerEntryDate.timestamp(for: date, original: original?.date, now: now, calendar: LedgerFormat.calendar)
        let draft = TransactionDraft(
            kind: kind, amount: amount, fee: kind == .refund ? (original?.kind == .refund ? original!.fee : 0) : fee,
            date: timestamp,
            category: category, subcategory: subcategory, note: note,
            tags: XiaoqingImporter.splitTags(tagsText),
            account: linksRefund ? refundTarget?.account : account,
            toAccount: toAccount,
            excludedFromStats: excludedFromStats, excludedFromBudget: excludedFromBudget,
            reimbursable: reimbursable,
            refundTargetID: linksRefund ? refundTarget?.id : nil, foreignExpense: foreignExpense
        )
        do {
            if useInstallment, let count = Int(installmentCountText) {
                try EditingService().addInstallment(
                    draft,
                    installment: .init(
                        periodCount: count,
                        feePerPeriod: installmentFeeText.isEmpty ? 0 : (Money.parse(installmentFeeText) ?? 0)
                    ),
                    into: context
                )
            } else {
                switch mode {
                case .create, .repeatEntry:
                    try EditingService().addTransaction(draft, into: context)
                case .edit(let existing):
                    try EditingService().updateTransaction(existing.id, with: draft, asOf: now, into: context)
                }
            }
            if original == nil, kind != .refund, let account, activeAccountNames.contains(account) {
                lastAccount = account
            }
            didSave = true
            onSaved()
            dismiss()
        } catch {
            context.rollback()
            validationMessage = error.localizedDescription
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
                    VStack(alignment: .leading, spacing: 2) {
                        Text(transaction.note.isEmpty ? (transaction.category ?? "支出") : transaction.note)
                        LedgerPair { Text(LedgerFormat.date(transaction.date)) } trailing: {
                            if let account = transaction.account { Text(account) }
                        }
                        .font(.caption).foregroundStyle(LedgerColor.secondary)
                    }
                }
                .foregroundStyle(.primary)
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
