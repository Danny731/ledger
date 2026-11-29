import Foundation

/// Resolves a manually selected ledger day to a timestamp for ordering and posting.
public enum LedgerEntryDate {
    public static func timestamp(for selection: Date, original: Date?, now: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: selection)
        let today = calendar.startOfDay(for: now)

        if let original, calendar.isDate(original, inSameDayAs: day) { return original }
        if day > today { return day }

        if let original {
            let originalDay = calendar.startOfDay(for: original)
            let offset = calendar.dateComponents([.day], from: originalDay, to: day).day ?? 0
            let moved = calendar.date(byAdding: .day, value: offset, to: original) ?? day
            return day == today ? min(moved, now) : moved
        }

        if day == today { return now }
        return calendar.dateInterval(of: .day, for: day)?.end.addingTimeInterval(-1) ?? day
    }
}
