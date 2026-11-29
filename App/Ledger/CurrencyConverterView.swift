import LedgerCore
import SwiftData
import SwiftUI

struct ForeignExpenseSummary: View {
    let expense: ForeignExpense

    var body: some View {
        LedgerValueRow(title: "原币金额", value: "\(NSDecimalNumber(decimal: expense.amount).stringValue) \(expense.currency)")
        if let rate = expense.cnyPerUnit, let date = expense.rateDate {
            Text("1 \(expense.currency) = \(NSDecimalNumber(decimal: rate).stringValue) CNY")
            Text("Frankfurter 参考汇率 · \(date)").font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("缺少参考汇率，请按实际人民币扣款记账。").foregroundStyle(.secondary)
        }
    }
}

enum CurrencyRateService {
    static func latest() async throws -> ExchangeRates {
        let data: Data
        #if UI_TESTING
        if ProcessInfo.processInfo.arguments.contains("--fx-offline") { throw URLError(.notConnectedToInternet) }
        data = Data(#"{"base":"CNY","date":"2026-11-16","rates":{"JPY":20,"USD":0.14,"EUR":0.13}}"#.utf8)
        #else
        let url = URL(string: "https://api.frankfurter.dev/v1/latest?base=CNY")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (body, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        data = body
        #endif
        let result = try JSONDecoder().decode(ExchangeRates.self, from: data)
        guard result.isValid else { throw URLError(.cannotParseResponse) }
        return result
    }
}

struct CurrencyConverterView: View {
    let model: AppModel
    @Environment(\.modelContext) private var context
    @AppStorage("exchangeRateSnapshot") private var cachedData = Data()
    @AppStorage("exchangeSourceCurrency") private var currency = "USD"
    @AppStorage("exchangeVisibleCurrencies") private var visibleCurrencies = "USD,JPY,EUR,HKD,GBP,AUD,CAD,SGD"
    @State private var showingCurrencies = false
    @State private var expression = ""
    @State private var rates: ExchangeRates?
    @State private var status = ""
    @State private var refreshing = false
    @State private var requestID = 0
    private struct Entry: Identifiable {
        let id = UUID()
        let expense: ForeignExpense
    }
    @State private var entry: Entry?

    private let common = ["USD", "JPY", "EUR", "HKD", "GBP", "AUD", "CAD", "SGD"]
    private var currencies: [String] {
        let codes = visibleCurrencies.split(separator: ",").map(String.init)
        let valid = codes.filter { $0 != "CNY" && $0.utf8.count == 3 && $0.utf8.allSatisfy { (65...90).contains($0) } }
        return valid.isEmpty ? common : Array(Set(valid)).sorted {
            let left = common.firstIndex(of: $0) ?? common.count
            let right = common.firstIndex(of: $1) ?? common.count
            return left == right ? $0 < $1 : left < right
        }
    }
    private var availableCurrencies: [String] {
        Array(Set(common + (rates?.rates.keys.map { $0 } ?? []) + currencies)).filter { $0 != "CNY" }.sorted()
    }
    private func expense(for amount: Decimal) -> ForeignExpense? {
        if let rates, rates.rates[currency] != nil {
            return rates.expense(amount: amount, currency: currency)
        }
        return ForeignExpense(currency: currency, amount: amount, cnyPerUnit: nil, rateDate: nil)
    }

    var body: some View {
        let sourceAmount = CurrencyExpression.amount(expression)
        let expense = sourceAmount.flatMap { self.expense(for: $0) }
        Form {
            Section {
                Picker("原币", selection: $currency) {
                    ForEach(currencies, id: \.self) { code in
                        Text("\(Locale(identifier: "zh_CN").localizedString(forCurrencyCode: code) ?? code)（\(code)）").tag(code)
                    }
                }
                .ledgerPickerStyle()
                .accessibilityIdentifier("exchange.source")
                TextField("原币金额或算式", text: $expression, prompt: Text("如 1280 + 350"))
                    .keyboardType(.numbersAndPunctuation)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("exchange.amount")
                if !expression.isEmpty && expense == nil {
                    Text(sourceAmount == nil ? "请输入有效的正金额或四则算式。" : "折算金额超出可记账范围。")
                        .foregroundStyle(LedgerColor.secondary)
                        .accessibilityIdentifier("exchange.amountIssue")
                }
                if let expense {
                    if let cents = expense.estimatedCents {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("折合人民币").font(.subheadline).foregroundStyle(LedgerColor.secondary)
                            LedgerSummaryAmount(amount: cents, prominent: true)
                                .accessibilityIdentifier("exchange.cny")
                        }
                    }
                    ForeignExpenseSummary(expense: expense)
                    Button {
                        entry = Entry(expense: expense)
                    } label: {
                        Text("记一笔").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .ledgerProminentAction()
                    .accessibilityIdentifier("exchange.record")
                }
            }
            Section {
                NavigationLink {
                    ExchangeHistoryView(currency: currency)
                } label: {
                    Label("历史走势", systemImage: "chart.xyaxis.line")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("exchange.history")
            }
            if let expense {
                if let rates, let rate = expense.cnyPerUnit,
                   currencies.contains(where: { $0 != currency && rates.rates[$0] != nil }) {
                    Section("其他常用币种") {
                        ForEach(currencies.filter { $0 != currency }, id: \.self) { code in
                            if let units = rates.rates[code] {
                                LedgerValueRow(title: code, value: (expense.amount * rate * units)
                                    .formatted(.number.precision(.fractionLength(code == "JPY" ? 0 : 2))))
                                    .accessibilityIdentifier("exchange.result.\(code)")
                            }
                        }
                    }
                }
            }
            Section {
                Button("刷新汇率") { requestID += 1 }.disabled(refreshing)
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("汇率换算")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("显示币种", systemImage: "slider.horizontal.3") { showingCurrencies = true }
                    .accessibilityIdentifier("exchange.currencies")
            }
        }
        .onAppear { ensureVisibleSource() }
        .onChange(of: visibleCurrencies) { _, _ in ensureVisibleSource() }
        .sheet(isPresented: $showingCurrencies) {
            CurrencyVisibilitySettings(currencies: availableCurrencies, selected: currencies) { selected in
                visibleCurrencies = selected.joined(separator: ",")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: requestID) { await refresh() }
        .sheet(item: $entry) { entry in
            TransactionForm(mode: .create, presetForeignExpense: entry.expense) {
                expression = ""
                model.reload(context: context)
            }
        }
    }

    private func ensureVisibleSource() {
        if !currencies.contains(currency), let first = currencies.first { currency = first }
    }

    @MainActor private func refresh() async {
        if rates == nil, let cache = try? JSONDecoder().decode(ExchangeRates.self, from: cachedData), cache.isValid {
            rates = cache
        }
        refreshing = true
        defer { refreshing = false }
        status = "正在更新参考汇率…"
        do {
            let latest = try await CurrencyRateService.latest()
            try Task.checkCancellation()
            rates = latest
            cachedData = try JSONEncoder().encode(latest)
            status = "Frankfurter · 汇率日期 \(latest.date)"
        } catch {
            guard !Task.isCancelled else { return }
            status = rates.map { "更新失败，使用缓存汇率 · \($0.date)" } ?? "暂无汇率。输入原币金额后可手填实际人民币扣款。"
        }
    }
}


private struct CurrencyVisibilitySettings: View {
    let currencies: [String]
    @State var selected: [String]
    let onSave: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var matchingCurrencies: [String] {
        currencies.filter { search.isEmpty || label($0).localizedCaseInsensitiveContains(search) }
    }

    private func label(_ code: String) -> String {
        "\(Locale(identifier: "zh_CN").localizedString(forCurrencyCode: code) ?? code)（\(code)）"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(matchingCurrencies, id: \.self) { code in
                        Toggle(label(code), isOn: Binding(
                            get: { selected.contains(code) },
                            set: { enabled in
                                if enabled { selected.append(code) }
                                else if selected.count > 1 { selected.removeAll { $0 == code } }
                            }
                        ))
                        .disabled(selected.count == 1 && selected.contains(code))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("exchange.visible.\(code)")
                    }
                } footer: {
                    Text("至少保留一种外币。人民币始终作为折算目标。")
                }
            }
            .searchable(text: $search, prompt: "搜索币种名称或代码")
            .navigationTitle("显示币种")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onSave(selected)
                        dismiss()
                    }
                    .accessibilityIdentifier("exchange.currencies.save")
                }
            }
        }
    }
}
