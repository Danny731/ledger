import Charts
import LedgerCore
import SwiftUI

extension CurrencyRateService {
    static func history(currency: String, range: ExchangeHistoryRange) async throws -> [ExchangeHistoryPoint] {
        #if UI_TESTING
        if ProcessInfo.processInfo.arguments.contains("--fx-history-offline") { throw URLError(.notConnectedToInternet) }
        var day = range.start
        var points: [ExchangeHistoryPoint] = []
        while day <= range.end {
            if !ExchangeHistoryRange.calendar.isDateInWeekend(day) {
                points.append(.init(date: day, rate: Decimal(700 + points.count) / 100))
            }
            day = ExchangeHistoryRange.calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return points
        #else
        let dates = "\(ExchangeHistoryRange.label(range.start))..\(ExchangeHistoryRange.label(range.end))"
        let url = URL(string: "https://api.frankfurter.dev/v1/\(dates)?base=\(currency)&symbols=CNY")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(ExchangeHistoryResponse.self, from: data).points(currency: currency, range: range)
        #endif
    }
}

struct ExchangeHistoryView: View {
    let currency: String
    @State private var period = 7
    @State private var customRange = ExchangeHistoryRange.recent(days: 30, now: LedgerClock.now)
    @State private var editingRange = false
    @State private var points: [ExchangeHistoryPoint] = []
    @State private var selectedDate = LedgerClock.now
    @State private var loading = false
    @State private var error: String?
    @State private var retry = 0

    private var range: ExchangeHistoryRange {
        period == 0 ? customRange : .recent(days: period, now: LedgerClock.now)
    }
    private struct Request: Equatable {
        let range: ExchangeHistoryRange
        let currency: String
        let retry: Int
    }
    private var selectedPoint: ExchangeHistoryPoint? {
        points.first { ExchangeHistoryRange.calendar.isDate($0.date, inSameDayAs: selectedDate) }
    }

    var body: some View {
        List {
            Section {
                Picker("日期范围", selection: $period) {
                    Text("7天").tag(7)
                    Text("30天").tag(30)
                    Text("90天").tag(90)
                    Text("自定义").tag(0)
                }
                .ledgerSegmentedStyle()
                .accessibilityIdentifier("exchange.history.period")
                if period == 0 {
                    Button("选择日期范围") { editingRange = true }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("exchange.history.custom")
                }
                Text("\(ExchangeHistoryRange.label(range.start)) — \(ExchangeHistoryRange.label(range.end))")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("exchange.history.range")
            }
            Section("1 \(currency) 折合人民币") {
                if loading {
                    ProgressView("正在加载历史汇率…")
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }.frame(minHeight: 44)
                        .accessibilityIdentifier("exchange.history.retry")
                } else if points.isEmpty {
                    Text("所选范围没有已发布的汇率。").foregroundStyle(.secondary)
                } else {
                    historyChart
                    DatePicker("查看日期", selection: $selectedDate, in: range.start...range.end, displayedComponents: .date)
                        .accessibilityIdentifier("exchange.history.date")
                    if let point = selectedPoint {
                        Text("\(ExchangeHistoryRange.label(point.date)) · 1 \(currency) = \(rateLabel(point.rate)) CNY")
                            .monospacedDigit()
                            .accessibilityIdentifier("exchange.history.selected")
                    } else {
                        Text("\(ExchangeHistoryRange.label(selectedDate)) 未发布汇率")
                            .accessibilityIdentifier("exchange.history.selected")
                    }
                }
                Text("Frankfurter 参考汇率。周末和休市日可能没有报价，图表仅显示已发布日期。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !loading && error == nil && !points.isEmpty {
                Section {
                    DisclosureGroup("每日汇率") {
                        ForEach(points.reversed()) { point in
                            Button {
                                selectedDate = point.date
                            } label: {
                                LedgerPair {
                                    Text(ExchangeHistoryRange.label(point.date))
                                } trailing: {
                                    Text("\(rateLabel(point.rate)) CNY").monospacedDigit()
                                }
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("exchange.history.day.\(ExchangeHistoryRange.label(point.date))")
                        }
                    }
                }
            }
        }
        .navigationTitle("\(currency) 历史走势")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Request(range: range, currency: currency, retry: retry)) { await load() }
        .sheet(isPresented: $editingRange) {
            ExchangeHistoryRangeSheet(range: customRange) { customRange = $0 }
        }
    }

    private var historyChart: some View {
        Chart {
            ForEach(points) { point in
                LineMark(x: .value("日期", point.date), y: .value("人民币", NSDecimalNumber(decimal: point.rate).doubleValue))
                    .foregroundStyle(LedgerColor.accent)
                PointMark(x: .value("日期", point.date), y: .value("人民币", NSDecimalNumber(decimal: point.rate).doubleValue))
                    .foregroundStyle(LedgerColor.accent)
                    .accessibilityLabel(ExchangeHistoryRange.label(point.date))
                    .accessibilityValue("\(rateLabel(point.rate)) CNY")
            }
            if let point = selectedPoint {
                RuleMark(x: .value("选中日期", point.date)).foregroundStyle(.secondary)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .frame(height: 240)
        .accessibilityIdentifier("exchange.history.chart")
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        guard frame.contains(location),
                              let date: Date = proxy.value(atX: location.x - frame.minX),
                              let nearest = points.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) else { return }
                        selectedDate = nearest.date
                    }
            }
        }
    }

    private func rateLabel(_ rate: Decimal) -> String {
        rate.formatted(.number.precision(.fractionLength(2...8)))
    }

    @MainActor private func load() async {
        let requestedRange = range
        loading = true
        error = nil
        points = []
        do {
            let result = try await CurrencyRateService.history(currency: currency, range: requestedRange)
            try Task.checkCancellation()
            points = result
            selectedDate = result.last?.date ?? requestedRange.end
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "历史汇率加载失败，请检查网络后重试。"
            loading = false
        }
    }
}

private struct ExchangeHistoryRangeSheet: View {
    @State var range: ExchangeHistoryRange
    let onSave: (ExchangeHistoryRange) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("开始日期", selection: Binding(get: { range.start }, set: {
                    range = .init(start: $0, end: range.end)
                }), in: ExchangeHistoryRange.earliest...LedgerClock.now, displayedComponents: .date)
                .accessibilityIdentifier("exchange.history.start")
                DatePicker("结束日期", selection: Binding(get: { range.end }, set: {
                    range = .init(start: range.start, end: $0)
                }), in: ExchangeHistoryRange.earliest...LedgerClock.now, displayedComponents: .date)
                .accessibilityIdentifier("exchange.history.end")
                if !range.isValid(asOf: LedgerClock.now) {
                    Text("结束日期须不早于开始日期。").foregroundStyle(LedgerColor.expense)
                }
            }
            .navigationTitle("选择日期范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { onSave(range); dismiss() }
                        .disabled(!range.isValid(asOf: LedgerClock.now))
                        .accessibilityIdentifier("exchange.history.apply")
                }
            }
        }
    }
}
