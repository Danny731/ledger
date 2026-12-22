import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

struct PendingOrdersView: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    @State private var adding = false

    private var pendingItems: [PendingOrderStatement] {
        model.pendingOrderStatements.filter { $0.status == .pending }
    }

    private var settledItems: [PendingOrderStatement] {
        model.pendingOrderStatements.filter { $0.status == .settled }
    }

    private var cancelledItems: [PendingOrderStatement] {
        model.pendingOrderStatements.filter { $0.status == .cancelled }
    }

    var body: some View {
        List {
            if model.pendingOrderStatements.isEmpty {
                ContentUnavailableView {
                    Label("还没有待付订单", systemImage: "calendar.badge.clock")
                } description: {
                    Text("记录已下单但尚未付款的预订或尾款，不影响当前余额、本月支出与净资产。")
                } actions: {
                    Button("新建待付订单") { adding = true }
                        .ledgerProminentAction()
                        .accessibilityIdentifier("pendingOrders.empty.create")
                }
            } else {
                Section {
                    LedgerValueRow(
                        title: "待付合计",
                        value: model.pendingOrderTotal > 0 ? "¥\(LedgerFormat.money(model.pendingOrderTotal))" : "暂无"
                    )
                    .accessibilityIdentifier("pendingOrders.total")
                } footer: {
                    Text("待付金额仅作提醒，实际付款或关联已有支出后才按付款日期计入账单与余额。")
                }

                orderGroup("待付", items: pendingItems)
                orderGroup("已结清", items: settledItems)
                orderGroup("已取消", items: cancelledItems)
            }
        }
        .navigationTitle("待付订单")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: {
                    Label("新建待付订单", systemImage: "plus")
                }
                .accessibilityIdentifier("pendingOrders.add")
            }
        }
        .sheet(isPresented: $adding) {
            PendingOrderEditor(model: model, editing: nil)
        }
    }

    @ViewBuilder
    private func orderGroup(_ title: String, items: [PendingOrderStatement]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { statement in
                    NavigationLink {
                        PendingOrderDetail(model: model, id: statement.id)
                    } label: {
                        PendingOrderRow(statement: statement, now: model.now)
                    }
                    .accessibilityIdentifier("pendingOrders.item.\(statement.id)")
                }
            }
        }
    }
}

private struct PendingOrderRow: View {
    let statement: PendingOrderStatement
    let now: Date

    private var todayStart: Date {
        LedgerFormat.calendar.startOfDay(for: now)
    }

    var body: some View {
        LedgerPair(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(statement.order.title)
                    .font(.body.weight(.medium))
                if let expected = statement.order.expectedDate, statement.status == .pending {
                    let isOverdue = LedgerFormat.calendar.startOfDay(for: expected) < todayStart
                    Text(isOverdue ? "已过预计日 · \(LedgerFormat.date(expected))" : "预计 \(LedgerFormat.date(expected))")
                        .font(.caption)
                        .foregroundStyle(isOverdue ? LedgerColor.warning : LedgerColor.secondary)
                } else if statement.status == .pending, !statement.order.note.isEmpty {
                    Text(statement.order.note)
                        .font(.caption)
                        .foregroundStyle(LedgerColor.secondary)
                        .lineLimit(1)
                } else if statement.status == .settled {
                    Text(statement.isManuallyClosed ? "已按实付结清 · 实付 ¥\(LedgerFormat.money(statement.paid))" : "已付清 · ¥\(LedgerFormat.money(statement.paid))")
                        .font(.caption)
                        .foregroundStyle(LedgerColor.secondary)
                } else if statement.status == .cancelled {
                    Text("订单总额 ¥\(LedgerFormat.money(statement.order.totalAmount))")
                        .font(.caption)
                        .foregroundStyle(LedgerColor.secondary)
                }
            }
        } trailing: {
            VStack(alignment: .trailing, spacing: 2) {
                switch statement.status {
                case .pending:
                    Text("待付 ¥\(LedgerFormat.money(statement.remaining))")
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(LedgerColor.expense)
                    if statement.isPartiallyPaid {
                        Text("已付 ¥\(LedgerFormat.money(statement.paid)) / ¥\(LedgerFormat.money(statement.order.totalAmount))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColor.secondary)
                    }
                case .settled:
                    Text("已结清")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LedgerColor.income)
                case .cancelled:
                    Text("已取消")
                        .font(.subheadline)
                        .foregroundStyle(LedgerColor.secondary)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

private struct ExpenseCategoryOption: Identifiable, Hashable {
    let name: String
    let subcategories: [String]
    var id: String { name }
}

private struct PendingOrderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    let editing: PendingOrderRecord?

    @State private var title = ""
    @State private var amountText = ""
    @State private var hasExpectedDate = false
    @State private var expectedDate = LedgerClock.now
    @State private var category: String?
    @State private var subcategory: String?
    @State private var account: String?
    @State private var note = ""
    @State private var categories: [ExpenseCategoryOption] = []
    @State private var loaded = false
    @State private var saved = false
    @State private var error: String?

    private var parsedAmount: Cents? {
        guard let value = Money.parse(amountText), value > 0 else { return nil }
        return value
    }

    private var activeSubcategories: [String] {
        guard let category else { return [] }
        return categories.first(where: { $0.name == category })?.subcategories ?? []
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("订单名称", text: $title, prompt: Text("如 东京 Airbnb 民宿"))
                        .accessibilityIdentifier("pendingOrders.editor.title")
                    LedgerPair {
                        Text("预计总额（元）")
                    } trailing: {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(minWidth: 100, minHeight: 44)
                            .accessibilityIdentifier("pendingOrders.editor.amount")
                    }
                } footer: {
                    Text("新建待付订单不会立刻扣减账户余额或计入支出。")
                }

                Section {
                    Toggle("设置预计付款日", isOn: $hasExpectedDate)
                        .accessibilityIdentifier("pendingOrders.editor.hasExpectedDate")
                    if hasExpectedDate {
                        LedgerDatePicker(title: "预计付款日", selection: $expectedDate)
                    }
                }

                Section("预设付款信息（可选）") {
                    Picker("默认分类", selection: Binding(
                        get: { category },
                        set: { next in
                            category = next
                            if let next,
                               let subs = categories.first(where: { $0.name == next })?.subcategories,
                               let sub = subcategory, !subs.contains(sub) {
                                subcategory = nil
                            } else if next == nil {
                                subcategory = nil
                            }
                        }
                    )) {
                        Text("未指定").tag(nil as String?)
                        ForEach(categories) { item in
                            Text(item.name).tag(Optional(item.name))
                        }
                    }
                    .ledgerPickerStyle()

                    if !activeSubcategories.isEmpty {
                        Picker("默认子分类", selection: $subcategory) {
                            Text("未指定").tag(nil as String?)
                            ForEach(activeSubcategories, id: \.self) { sub in
                                Text(sub).tag(Optional(sub))
                            }
                        }
                        .ledgerPickerStyle()
                    }

                    Picker("默认付款账户", selection: $account) {
                        Text("未指定").tag(nil as String?)
                        ForEach(model.accountStates.filter { !$0.isInactive }, id: \.name) { state in
                            Text(state.name).tag(Optional(state.name))
                        }
                    }
                    .ledgerPickerStyle()

                    TextField("备注", text: $note, prompt: Text("如 入住后自动扣款"))
                        .accessibilityIdentifier("pendingOrders.editor.note")
                }

                if !amountText.isEmpty && parsedAmount == nil {
                    Text("请输入大于零的金额，最多两位小数。")
                        .foregroundStyle(LedgerColor.expense)
                }
                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle(editing == nil ? "新建待付订单" : "编辑待付订单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saved || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parsedAmount == nil)
                        .accessibilityIdentifier("pendingOrders.editor.save")
                }
            }
            .onAppear(perform: loadInitial)
        }
    }

    private func loadInitial() {
        let fetched = (try? context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        categories = fetched.filter { $0.flow == CategoryFlow.expense.rawValue }.map { cat in
            let subs = cat.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
            return ExpenseCategoryOption(name: cat.name, subcategories: subs)
        }
        guard !loaded else { return }
        loaded = true
        if let editing {
            title = editing.title
            amountText = Money.format(editing.totalAmount)
            if let expected = editing.expectedDate {
                hasExpectedDate = true
                expectedDate = expected
            }
            category = editing.category
            subcategory = editing.subcategory
            account = editing.account
            note = editing.note
        }
    }

    private func save() {
        guard !saved, let parsedAmount else { return }
        let now = LedgerClock.now
        let normalizedExpected = hasExpectedDate ? LedgerFormat.calendar.startOfDay(for: expectedDate) : nil
        let draft = PendingOrderService.Draft(
            title: title,
            totalAmount: parsedAmount,
            expectedDate: normalizedExpected,
            category: category,
            subcategory: subcategory,
            account: account,
            note: note
        )
        do {
            let service = PendingOrderService()
            if let editing {
                try service.update(editing.id, with: draft, in: context)
            } else {
                try service.create(draft, asOf: now, in: context)
            }
            saved = true
            model.reload(context: context, now: now)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct PendingOrderDetail: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let id: String

    private enum ConfirmAction {
        case close
        case cancel
        case delete
        case removePayment(LedgerTransaction)
        case unlinkPayment(LedgerTransaction)
    }

    @State private var editingOrder = false
    @State private var recording = false
    @State private var linking = false
    @State private var editingPayment: LedgerTransaction?
    @State private var confirmAction: ConfirmAction?
    @State private var error: String?

    private var statement: PendingOrderStatement? {
        model.pendingOrderStatements.first { $0.id == id }
    }

    private var statusText: String {
        guard let statement else { return "" }
        switch statement.status {
        case .pending:
            return statement.isPartiallyPaid ? "部分已付" : "待付"
        case .settled:
            return statement.isManuallyClosed ? "已按已付结清" : "已结清"
        case .cancelled:
            return "已取消"
        }
    }

    var body: some View {
        List {
            if let statement {
                Section {
                    LedgerValueRow(title: "状态", value: statusText)
                        .accessibilityIdentifier("pendingOrders.detail.status")
                    LedgerValueRow(title: "待付金额", value: "¥\(LedgerFormat.money(statement.remaining))")
                        .accessibilityIdentifier("pendingOrders.detail.remaining")
                    LedgerValueRow(title: "订单总额", value: "¥\(LedgerFormat.money(statement.order.totalAmount))")
                        .accessibilityIdentifier("pendingOrders.detail.total")
                    LedgerValueRow(title: "已付金额", value: "¥\(LedgerFormat.money(statement.paid))")
                        .accessibilityIdentifier("pendingOrders.detail.paid")
                    if let expected = statement.order.expectedDate {
                        LedgerValueRow(title: "预计付款日", value: LedgerFormat.date(expected))
                    }
                    if let category = statement.order.category {
                        let path = [category, statement.order.subcategory].compactMap { $0 }.joined(separator: " › ")
                        LedgerValueRow(title: "默认分类", value: path)
                    }
                    if let account = statement.order.account {
                        LedgerValueRow(title: "默认账户", value: account)
                    }
                    if !statement.order.note.isEmpty {
                        LedgerValueRow(title: "备注", value: statement.order.note)
                    }
                }

                if statement.status == .pending {
                    Section {
                        Button("登记付款") { recording = true }
                            .accessibilityIdentifier("pendingOrders.detail.record")
                        Button("关联已有支出") { linking = true }
                            .accessibilityIdentifier("pendingOrders.detail.link")
                    }
                }

                Section("付款记录") {
                    if statement.payments.isEmpty {
                        Text("还没有付款记录")
                            .foregroundStyle(LedgerColor.secondary)
                    }
                    ForEach(statement.payments) { payment in
                        Button {
                            editingPayment = payment
                        } label: {
                            TransactionRow(transaction: payment, metadataStyle: .fullDate, now: model.now)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pendingOrders.payment.\(payment.id)")
                        .swipeActions(allowsFullSwipe: false) {
                            if payment.pendingOrderWasExpense == true {
                                Button("解除关联", role: .destructive) {
                                    confirmAction = .unlinkPayment(payment)
                                }
                            } else {
                                Button("删除", role: .destructive) {
                                    confirmAction = .removePayment(payment)
                                }
                                Button("仅解除关联") {
                                    confirmAction = .unlinkPayment(payment)
                                }
                                .tint(.orange)
                            }
                        }
                    }
                }

                Section {
                    if statement.status == .pending && statement.paid > 0 {
                        Button("按已付结清") { confirmAction = .close }
                            .accessibilityIdentifier("pendingOrders.detail.close")
                    } else if statement.isManuallyClosed {
                        Button("重新打开") {
                            perform { try PendingOrderService().reopen(id, in: context) }
                        }
                        .accessibilityIdentifier("pendingOrders.detail.reopen")
                    } else if statement.isCancelled {
                        Button("恢复待付") {
                            perform { try PendingOrderService().reopen(id, in: context) }
                        }
                        .accessibilityIdentifier("pendingOrders.detail.reopen")
                    }
                    if statement.status == .pending && statement.payments.isEmpty {
                        Button("取消订单", role: .destructive) { confirmAction = .cancel }
                            .accessibilityIdentifier("pendingOrders.detail.cancel")
                    }
                    if statement.payments.isEmpty {
                        Button("删除订单", role: .destructive) { confirmAction = .delete }
                            .accessibilityIdentifier("pendingOrders.detail.delete")
                    }
                }

                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            } else {
                ContentUnavailableView("找不到待付订单", systemImage: "calendar.badge.clock")
            }
        }
        .navigationTitle(statement?.order.title ?? "待付订单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let statement, statement.status != .cancelled {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { editingOrder = true }
                        .accessibilityIdentifier("pendingOrders.detail.edit")
                }
            }
        }
        .sheet(isPresented: $editingOrder) {
            if let statement { PendingOrderEditor(model: model, editing: statement.order) }
        }
        .sheet(isPresented: $recording) {
            if let statement { PendingOrderPaymentEditor(model: model, statement: statement) }
        }
        .sheet(isPresented: $linking) {
            if let statement { PendingOrderExpensePicker(model: model, orderID: statement.id) }
        }
        .sheet(item: $editingPayment) { payment in
            TransactionForm(mode: .edit(payment)) { model.reload(context: context) }
        }
        .alert(
            confirmTitle,
            isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }),
            presenting: confirmAction
        ) { action in
            Button("取消", role: .cancel) {}
            Button(confirmButtonTitle(for: action), role: .destructive) {
                execute(action)
            }
        } message: { action in
            Text(confirmMessage(for: action))
        }
    }

    private var confirmTitle: String {
        switch confirmAction {
        case .close: "按已付结清？"
        case .cancel: "取消这笔待付订单？"
        case .delete: "删除待付订单？"
        case .removePayment: "删除付款记录？"
        case .unlinkPayment: "解除付款关联？"
        case nil: ""
        }
    }

    private func confirmButtonTitle(for action: ConfirmAction) -> String {
        switch action {
        case .close: "确认结清"
        case .cancel: "确认取消"
        case .delete: "删除"
        case .removePayment: "删除"
        case .unlinkPayment: "解除关联"
        }
    }

    private func confirmMessage(for action: ConfirmAction) -> String {
        switch action {
        case .close:
            "剩余待付 ¥\(LedgerFormat.money(statement?.remaining ?? 0)) 将不再计入待付提醒，可随时重新打开。"
        case .cancel:
            "订单将归入「已取消」，可随时恢复为待付。"
        case .delete:
            "删除后无法恢复该待付订单。"
        case .removePayment:
            "将删除这笔支出流水，并恢复对应的账户余额与订单待付金额。"
        case .unlinkPayment:
            "仅取消该笔支出与本订单的关联，原支出账单与账户余额不变。"
        }
    }

    private func execute(_ action: ConfirmAction) {
        let now = LedgerClock.now
        switch action {
        case .close:
            perform { try PendingOrderService().close(id, asOf: now, in: context) }
        case .cancel:
            perform { try PendingOrderService().cancel(id, asOf: now, in: context) }
        case .delete:
            perform {
                try PendingOrderService().delete(id, in: context)
                dismiss()
            }
        case .removePayment(let payment):
            perform { try PendingOrderService().removePayment(payment.id, from: id, in: context) }
        case .unlinkPayment(let payment):
            perform { try PendingOrderService().unlinkPayment(payment.id, from: id, in: context) }
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
            error = nil
            model.reload(context: context)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PendingOrderPaymentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let model: AppModel
    let statement: PendingOrderStatement

    @State private var amountText = ""
    @State private var account: String?
    @State private var category: String?
    @State private var subcategory: String?
    @State private var date = LedgerClock.now
    @State private var note = ""
    @State private var categories: [ExpenseCategoryOption] = []
    @State private var loaded = false
    @State private var saved = false
    @State private var error: String?

    private var activeAccounts: [AccountState] {
        model.accountStates.filter { !$0.isInactive }
    }

    private var parsedAmount: Cents? {
        guard let value = Money.parse(amountText), value > 0 else { return nil }
        return value
    }

    private var activeSubcategories: [String] {
        guard let category else { return [] }
        return categories.first(where: { $0.name == category })?.subcategories ?? []
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LedgerValueRow(title: "当前待付", value: "¥\(LedgerFormat.money(statement.remaining))")
                    LedgerPair {
                        Text("本次实付（元）")
                    } trailing: {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(minWidth: 100, minHeight: 44)
                            .accessibilityIdentifier("pendingOrders.payment.amount")
                    }
                    Picker("付款账户", selection: $account) {
                        Text("请选择").tag(nil as String?)
                        ForEach(activeAccounts, id: \.name) { state in
                            Text(state.name).tag(Optional(state.name))
                        }
                    }
                    .ledgerPickerStyle()
                    .accessibilityIdentifier("pendingOrders.payment.account")
                    LedgerDatePicker(title: "付款日期", selection: $date)
                }

                Section("分类与备注") {
                    Picker("分类", selection: Binding(
                        get: { category },
                        set: { next in
                            category = next
                            if let next,
                               let subs = categories.first(where: { $0.name == next })?.subcategories,
                               let sub = subcategory, !subs.contains(sub) {
                                subcategory = nil
                            } else if next == nil {
                                subcategory = nil
                            }
                        }
                    )) {
                        Text("未分类").tag(nil as String?)
                        ForEach(categories) { item in
                            Text(item.name).tag(Optional(item.name))
                        }
                    }
                    .ledgerPickerStyle()

                    if !activeSubcategories.isEmpty {
                        Picker("子分类", selection: $subcategory) {
                            Text("不指定").tag(nil as String?)
                            ForEach(activeSubcategories, id: \.self) { sub in
                                Text(sub).tag(Optional(sub))
                            }
                        }
                        .ledgerPickerStyle()
                    }

                    TextField("备注", text: $note, prompt: Text(statement.order.title))
                        .accessibilityIdentifier("pendingOrders.payment.note")
                }

                if let parsedAmount, parsedAmount > statement.remaining {
                    Text("实付高于原预计待付，保存后将按实付入账并自动结清订单。")
                        .font(.footnote)
                        .foregroundStyle(LedgerColor.secondary)
                }
                if !amountText.isEmpty && parsedAmount == nil {
                    Text("请输入大于零的金额，最多两位小数。")
                        .foregroundStyle(LedgerColor.expense)
                }
                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle("登记付款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saved || parsedAmount == nil || account == nil)
                        .accessibilityIdentifier("pendingOrders.payment.save")
                }
            }
            .onAppear(perform: loadInitial)
        }
    }

    private func loadInitial() {
        let fetched = (try? context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        categories = fetched.filter { $0.flow == CategoryFlow.expense.rawValue }.map { cat in
            let subs = cat.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
            return ExpenseCategoryOption(name: cat.name, subcategories: subs)
        }
        guard !loaded else { return }
        loaded = true
        if statement.remaining > 0 {
            amountText = Money.format(statement.remaining)
        }
        if let presetAccount = statement.order.account,
           activeAccounts.contains(where: { $0.name == presetAccount }) {
            account = presetAccount
        } else {
            account = activeAccounts.first?.name
        }
        category = statement.order.category
        subcategory = statement.order.subcategory
        note = statement.order.title
    }

    private func save() {
        guard !saved, let parsedAmount, let account else { return }
        let now = LedgerClock.now
        let calendar = LedgerFormat.calendar
        let recordedAt = calendar.isDate(date, inSameDayAs: now) ? now : calendar.startOfDay(for: date)
        do {
            try PendingOrderService().recordPayment(
                orderID: statement.id,
                amount: parsedAmount,
                account: account,
                category: category,
                subcategory: subcategory,
                date: recordedAt,
                note: note,
                asOf: now,
                in: context
            )
            saved = true
            model.reload(context: context, now: now)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PendingOrderExpensePicker: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let orderID: String
    @State private var query = ""
    @State private var error: String?

    private var candidates: [LedgerTransaction] {
        PendingOrderLedger.eligibleExpenses(model.transactions, asOf: model.now).filter { bill in
            query.isEmpty || [
                bill.note,
                bill.category ?? "",
                bill.subcategory ?? "",
                bill.account ?? "",
                Money.format(PendingOrderLedger.paymentAmount(bill)),
                LedgerFormat.date(bill.date)
            ].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if candidates.isEmpty {
                    ContentUnavailableView(
                        "没有可关联的支出",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("请选择已生效、有付款账户且尚未关联其他待付订单的支出。")
                    )
                }
                if let error {
                    Text(error).foregroundStyle(LedgerColor.expense)
                }
                ForEach(candidates) { bill in
                    Button {
                        do {
                            try PendingOrderService().linkExpense(bill.id, to: orderID, asOf: LedgerClock.now, in: context)
                            model.reload(context: context)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    } label: {
                        TransactionRow(transaction: bill, metadataStyle: .fullDate, now: model.now)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pendingOrders.linkExpense.\(bill.id)")
                }
            }
            .searchable(text: $query, prompt: "搜索备注、分类、账户、金额或日期")
            .navigationTitle("关联已有支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}
