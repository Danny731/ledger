import SwiftUI

struct TransactionCategoryGrid: View {
    let choices: [TransactionForm.CategoryChoice]
    let selection: String?
    let onSelect: (TransactionForm.CategoryChoice?) -> Void

    var body: some View {
        TransactionCategoryTiles {
            ForEach(choices) { choice in
                TransactionCategoryTile(title: choice.name, icon: TransactionCategorySymbol.icon(for: choice.name),
                                        selected: choice.name == selection, opensSheet: !choice.subcategories.isEmpty) {
                    onSelect(choice)
                }
                .accessibilityIdentifier("transaction.category.\(choice.name)")
            }
            TransactionCategoryTile(title: "无分类", icon: "minus.circle", selected: selection == nil) {
                onSelect(nil)
            }
            .accessibilityIdentifier("transaction.category.none")
        }
    }
}

struct TransactionSubcategorySheet: View {
    let choice: TransactionForm.CategoryChoice
    let selection: String?
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(choice.name).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("transaction.subcategory.title")
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .ledgerTapTarget()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("关闭")
                .accessibilityIdentifier("transaction.subcategory.close")
            }
            .padding(.horizontal, 16)

            ScrollView {
                TransactionCategoryTiles {
                    TransactionCategoryTile(title: "仅\(choice.name)", icon: TransactionCategorySymbol.icon(for: choice.name),
                                            selected: selection == nil) {
                        onSelect(nil)
                    }
                    .accessibilityIdentifier("transaction.subcategory.parent")
                    ForEach(choice.subcategories, id: \.self) { name in
                        TransactionCategoryTile(title: name, icon: TransactionCategorySymbol.icon(for: name),
                                                selected: name == selection) {
                            onSelect(name)
                        }
                        .accessibilityIdentifier("transaction.subcategory.choice.\(name)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .padding(.top, 20)
        .background(Color(.systemGroupedBackground))
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct TransactionCategoryTiles<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 144 : 75),
                                    spacing: 8, alignment: .top)], spacing: 8) {
            content
        }
    }
}

private struct TransactionCategoryTile: View {
    let title: String
    let icon: String
    let selected: Bool
    var opensSheet = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(selected ? LedgerColor.accent : LedgerColor.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.footnote.weight(selected ? .semibold : .medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 62)
            .padding(.vertical, 6)
            .background(selected ? LedgerColor.accent.opacity(0.12) : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(LedgerColor.accent, lineWidth: 1.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if opensSheet {
                    Image(systemName: "ellipsis")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(LedgerColor.secondary)
                        .padding(7)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(opensSheet ? "打开子分类" : "")
    }

}

enum TransactionCategorySymbol {
    static func icon(for name: String) -> String {
        switch name {
        case "餐饮": "fork.knife"
        case "购物": "bag"
        case "交通": "tram"
        case "住宿", "住房": "house"
        case "日常": "shippingbox"
        case "人情": "gift"
        case "娱乐": "gamecontroller"
        case "旅游": "airplane"
        case "医疗": "cross.case"
        case "会员/通讯", "通讯": "iphone"
        case "工资", "薪资": "banknote"
        case "三餐": "fork.knife.circle"
        case "柴米油盐": "cabinet"
        case "食材": "carrot"
        case "零食": "popcorn"
        case "奶茶咖啡": "cup.and.saucer"
        default: "tag"
        }
    }
}

struct TransactionNumberPad: View {
    @Binding var amount: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 6) {
            ForEach(Array("123456789.0"), id: \.self) { digit in
                Button {
                    if digit == "." {
                        guard !amount.contains(".") else { return }
                        if amount.isEmpty { amount = "0" }
                    } else if let dot = amount.firstIndex(of: "."), amount.distance(from: dot, to: amount.endIndex) > 2 {
                        return
                    } else if amount == "0" {
                        amount = ""
                    }
                    amount.append(digit)
                } label: {
                    Text(String(digit)).font(.title3.monospacedDigit().weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityLabel(digit == "." ? "小数点" : String(digit))
                .accessibilityIdentifier("transaction.keypad.\(digit)")
            }
            Button {
                if !amount.isEmpty { amount.removeLast() }
            } label: {
                Image(systemName: "delete.left")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityLabel("删除一位")
            .accessibilityIdentifier("transaction.keypad.delete")
        }
        .buttonStyle(TransactionKeyStyle())
    }
}

private struct TransactionKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(configuration.isPressed ? LedgerColor.accent.opacity(0.18) : Color(.tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
    }
}
