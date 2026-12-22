import Foundation
import LedgerCore
import SwiftData

public enum ExpenseCatalog {
    public static let presets: [(name: String, children: [String])] = [
        ("餐饮", ["三餐", "奶茶咖啡", "饮料", "食材", "零食", "聚餐"]),
        ("购物", ["数码", "谷子", "服饰鞋帽", "家电"]),
        ("交通", ["打车", "共享单车", "公交地铁", "火车", "飞机"]),
        ("娱乐", ["游戏", "文娱活动", "休闲娱乐"]),
        ("会员/通讯", ["通讯费", "会员订阅"]),
        ("居住", ["房租", "物业水电", "保洁", "酒店"]),
        ("日常", ["日用品", "家居用品", "快递", "个人护理", "生活服务"]),
        ("人情", ["孝心", "送礼", "红包随礼", "请客"]),
        ("医疗", ["药品", "看病", "体检"]),
        ("旅游", ["签证证件", "景点门票", "旅行服务"]),
        ("其他", [])
    ]

    /// 旧目录中含义明确的路径。未细分的支出不根据备注推断分类。
    public static func mappedPath(parent: String, child: String) -> (String, String) {
        switch (parent, child) {
        case ("住宿", _): ("居住", child)
        case ("餐饮", "夜宵"): ("餐饮", "三餐")
        case ("餐饮", "甜品"): ("餐饮", "")
        case ("购物", "美妆"), ("日常", "理发"): ("日常", "个人护理")
        case ("购物", "手办"), ("购物", "玩偶"), ("购物", "动漫周边"): ("购物", "谷子")
        case ("购物", "包包"): ("购物", "服饰鞋帽")
        case ("娱乐", "电影"), ("娱乐", "演出"), ("娱乐", "展会"), ("娱乐", "展会活动"): ("娱乐", "文娱活动")
        case ("会员/通讯", "话费"), ("会员/通讯", "宽带"): ("会员/通讯", "通讯费")
        case ("会员/通讯", "购物会员"), ("会员/通讯", "云存储"), ("会员/通讯", "AI 订阅"): ("会员/通讯", "会员订阅")
        case ("人情", "份子钱"), ("人情", "红包"): ("人情", "红包随礼")
        default: (parent, child)
        }
    }

    /// 两个旧名称用途混杂。保留账单上的名称，供搜索、筛选和手动整理。
    public static func isHistorical(parent: String, child: String) -> Bool {
        (parent == "购物" && child == "日常") || (parent == "会员/通讯" && child == "充值")
    }

    /// 只更新可选目录。旧账单（含退款）、预算和定时规则保留原路径，由用户确认后另行修改。
    public static func installIfNeeded(in context: ModelContext) throws {
        let all = try context.fetch(FetchDescriptor<Category>())
        guard !all.contains(where: { $0.expensePresetsInstalled == true }) else { return }
        let categories = all.filter { $0.flow == CategoryFlow.expense.rawValue }
        // 空库留给首次导入或备份恢复。
        if categories.isEmpty, try context.fetchCount(FetchDescriptor<Account>()) == 0,
           try context.fetchCount(FetchDescriptor<Transaction>()) == 0 { return }

        let hasOldBudget = try context.fetch(FetchDescriptor<Budget>()).contains { $0.category == "住宿" }
        let hasOldRule = try context.fetch(FetchDescriptor<RecurringRule>()).contains {
            $0.ruleKind == .expense && $0.category == "住宿"
        }
        let keepSeparate = hasOldBudget || hasOldRule
        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            let firstIndex = min(categories.map(\.sortOrder).max() ?? -1, Int.max - presets.count) + 1
            var catalog = [String: Category]()
            for category in categories.sorted(by: { $0.sortOrder < $1.sortOrder }) {
                let old = category.name
                let name = old == "住宿" && !keepSeparate ? "居住" : old
                let parent = catalog[name] ?? category
                parent.name = name
                parent.expensePresetsInstalled = true
                catalog[name] = parent
                var names = Set(parent === category ? [] : parent.subcategories.map(\.name))
                for sub in category.subcategories.sorted(by: { $0.sortOrder < $1.sortOrder }) {
                    let mapped = keepSeparate && name == "住宿" ? (name, sub.name) : mappedPath(parent: name, child: sub.name)
                    if mapped != (name, sub.name) || isHistorical(parent: name, child: sub.name)
                        || !names.insert(sub.name).inserted {
                        sub.category = nil
                        context.delete(sub)
                    } else if parent !== category {
                        sub.category = parent
                    }
                }
                if parent !== category { context.delete(category) }
            }
            for (index, preset) in presets.enumerated() {
                let parent: Category
                if let existing = catalog[preset.name] {
                    parent = existing
                } else {
                    parent = Category(flow: .expense, name: preset.name, sortOrder: firstIndex + index)
                    parent.expensePresetsInstalled = true
                    context.insert(parent)
                }
                let existing = parent.subcategories.sorted { $0.sortOrder < $1.sortOrder }
                for (index, name) in preset.children.enumerated() {
                    let sub = existing.first { $0.name == name } ?? Subcategory(name: name)
                    if sub.category == nil {
                        context.insert(sub)
                        sub.category = parent
                    }
                    sub.sortOrder = index
                }
                for (index, sub) in existing.filter({ !preset.children.contains($0.name) }).enumerated() {
                    sub.sortOrder = preset.children.count + index
                }
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
