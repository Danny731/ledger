import LedgerCore
import LedgerStore
import SwiftUI
import UniformTypeIdentifiers

/// 导入流程的四步界面。
struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var model = ImportViewModel()
    @State private var showFilePicker = false

    var body: some View {
        NavigationStack {
            Group {
                switch model.stage {
                case .picking: pickingStep
                case .confirming: ConfirmAccountsStep(model: model)
                case .reviewing: ReviewStep(model: model)
                case .done: doneStep
                }
            }
            .navigationTitle("导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .alert("导入失败", isPresented: .init(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
    }

    private var pickingStep: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "选择小青账导出文件",
                systemImage: "square.and.arrow.down",
                description: Text("路径：我的 → 账单管理 → 账单导出。只能导入到空库。")
            )
            Button("选择文件…") { showFilePicker = true }
                .buttonStyle(.borderedProminent)
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: Self.importableTypes) { outcome in
            switch outcome {
            case .success(let url): model.loadFile(url: url)
            case .failure: model.errorText = "无法读取所选文件"
            }
        }
    }

    /// 下载目录里的 CSV 常常没有类型元数据，只按 commaSeparatedText 过滤会把它灰掉，
    /// 所以同时接受 .csv 扩展名的动态类型和纯文本。
    private static let importableTypes: [UTType] = {
        var types: Set<UTType> = [.commaSeparatedText, .plainText, .data]
        if let csv = UTType(filenameExtension: "csv") { types.insert(csv) }
        return Array(types)
    }()

    private var doneStep: some View {
        VStack(spacing: 16) {
            ContentUnavailableView("导入完成", systemImage: "checkmark.circle")
            Button("完成") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// 第二步：逐个确认账户类型和「不计入净资产」。
private struct ConfirmAccountsStep: View {
    @Bindable var model: ImportViewModel

    var body: some View {
        List {
            Section {
                Text("文件：\(model.fileName)，共 \(model.result?.rowCount ?? 0) 行")
                    .font(.footnote).foregroundStyle(LedgerColor.secondary)
            }
            Section("账户") {
                ForEach(model.confirmations, id: \.name) { confirmation in
                    AccountConfirmationRow(model: model, confirmation: confirmation)
                }
            }
            if let issues = nonInfoIssues, !issues.isEmpty {
                Section("需注意（\(issues.count) 条）") {
                    ForEach(issues.prefix(20), id: \.line) { issue in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("第 \(issue.line) 行").font(.caption).foregroundStyle(LedgerColor.secondary)
                            Text(issue.message).font(.footnote)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("下一步：核对") { model.proceedToReview() }
                .frame(maxWidth: .infinity).buttonStyle(.borderedProminent).padding()
        }
    }

    private var nonInfoIssues: [ImportIssue]? {
        model.result?.issues.filter { $0.severity != .info }
    }
}

private struct AccountConfirmationRow: View {
    let model: ImportViewModel
    let confirmation: AccountConfirmation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(confirmation.name).font(.body.weight(.medium))
            Picker("类型", selection: Binding(
                get: { confirmation.isLiability },
                set: { model.updateConfirmation(confirmation.name, isLiability: $0) }
            )) {
                Text("资产账户").tag(false)
                Text("负债账户").tag(true)
            }
            .ledgerSegmentedStyle()
            Toggle("不计入净资产", isOn: Binding(
                get: { confirmation.excludedFromNetWorth },
                set: { model.updateConfirmation(confirmation.name, excludedFromNetWorth: $0) }
            ))
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

/// 第三步：核对页。数字全部来自预演重放。
private struct ReviewStep: View {
    @Environment(\.modelContext) private var context
    @Bindable var model: ImportViewModel

    var body: some View {
        List {
            if let result = model.result, let preview = model.preview {
                Section("账单") {
                    row("文件行数", "\(result.rowCount)")
                    row("导入笔数", "\(result.transactions.count)")
                    row("跳过", "\(result.issues.filter { $0.severity == .error }.count)")
                }
                Section("余额快照") {
                    row("对上", "\(model.checkpointSummary.passed)/\(model.checkpointSummary.total)")
                }
                Section("账户余额") {
                    ForEach(result.accounts, id: \.name) { account in
                        row(
                            account.name + (account.isLiability ? "（负债）" : ""),
                            LedgerFormat.money(preview.balances[account.name] ?? 0)
                        )
                    }
                }
                Section {
                    row("净资产", LedgerFormat.money(preview.netWorth))
                        .font(.body.weight(.semibold))
                    if !preview.excludedFromNetWorth.isEmpty {
                        row("未计入", preview.excludedFromNetWorth.sorted().joined(separator: "、"))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button("确认导入") { model.write(into: context.container) }
                    .frame(maxWidth: .infinity).buttonStyle(.borderedProminent)
                Button("返回修改") { model.backToConfirming() }
                    .frame(maxWidth: .infinity)
            }
            .padding()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LedgerPair { Text(label) } trailing: {
            Text(value).foregroundStyle(LedgerColor.secondary).monospacedDigit()
        }
    }
}
