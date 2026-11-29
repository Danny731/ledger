import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 购物清单：想买的先记下；「买了」直接生成支出账单。
struct ShoppingListView: View {
    @Environment(\.modelContext) private var context
    var onBought: () -> Void
    @State private var items: [ShoppingItem] = []
    @State private var showAdd = false
    @State private var buying: ShoppingItem?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("清单是空的", systemImage: "cart")
                } description: {
                    Text("想买的东西先记下来，买了自动生成账单。")
                } actions: {
                    Button("添加想买的东西") { showAdd = true }
                        .ledgerProminentAction()
                        .accessibilityIdentifier("shopping.empty.add")
                }
            } else {
                Section("想买") {
                    ForEach(items, id: \.persistentModelID) { item in
                        Button {
                            buying = item
                        } label: {
                            LedgerPair {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                    if !item.note.isEmpty {
                                        Text(item.note).font(.caption).foregroundStyle(LedgerColor.secondary)
                                    }
                                }
                            } trailing: {
                                if item.estimatedAmount > 0 {
                                    Text(LedgerFormat.money(item.estimatedAmount)).monospacedDigit().foregroundStyle(LedgerColor.secondary)
                                }
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                do { try ShoppingListService().remove(item, into: context); reload() }
                                catch { context.rollback(); errorMessage = error.localizedDescription }
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .navigationTitle("购物清单")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加清单项").accessibilityIdentifier("shopping.add")
            }
        }
        .onAppear(perform: reload)
        .alert("清单操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .sheet(isPresented: $showAdd, onDismiss: reload) { ShoppingItemEditor() }
        .sheet(item: Binding(
            get: { buying.map { BuyingItem(item: $0) } },
            set: { buying = $0?.item }
        )) { wrapper in
            BuyingSheet(item: wrapper.item) {
                reload()
                onBought()
            }
        }
    }

    private struct BuyingItem: Identifiable {
        let item: ShoppingItem
        var id: PersistentIdentifier { item.persistentModelID }
    }

    private func reload() {
        items = (try? ShoppingListService().pending(into: context)) ?? []
    }


}

/// 「买了」确认页：记一笔支出，金额默认预估值，备注默认清单名。
private struct BuyingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let item: ShoppingItem
    var onDone: () -> Void

    @State private var amountText = ""
    @State private var category: String?
    @State private var account: String?
    @State private var date = LedgerClock.now
    @State private var categories: [TransactionForm.CategoryChoice] = []
    @State private var accountStates: [AccountState] = []
    @State private var loaded = false
    @State private var committed = false
    @State private var errorMessage: String?

    private var isValid: Bool {
        Money.parse(amountText).map { $0 >= 0 } == true && accountStates.contains { $0.name == account && !$0.isInactive }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("买到的") {
                    Text(item.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    TextField("实际花费", text: $amountText, prompt: Text("实际花费").foregroundStyle(LedgerColor.secondary))
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("shopping.actualAmount")
                        .font(.title2.weight(.semibold))
                    LedgerDatePicker(title: "日期", selection: $date)
                }
                Section {
                    Picker("账户", selection: $account) {
                        Text("请选择").tag(String?.none)
                        ForEach(accountStates.filter { !$0.isInactive }, id: \.name) { state in
                            Text(state.name).tag(String?.some(state.name))
                        }
                    }
                    .ledgerPickerStyle().accessibilityIdentifier("shopping.account")
                    Picker("分类", selection: $category) {
                        Text("无").tag(String?.none)
                        ForEach(categories.filter { $0.flow == .expense }) { choice in
                            Text(choice.name).tag(String?.some(choice.name))
                        }
                    }
                    .ledgerPickerStyle().accessibilityIdentifier("shopping.category")
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
                if item.estimatedAmount > 0, let actual = Money.parse(amountText) {
                    Section {
                        let diff = actual - item.estimatedAmount
                        Text(diff > 0 ? "比预估多 \(LedgerFormat.money(diff))" : diff < 0 ? "比预估少 \(LedgerFormat.money(-diff))" : "正好是预估价")
                            .font(.footnote).foregroundStyle(LedgerColor.secondary)
                    }
                }
            }
            .navigationTitle("确认购买")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认记账") { commit() }.disabled(!isValid || committed)
                }
            }
            .onAppear { if !loaded { load(); loaded = true } }
        }
    }

    private func load() {
        amountText = item.estimatedAmount > 0 ? Money.format(item.estimatedAmount) : ""
        accountStates = (try? LibraryService().loadAccountStates(from: context)) ?? []
        let all = (try? context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        categories = all.map { choice in
            TransactionForm.CategoryChoice(
                flow: CategoryFlow(rawValue: choice.flow) ?? .expense,
                name: choice.name,
                subcategories: choice.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
            )
        }
    }

    private func commit() {
        guard !committed, isValid, let amount = Money.parse(amountText) else { return }
        let draft = TransactionDraft(
            kind: .expense, amount: amount, date: date,
            category: category, subcategory: nil,
            note: item.name,
            account: account
        )
        do {
            try ShoppingListService().markBought(item, draft: draft, into: context)
            committed = true
            onDone()
            dismiss()
        } catch { context.rollback(); errorMessage = "保存失败：\(error.localizedDescription)" }
    }
}

private struct ShoppingItemEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var amountText = ""
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var didSave = false
    private var amount: Cents? { amountText.isEmpty ? 0 : Money.parse(amountText) }
    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amount.map { $0 >= 0 } == true }
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name, prompt: Text("名称").foregroundStyle(LedgerColor.secondary)).accessibilityIdentifier("shopping.name")
                TextField("预估价格（元，可空）", text: $amountText, prompt: Text("预估价格（元，可空）").foregroundStyle(LedgerColor.secondary)).keyboardType(.decimalPad).accessibilityIdentifier("shopping.amount")
                TextField("备注（可空）", text: $note, prompt: Text("备注（可空）").foregroundStyle(LedgerColor.secondary))
                if !amountText.isEmpty && amount.map({ $0 >= 0 }) != true {
                    Text("请输入非负金额，最多两位小数。").foregroundStyle(LedgerColor.expense)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("添加清单项").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !didSave, valid, let amount else { return }
                        do {
                            try ShoppingListService().add(name: name, estimatedAmount: amount, note: note, into: context)
                            didSave = true
                            dismiss()
                        } catch { context.rollback(); errorMessage = error.localizedDescription }
                    }.disabled(!valid || didSave)
                }
            }
        }
    }
}
