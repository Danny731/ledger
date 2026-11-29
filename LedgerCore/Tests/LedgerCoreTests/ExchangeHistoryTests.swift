import Foundation
import Testing
@testable import LedgerCore

struct ExchangeHistoryTests {
    @Test func recentRangesCountCalendarDaysIncludingToday() throws {
        let now = try #require(ExchangeHistoryRange.day("2026-11-17")).addingTimeInterval(18 * 3600)
        for (days, start) in [(7, "2026-11-11"), (30, "2026-10-19"), (90, "2026-08-20")] {
            let range = ExchangeHistoryRange.recent(days: days, now: now)
            #expect(ExchangeHistoryRange.label(range.start) == start)
            #expect(ExchangeHistoryRange.label(range.end) == "2026-11-17")
            #expect(range.isValid(asOf: now))
        }
        let leapDay = try #require(ExchangeHistoryRange.day("2024-03-01"))
        #expect(ExchangeHistoryRange.label(ExchangeHistoryRange.recent(days: 7, now: leapDay).start) == "2024-02-24")
    }

    @Test func customRangesValidateOrderAndFutureDates() throws {
        let now = try #require(ExchangeHistoryRange.day("2026-11-17"))
        let start = try #require(ExchangeHistoryRange.day("2026-10-01"))
        #expect(ExchangeHistoryRange(start: start, end: now).isValid(asOf: now))
        #expect(ExchangeHistoryRange(start: now, end: now).isValid(asOf: now))
        #expect(!ExchangeHistoryRange(start: now, end: start).isValid(asOf: now))
        #expect(!ExchangeHistoryRange(start: start, end: now.addingTimeInterval(86400)).isValid(asOf: now))
        #expect(!ExchangeHistoryRange(start: .distantPast, end: now).isValid(asOf: now))
        #expect(ExchangeHistoryRange.day("2026-02-30") == nil)
    }

    @Test func historyKeepsQuoteDirectionPrecisionAndOnlyPublishedDaysInRange() throws {
        let response = try JSONDecoder().decode(ExchangeHistoryResponse.self, from: Data(#"""
        {"base":"JPY","rates":{
          "2026-11-13":{"CNY":0.04617},
          "2026-11-16":{"CNY":0.04618234},
          "2026-11-17":{"CNY":0.04619}
        }}
        """#.utf8))
        let range = ExchangeHistoryRange(start: ExchangeHistoryRange.day("2026-11-14")!,
                                         end: ExchangeHistoryRange.day("2026-11-17")!)
        let points = try response.points(currency: "JPY", range: range)
        #expect(points.map { ExchangeHistoryRange.label($0.date) } == ["2026-11-16", "2026-11-17"])
        #expect(points.first?.rate == Decimal(string: "0.04618234"))
        let weekend = ExchangeHistoryRange(start: range.start, end: range.start)
        #expect(try response.points(currency: "JPY", range: weekend).isEmpty)
        #expect(throws: URLError.self) { try response.points(currency: "USD", range: range) }
        let invalid = try JSONDecoder().decode(ExchangeHistoryResponse.self, from: Data(
            #"{"base":"JPY","rates":{"2026-11-16":{"CNY":0}}}"#.utf8))
        #expect(throws: URLError.self) { try invalid.points(currency: "JPY", range: range) }
    }
}
