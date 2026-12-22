import Foundation
import LedgerCore
import SwiftData

/// 调整账单归属只写入 cardPostingDate，原始日期和余额生效时间不变。
public struct CardPostingService: Sendable {
    public enum Target: Equatable, Sendable {
        case next
        case automatic
        case posted(Date)

        /// 预览和保存共用此规则。「下一期」始终以最初的消费和生效日期为基准。
        public func postingDate(for bill: LedgerTransaction, dayOfMonth: Int, calendar: Calendar) throws -> Date? {
            switch self {
            case .automatic:
                return nil
            case .next:
                guard let start = CreditCardStatement.nextPeriodStart(for: bill, dayOfMonth: dayOfMonth, calendar: calendar)
                else { throw Problem.invalidDate }
                return start
            case .posted(let posted):
                guard posted.timeIntervalSinceReferenceDate.isFinite else { throw Problem.invalidDate }
                let start = calendar.startOfDay(for: posted)
                guard start >= calendar.startOfDay(for: max(bill.date, bill.effectiveDate)) else {
                    throw Problem.invalidDate
                }
                return start
            }
        }
    }

    public enum Problem: LocalizedError, Equatable {
        case invalidCard, invalidSelection, invalidDate

        public var errorDescription: String? {
            switch self {
            case .invalidCard: "请选择已设置每月账单日的信用卡。"
            case .invalidSelection: "请选择同一张信用卡已生效的普通支出或退款。分期请在分期管理中调整。"
            case .invalidDate: "入账日不能早于所选账单的消费日或生效日。"
            }
        }
    }

    private let saveChanges: @Sendable (ModelContext) throws -> Void

    public init() { saveChanges = { try $0.save() } }
    init(saveChanges: @escaping @Sendable (ModelContext) throws -> Void) { self.saveChanges = saveChanges }

    /// 需要完整账本以识别分期购买，包括尚未计入账单的分期。
    public static func eligible(_ bills: [LedgerTransaction], account: String, asOf now: Date) -> [LedgerTransaction] {
        let purchases = Set(bills.compactMap(\.installmentPurchaseID))
        return bills.filter {
            canAdjust($0, account: account, purchases: purchases, asOf: now)
        }.sorted { ($0.date, $0.sequence, $0.id) > ($1.date, $1.sequence, $1.id) }
    }

    private static func canAdjust(_ bill: LedgerTransaction, account: String, purchases: Set<String>, asOf now: Date) -> Bool {
        (bill.kind == .expense || bill.kind == .refund) && bill.account == account
            && bill.date <= now && !bill.isPending(asOf: now)
            && bill.installmentPurchaseID == nil && !purchases.contains(bill.id)
    }

    public func apply(_ ids: Set<String>, account: String, target: Target, asOf now: Date,
                      in context: ModelContext) throws {
        guard !ids.isEmpty, !ids.contains("") else { throw Problem.invalidSelection }
        let cards = try context.fetch(FetchDescriptor<Account>(predicate: #Predicate { $0.name == account }))
        guard cards.count == 1, let card = cards.first, card.isLiability,
              let day = card.creditStatementDay, (1...31).contains(day) else { throw Problem.invalidCard }

        let records = try context.fetch(FetchDescriptor<Transaction>())
        let selected = records.filter { ids.contains($0.id) }
        guard selected.count == ids.count, Set(selected.map(\.id)) == ids else { throw Problem.invalidSelection }
        let purchases = Set(records.map(\.installmentPurchaseID))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = XiaoqingImporter.exportTimeZone
        // 在写入前计算每笔的目标日期，避免部分成功或重复顺延。
        let changes = try selected.compactMap { record -> (Transaction, Date?)? in
            let bill = record.toValue()
            guard Self.canAdjust(bill, account: account, purchases: purchases, asOf: now) else {
                throw Problem.invalidSelection
            }
            let date = try target.postingDate(for: bill, dayOfMonth: day, calendar: calendar)
            return date == record.cardPostingDate ? nil : (record, date)
        }
        guard !changes.isEmpty else { return }

        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            for (record, date) in changes { record.cardPostingDate = date }
            try saveChanges(context)
        } catch {
            context.rollback()
            throw error
        }
    }
}
