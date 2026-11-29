import Foundation

public struct BillFilter: Equatable, Sendable {
    public enum Category: Hashable, Sendable {
        case named(String)
        case uncategorized

        public init(_ name: String?) {
            if let name, !name.isEmpty {
                self = .named(name)
            } else {
                self = .uncategorized
            }
        }
    }

    public var days: ClosedRange<Date>?
    public var account: String?
    public var category: Category?
    public var subcategories: Set<String>
    public var kind: TransactionKind?
    public var tag: String?

    public init(days: ClosedRange<Date>? = nil, account: String? = nil, category: Category? = nil,
                subcategories: Set<String> = [], kind: TransactionKind? = nil, tag: String? = nil) {
        self.days = days
        self.account = account
        self.category = category
        self.subcategories = subcategories
        self.kind = kind
        self.tag = tag
    }

    public var isActive: Bool { self != BillFilter() }

    /// 日期范围包含首尾两天。账户命中转出或转入任意一侧。
    /// 多选子分类命中任意一项时通过，空集合包含所有子分类和未设子分类的账单。
    public func matching(_ bills: [LedgerTransaction], calendar: Calendar) -> [LedgerTransaction] {
        guard isActive else { return bills }
        let firstDay = days.map { calendar.startOfDay(for: $0.lowerBound) }
        let nextDay = days.flatMap { calendar.dateInterval(of: .day, for: $0.upperBound)?.end }
        return bills.filter { bill in
            if let firstDay, bill.date < firstDay { return false }
            if let nextDay, bill.date >= nextDay { return false }
            if let account, bill.account != account && bill.toAccount != account { return false }
            if let category, Category(bill.category) != category { return false }
            if !subcategories.isEmpty {
                guard let child = bill.subcategory, subcategories.contains(child) else { return false }
            }
            if let kind, bill.kind != kind { return false }
            if let tag, !bill.tags.contains(tag) { return false }
            return true
        }
    }
}
