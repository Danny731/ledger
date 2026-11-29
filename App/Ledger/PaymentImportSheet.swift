import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 支付宝/微信账单导入：选文件 → 识别平台 → 账户映射 → 清单确认 → 追加写入（交易号去重）。
struct PaymentImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    var onImported: () -> Void

    enum Stage: Equatable {
        case picking
        case mapping
        case done
    }

    @State private var stage: Stage = .picking
    @State private var showFilePicker = false
    @State private var fileName = ""
    @State private var source: PaymentBill.Source = .alipay
    @State private var result: PaymentBillParseResult?
    @State private var methodToAccount: [String: String] = [:]
    @State private var accountStates: [AccountState] = []
    @State private var summary: EditingService.PaymentImportSummary?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                switch stage {
                case .picking: pickingStep
                case .mapping: mappingStep
                case .done: doneStep
                }
            }
            .navigationTitle("导入支付账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .alert("导入失败", isPresented: .init(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private var pickingStep: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "选择支付宝或微信账单",
                systemImage: "square.and.arrow.down.on.square",
                description: Text("支付宝：我的 → 账单 → ··· → 开具交易流水证明（CSV）。微信：我 → 服务 → 钱包 → 账单 → 下载账单。")
            )
            Button("选择文件…") { showFilePicker = true }
                .buttonStyle(.borderedProminent)
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: Self.importableTypes) { outcome in
            switch outcome {
            case .success(let url): loadFile(url: url)
            case .failure: errorText = "无法读取所选文件"
            }
        }
    }

    /// 下载目录里的文件常无类型元数据，放宽到 csv 扩展名 + 通用数据。
    private static let importableTypes: [UTType] = {
        var types: Set<UTType> = [.commaSeparatedText, .plainText, .data]
        if let csv = UTType(filenameExtension: "csv") { types.insert(csv) }
        return Array(types)
    }()

    private func loadFile(url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            errorText = "无法读取所选文件"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            errorText = "无法读取文件内容"
            return
        }

        let isWeChat = url.lastPathComponent.contains("微信支付")
        // 先按文件名猜平台，解析失败再换另一个。
        do {
            try present(parsed: isWeChat ? PaymentBillParser.parseWeChat(data) : PaymentBillParser.parseAlipay(data),
                        source: isWeChat ? .wechat : .alipay, fileName: url.lastPathComponent)
        } catch {
            do {
                try present(parsed: isWeChat ? PaymentBillParser.parseAlipay(data) : PaymentBillParser.parseWeChat(data),
                            source: isWeChat ? .alipay : .wechat, fileName: url.lastPathComponent)
            } catch {
                errorText = "不是支付宝/微信账单文件：\((error as? PaymentBillParseError).map(describe) ?? error.localizedDescription)"
            }
        }
    }

    private func describe(_ error: PaymentBillParseError) -> String {
        switch error {
        case .notABillFile(let message): return message
        case .encodingProblem: return "编码无法识别（需要 UTF-8 或 GB18030）"
        }
    }

    private func present(parsed: PaymentBillParseResult, source: PaymentBill.Source, fileName: String) throws {
        self.source = source
        self.result = parsed
        self.fileName = fileName
        accountStates = (try? LibraryService().loadAccountStates(from: context)) ?? []
        let active = accountStates.filter { !$0.isInactive }
        let fallback = source == .alipay ? "支付宝" : "微信钱包"
        methodToAccount = Dictionary(
            uniqueKeysWithValues: distinctMethods.map { method in
                (method, Self.guessAccount(for: method, in: active, fallback: fallback))
            }
        )
        stage = .mapping
    }

    /// 出现在账单里的全部支付方式（去重，保持出现顺序）。
    private var distinctMethods: [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for bill in result?.bills ?? [] where !seen.contains(bill.paymentMethod) {
            seen.insert(bill.paymentMethod)
            ordered.append(bill.paymentMethod)
        }
        return ordered
    }

    /// 「中国银行(1234)」→ 找名字含「中国银行」的账户；「余额/零钱」→ 平台账户；否则 fallback。
    static func guessAccount(for method: String, in accounts: [AccountState], fallback: String) -> String {
        if let exact = accounts.first(where: { $0.name == method })?.name { return exact }
        let base = method.contains("(") ? String(method[..<method.firstIndex(of: "(")!]) : method
        if let partial = accounts.first(where: { $0.name.contains(base) || base.contains($0.name) })?.name {
            return partial
        }
        return accounts.contains(where: { $0.name == fallback }) ? fallback : ""
    }

    private var hasValidAccountMappings: Bool {
        let activeNames = Set(accountStates.filter { !$0.isInactive }.map(\.name))
        return distinctMethods.allSatisfy { activeNames.contains(methodToAccount[$0] ?? "") }
    }

    private var mappingStep: some View {
        List {
            Section {
                Text("\(platformName) · \(fileName)\n可导入 \(result?.bills.count ?? 0) 笔，跳过 \(result?.skipped.count ?? 0) 笔")
                    .font(.footnote).foregroundStyle(LedgerColor.secondary)
            }
            if !distinctMethods.isEmpty {
                Section("支付方式 → 账户") {
                    ForEach(distinctMethods, id: \.self) { method in
                        Picker(method, selection: Binding(
                            get: { methodToAccount[method] ?? "" },
                            set: { methodToAccount[method] = $0 }
                        )) {
                            Text("请选择账户").tag("")
                            ForEach(accountStates.filter { !$0.isInactive }, id: \.name) { state in
                                Text(state.name).tag(state.name)
                            }
                        }
                    }
                }
            }
            if !hasValidAccountMappings {
                Section {
                    Text("请为每种支付方式选择一个可用账户后再导入。")
                        .font(.footnote).foregroundStyle(LedgerColor.expense)
                }
            }
            if let bills = result?.bills, !bills.isEmpty {
                Section("账单预览（前 50 笔）") {
                    ForEach(bills.prefix(50)) { bill in
                        LedgerPair {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bill.counterparty.isEmpty ? bill.item : "\(bill.counterparty) · \(bill.item)")
                                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                Text([LedgerFormat.date(bill.date, pattern: "M月d日"),
                                      methodToAccount[bill.paymentMethod]].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                        } trailing: {
                            Text((bill.kind == .income ? "+" : "−") + LedgerFormat.money(bill.amount))
                                .monospacedDigit()
                                .foregroundStyle(bill.kind == .income ? LedgerColor.income : Color.primary)
                        }
                    }
                }
            }
            if let skipped = result?.skipped, !skipped.isEmpty {
                Section("跳过（\(skipped.count) 笔）") {
                    ForEach(skipped.prefix(20), id: \.detail) { skip in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skip.reason).font(.caption).foregroundStyle(LedgerColor.secondary)
                            Text(skip.detail).font(.footnote)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("导入 \(result?.bills.count ?? 0) 笔") { commit() }
                .frame(maxWidth: .infinity).buttonStyle(.borderedProminent).padding()
                .disabled(result?.bills.isEmpty != false || !hasValidAccountMappings)
        }
    }

    private var doneStep: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "导入完成",
                systemImage: "checkmark.circle",
                description: Text(summary.map { "新导入 \($0.imported) 笔，重复跳过 \($0.duplicates) 笔。" } ?? "")
            )
            Button("完成") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    private var platformName: String {
        source == .alipay ? "支付宝" : "微信"
    }

    private func commit() {
        guard let bills = result?.bills else { return }
        do {
            summary = try EditingService().importPaymentBills(bills, paymentMethodToAccount: methodToAccount, into: context)
            stage = .done
            onImported()
        } catch {
            context.rollback()
            errorText = "写入失败：\(error.localizedDescription)"
        }
    }
}
