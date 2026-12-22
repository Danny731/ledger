import LedgerCore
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
    @Environment(\.categoryIcons) private var icons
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
                        TransactionCategoryTile(title: name, icon: icons.symbol(flow: choice.flow, parent: choice.name, child: name),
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

struct TransactionCategoryTiles<Content: View>: View {
    private let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var tileWidth: CGFloat

    init(minimumWidth: CGFloat = 64, @ViewBuilder content: () -> Content) {
        _tileWidth = ScaledMetric(wrappedValue: minimumWidth, relativeTo: .caption)
        self.content = content()
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 144 : tileWidth),
                                    spacing: 8, alignment: .top)], spacing: 8) {
            content
        }
    }
}

struct TransactionCategoryTile: View {
    let title: String
    let icon: String
    let selected: Bool
    var opensSheet = false
    var showsCheckmark = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var iconSize = 26.0

    private var categoryColor: Color {
        title == "无分类" ? LedgerColor.secondary : LedgerColor.category(named: title)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                let tint = selected ? LedgerColor.accent : categoryColor
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: iconSize, height: iconSize)
                    .background(tint.opacity(0.13), in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.vertical, 4)
            .background(selected ? LedgerColor.accent.opacity(0.12) : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(LedgerColor.accent, lineWidth: 1.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsCheckmark && selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LedgerColor.accent)
                        .padding(4)
                        .accessibilityHidden(true)
                } else if opensSheet {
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
        .sensoryFeedback(.selection, trigger: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(opensSheet ? "打开子分类" : "")
    }

}

struct TransactionNumberPad: View {
    @Binding var amount: String
    var keypadID = "transaction.keypad"
    @State private var tapCount = 0

    private enum Key {
        case digit(Character), doubleZero, dot, delete, plus, minus, equals
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            digitButton("1", key: .digit("1"), id: "1")
            digitButton("2", key: .digit("2"), id: "2")
            digitButton("3", key: .digit("3"), id: "3")
            symbolButton(systemImage: "delete.left", label: "删除一位", key: .delete, id: "delete", tinted: false)

            digitButton("4", key: .digit("4"), id: "4")
            digitButton("5", key: .digit("5"), id: "5")
            digitButton("6", key: .digit("6"), id: "6")
            symbolButton(text: "+", label: "加", key: .plus, id: "+", tinted: true)

            digitButton("7", key: .digit("7"), id: "7")
            digitButton("8", key: .digit("8"), id: "8")
            digitButton("9", key: .digit("9"), id: "9")
            symbolButton(text: "−", label: "减", key: .minus, id: "-", tinted: true)

            digitButton(".", key: .dot, id: ".", accessibilityLabel: "小数点")
            digitButton("0", key: .digit("0"), id: "0")
            digitButton("00", key: .doubleZero, id: "00", accessibilityLabel: "零零")
            symbolButton(text: "=", label: "计算结果", key: .equals, id: "=", tinted: true)
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger: tapCount)
    }

    private func digitButton(_ title: String, key: Key, id: String, accessibilityLabel: String? = nil) -> some View {
        Button {
            press(key)
        } label: {
            Text(title).font(.title3.monospacedDigit().weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(TransactionKeyStyle(tinted: false))
        .accessibilityLabel(accessibilityLabel ?? title)
        .accessibilityIdentifier("\(keypadID).\(id)")
    }

    private func symbolButton(text: String? = nil, systemImage: String? = nil, label: String,
                              key: Key, id: String, tinted: Bool) -> some View {
        Button {
            press(key)
        } label: {
            Group {
                if let systemImage {
                    Image(systemName: systemImage).font(.body.weight(.medium))
                } else if let text {
                    Text(text).font(.title3.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(TransactionKeyStyle(tinted: tinted))
        .accessibilityLabel(label)
        .accessibilityIdentifier("\(keypadID).\(id)")
    }

    private func press(_ key: Key) {
        tapCount += 1
        switch key {
        case .digit(let ch):
            appendDigit(ch)
        case .doubleZero:
            appendDigit("0")
            appendDigit("0")
        case .dot:
            let segment = currentSegment()
            guard !segment.contains(".") else { return }
            if segment.isEmpty { amount.append("0") }
            amount.append(".")
        case .delete:
            if !amount.isEmpty { amount.removeLast() }
        case .plus:
            appendOperator("+")
        case .minus:
            appendOperator("-")
        case .equals:
            if let evaluated = AmountExpression.evaluate(amount) {
                amount = Money.format(evaluated)
            }
        }
    }

    private func currentSegment() -> Substring {
        if let index = amount.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            return amount[amount.index(after: index)...]
        }
        return amount[...]
    }

    private func appendDigit(_ ch: Character) {
        let segment = currentSegment()
        if let dot = segment.firstIndex(of: "."), segment.distance(from: dot, to: segment.endIndex) > 2 {
            return
        }
        if segment == "0" {
            amount.removeLast()
        }
        amount.append(ch)
    }

    private func appendOperator(_ op: Character) {
        guard !amount.isEmpty else { return }
        if let last = amount.last, last == "+" || last == "-" {
            amount.removeLast()
        } else if amount.last == "." {
            amount.removeLast()
        }
        guard !amount.isEmpty else { return }
        amount.append(op)
    }
}

private struct TransactionKeyStyle: ButtonStyle {
    var tinted = false

    func makeBody(configuration: Configuration) -> some View {
        let normal = tinted ? LedgerColor.accent.opacity(0.11) : Color(.tertiarySystemGroupedBackground)
        configuration.label
            .foregroundStyle(tinted ? LedgerColor.accent : Color.primary)
            .background(configuration.isPressed ? LedgerColor.accent.opacity(0.22) : normal,
                        in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
    }
}
