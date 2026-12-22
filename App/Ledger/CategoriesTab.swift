import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

/// 分类管理：两级、两套（支出/收入）。删除有账单的分类必须先选目标分类。
struct CategoriesTab: View {
    @Environment(\.modelContext) private var context
    let model: AppModel
    @State private var rows: [CategoryRowChoice] = []
    @State private var listVersion = 0
    @State private var showNew = false
    @State private var deleting: DeletionRequest?
    @State private var managing: CategoryRowChoice?

    struct DeletionRequest: Identifiable {
        let id = UUID()
        let flow: CategoryFlow
        let name: String
        let billCount: Int
    }

    var body: some View {
        List {
            ForEach([CategoryFlow.expense, .income], id: \.rawValue) { flow in
                Section(flow == .expense ? "支出分类" : "收入分类") {
                    ForEach(categories(in: flow)) { choice in
                        Button { managing = choice } label: {
                            HStack(spacing: 12) {
                                Image(systemName: TransactionCategorySymbol.icon(for: choice.name))
                                    .foregroundStyle(LedgerColor.category(named: choice.name))
                                    .frame(width: 26)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    LedgerPair { Text(choice.name) } trailing: {
                                        Text("\(choice.billCount) 笔").font(.caption).foregroundStyle(LedgerColor.secondary)
                                    }
                                    if !choice.subcategories.isEmpty {
                                        Text(choice.subcategories.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(LedgerColor.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(LedgerColor.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("管理子分类")
                        .accessibilityIdentifier("category.row.\(flow.rawValue)/\(choice.name)")
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { requestDelete(flow: flow, name: choice.name, count: choice.billCount) } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .id(listVersion)
        .navigationTitle("分类")
        .onAppear(perform: reload)
        .onChange(of: model.transactions) { _, _ in reload() }
        .onChange(of: model.now) { _, _ in reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("新建分类").accessibilityIdentifier("category.add")
            }
        }
        .sheet(isPresented: $showNew, onDismiss: { model.reload(context: context); reload() }) {
            CategoryEditor(model: model)
        }
        .sheet(item: $managing, onDismiss: { model.reload(context: context); reload() }) { choice in
            SubcategoryManager(parent: choice.name, flow: choice.flow)
        }
        .sheet(item: $deleting, onDismiss: { model.reload(context: context); reload() }) { request in
            CategoryDeletionEditor(request: request, targets: categories(in: request.flow).filter { $0.name != request.name }.map(\.name))
        }
    }

    private struct CategoryRowChoice: Identifiable {
        let flow: CategoryFlow
        let name: String
        let subcategories: [String]
        let billCount: Int
        var id: String { "\(flow.rawValue)/\(name)" }
    }

    private func categories(in flow: CategoryFlow) -> [CategoryRowChoice] { rows.filter { $0.flow == flow } }

    private func reload() {
        let all = (try? context.fetch(FetchDescriptor<LedgerStore.Category>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.flow), SortDescriptor(\.name)]))) ?? []
        let bills = model.transactions
        let updated = all.map { category in
            let flow = CategoryFlow(rawValue: category.flow) ?? .expense
            return CategoryRowChoice(flow: flow, name: category.name,
                subcategories: category.subcategories.sorted { $0.sortOrder < $1.sortOrder }.map(\.name),
                billCount: bills.filter { $0.category == category.name && flowFor($0) == flow }.count)
        }
        let changedStructure = rows.map(\.id) != updated.map(\.id)
        rows = updated
        // 系统在侧滑操作与 sheet 收起时可能合并错误的列表更新；结构变化时使用完整新快照。
        if changedStructure { listVersion += 1 }
    }

    private func flowFor(_ transaction: LedgerTransaction) -> CategoryFlow? {
        switch transaction.kind {
        case .expense, .refund: .expense
        case .income: .income
        default: nil
        }
    }

    private func requestDelete(flow: CategoryFlow, name: String, count: Int) {
        deleting = DeletionRequest(flow: flow, name: name, billCount: count)
    }
}

private struct CategoryEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @State private var flow: CategoryFlow = .expense
    @State private var name = ""
    @State private var errorMessage: String?
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        ((try? context.fetch(FetchDescriptor<LedgerStore.Category>())) ?? []).contains { $0.name == trimmed && $0.flow == flow.rawValue }
    }
    var body: some View {
        NavigationStack {
            Form {
                Picker("类型", selection: $flow) {
                    Text("支出").tag(CategoryFlow.expense)
                    Text("收入").tag(CategoryFlow.income)
                }
                .ledgerSegmentedStyle().accessibilityIdentifier("category.flow")
                TextField("分类名称", text: $name, prompt: Text("分类名称").foregroundStyle(LedgerColor.secondary)).accessibilityIdentifier("category.name")
                if duplicate { Text("同类型的分类名称已存在。").foregroundStyle(LedgerColor.expense) }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
            }
            .navigationTitle("新建分类").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try EditingService().addCategory(named: trimmed, flow: flow, into: context)
                            dismiss()
                        } catch { context.rollback(); errorMessage = error.localizedDescription }
                    }.disabled(trimmed.isEmpty || duplicate)
                }
            }
        }
    }
}

private struct CategoryDeletionEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let request: CategoriesTab.DeletionRequest
    let targets: [String]
    @State private var target = ""
    @State private var errorMessage: String?
    var body: some View {
        NavigationStack {
            Form {
                Text(request.billCount > 0 ? "删除前，请为这 \(request.billCount) 笔账单选择接收分类。" : "这个分类下没有账单。")
                if request.billCount > 0 {
                    Picker("接收分类", selection: $target) {
                        Text("请选择").tag("")
                        ForEach(targets, id: \.self) { Text($0).tag($0) }
                    }
                    .ledgerPickerStyle().accessibilityIdentifier("category.moveTarget")
                    if targets.isEmpty { Text("没有其他同类型分类，请先新建接收分类。").foregroundStyle(LedgerColor.secondary) }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(LedgerColor.expense) }
                Button(request.billCount > 0 ? "删除并迁移账单" : "删除分类", role: .destructive) {
                    do {
                        try EditingService().deleteCategory(named: request.name, flow: request.flow, movingBillsTo: target, into: context)
                        let remaining = try context.fetch(FetchDescriptor<LedgerStore.Category>()).contains { $0.flow == request.flow.rawValue && $0.name == request.name }
                        if remaining { errorMessage = "分类仍有账单或接收分类无效，请取消后重新选择。" }
                        else { dismiss() }
                    } catch { context.rollback(); errorMessage = error.localizedDescription }
                }
                .disabled(request.billCount > 0 && !targets.contains(target))
            }
            .navigationTitle("删除「\(request.name)」").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct SubcategoryManager: View {
    struct Item: Identifiable {
        let name: String
        let icon: String
        var id: String { name }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let parent: String
    let flow: CategoryFlow
    @State private var items: [Item] = []
    @State private var editing: Item?
    @State private var deleting: Item?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        Button { editing = item } label: {
                            Label(item.name, systemImage: item.icon)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("subcategory.row.\(item.name)")
                        .swipeActions(allowsFullSwipe: false) {
                            Button("删除", role: .destructive) { deleting = item }
                        }
                    }
                    .onMove { offsets, index in
                        var reordered = items
                        reordered.move(fromOffsets: offsets, toOffset: index)
                        do {
                            try EditingService().setSubcategoryOrder(reordered.map(\.name), in: parent, flow: flow, into: context)
                            items = reordered
                        } catch { context.rollback(); self.error = error.localizedDescription }
                    }
                    Button { editing = Item(name: "", icon: "tag") } label: {
                        Label("添加子分类", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("subcategory.add")
                } footer: {
                    if !items.isEmpty { Text("点按可修改名称和图标，左滑可删除。") }
                }
            }
            .navigationTitle("\(parent) · 子分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { if items.count > 1 { EditButton() } }
            }
            .onAppear(perform: reload)
            .sheet(item: $editing, onDismiss: reload) { item in
                SubcategoryEditor(parent: parent, flow: flow, original: item.name,
                                  name: item.name, icon: item.icon, existing: items.map(\.name))
            }
            .alert("删除子分类？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { item in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    do {
                        try EditingService().deleteSubcategory(named: item.name, in: parent, flow: flow, into: context)
                        reload()
                    } catch { context.rollback(); self.error = error.localizedDescription }
                }
            } message: { item in
                Text("「\(item.name)」下的账单和定时规则将保留在「\(parent)」下。")
            }
            .alert("分类操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func reload() {
        do {
            let categories = try context.fetch(FetchDescriptor<LedgerStore.Category>())
            let category = categories.first { $0.flow == flow.rawValue && $0.name == parent }
            items = (category?.subcategories ?? []).sorted { $0.sortOrder < $1.sortOrder }.map {
                Item(name: $0.name, icon: $0.symbolName ?? TransactionCategorySymbol.icon(for: $0.name))
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct SubcategoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let parent: String
    let flow: CategoryFlow
    let original: String
    @State var name: String
    @State var icon: String
    let existing: [String]
    @State private var error: String?
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool { trimmed != original && existing.contains(trimmed) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("子分类名称", text: $name).accessibilityIdentifier("subcategory.name")
                    if duplicate { Text("该名称已存在。").foregroundStyle(LedgerColor.expense) }
                    if let error { Text(error).foregroundStyle(LedgerColor.expense) }
                }
                Section("图标") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 8)], spacing: 8) {
                        symbolButton("tag", label: "标签")
                        ForEach(ExpenseCatalog.presets.flatMap(\.children), id: \.self) { child in
                            symbolButton(TransactionCategorySymbol.icon(for: child), label: child)
                        }
                    }
                }
            }
            .navigationTitle(original.isEmpty ? "添加子分类" : "编辑子分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try EditingService().saveSubcategory(original: original.isEmpty ? nil : original, name: trimmed,
                                                                 symbol: icon, in: parent, flow: flow, into: context)
                            dismiss()
                        } catch { context.rollback(); self.error = error.localizedDescription }
                    }
                    .disabled(duplicate || trimmed.isEmpty)
                }
            }
        }
    }

    private func symbolButton(_ symbol: String, label: String) -> some View {
        Button { icon = symbol } label: {
            Image(systemName: symbol).font(.title3)
                .foregroundStyle(icon == symbol ? LedgerColor.accent : LedgerColor.secondary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(icon == symbol ? LedgerColor.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if icon == symbol { RoundedRectangle(cornerRadius: 10).stroke(LedgerColor.accent, lineWidth: 1.5) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(icon == symbol ? .isSelected : [])
        .accessibilityIdentifier("subcategory.icon.\(symbol)")
    }
}
