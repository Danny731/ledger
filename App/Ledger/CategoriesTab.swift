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
                        VStack(alignment: .leading, spacing: 4) {
                            LedgerPair { Text(choice.name) } trailing: {
                                Text("\(choice.billCount) 笔").font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                            if !choice.subcategories.isEmpty {
                                Text(choice.subcategories.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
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
