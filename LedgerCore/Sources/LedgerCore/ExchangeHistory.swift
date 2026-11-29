import Foundation

public struct ExchangeHistoryRange: Equatable, Hashable, Sendable {
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }
    public static let earliest = day("1999-01-04")!
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = Self.calendar.startOfDay(for: start)
        self.end = Self.calendar.startOfDay(for: end)
    }

    public static func recent(days: Int, now: Date) -> Self {
        let end = calendar.startOfDay(for: now)
        return Self(start: calendar.date(byAdding: .day, value: 1 - days, to: end)!, end: end)
    }

    public func isValid(asOf now: Date) -> Bool {
        start >= Self.earliest && start <= end && end <= Self.calendar.startOfDay(for: now)
    }

    public static func day(_ text: String) -> Date? {
        guard ExchangeRates.validDay(text) else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func label(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

public struct ExchangeHistoryPoint: Identifiable, Equatable, Sendable {
    public let date: Date
    public let rate: Decimal
    public var id: Date { date }

    public init(date: Date, rate: Decimal) {
        self.date = date
        self.rate = rate
    }
}

/// The historical endpoint quotes CNY per foreign unit directly.
public struct ExchangeHistoryResponse: Decodable, Sendable {
    public let base: String
    public let rates: [String: [String: Decimal]]

    public func points(currency: String, range: ExchangeHistoryRange) throws -> [ExchangeHistoryPoint] {
        guard base == currency else { throw URLError(.cannotParseResponse) }
        return try rates.compactMap { day, values in
            guard let date = ExchangeHistoryRange.day(day) else { throw URLError(.cannotParseResponse) }
            // The API may include the previous working day before the requested start.
            guard date >= range.start && date <= range.end else { return nil }
            guard let rate = values["CNY"] else { return nil }
            guard rate > 0 else { throw URLError(.cannotParseResponse) }
            return ExchangeHistoryPoint(date: date, rate: rate)
        }.sorted { $0.date < $1.date }
    }
}
