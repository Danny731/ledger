import Foundation
import Testing
@testable import LedgerCore

struct LedgerEntryDateTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func newEntriesUseSaveTimeDayEndOrDayStart() {
        let now = date(17, hour: 12, minute: 1, second: 2)
        #expect(LedgerEntryDate.timestamp(for: date(17), original: nil, now: now, calendar: calendar) == now)
        #expect(LedgerEntryDate.timestamp(for: date(16), original: nil, now: now, calendar: calendar) ==
                date(16, hour: 23, minute: 59, second: 59))
        #expect(LedgerEntryDate.timestamp(for: date(18, hour: 17), original: nil, now: now, calendar: calendar) == date(18))
    }

    @Test func editedEntriesKeepOriginalTimeOrClampToSaveTimeOnToday() {
        let now = date(17, hour: 12)
        let original = date(16, hour: 18, minute: 49, second: 7).addingTimeInterval(0.25)
        #expect(LedgerEntryDate.timestamp(for: date(16), original: original, now: now, calendar: calendar) == original)
        #expect(LedgerEntryDate.timestamp(for: date(15), original: original, now: now, calendar: calendar) ==
                date(15, hour: 18, minute: 49, second: 7).addingTimeInterval(0.25))
        #expect(LedgerEntryDate.timestamp(for: date(17), original: original, now: now, calendar: calendar) == now)
        #expect(LedgerEntryDate.timestamp(for: date(17), original: date(16, hour: 8), now: now, calendar: calendar) == date(17, hour: 8))
        #expect(LedgerEntryDate.timestamp(for: date(18), original: original, now: now, calendar: calendar) == date(18))
    }
}
