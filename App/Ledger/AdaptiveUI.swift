import SwiftUI
import UIKit
import LedgerCore

/// 两边内容在窄屏放不下时换行；辅助功能字号始终上下排列。
struct LedgerPair<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var alignment: VerticalAlignment = .firstTextBaseline
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize { vertical }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: alignment, spacing: 12) { leading(); Spacer(minLength: 8); trailing() }
                    vertical
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var vertical: some View {
        VStack(alignment: .leading, spacing: 8) { leading(); trailing() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerValueRow: View {
    let title: String
    let value: String
    var body: some View {
        LedgerPair { Text(title) } trailing: { Text(value).monospacedDigit() }
            .accessibilityElement(children: .combine)
    }
}

struct LedgerSummaryAmount: View {
    let amount: Cents
    var prominent = false

    var body: some View {
        Text(attributedText)
            .font(.system(prominent ? .title : .subheadline, design: .rounded, weight: .semibold))
            .monospacedDigit()
            .lineLimit(prominent ? 1 : nil)
            .minimumScaleFactor(prominent ? 0.45 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.25), value: amount)
    }

    private var attributedText: AttributedString {
        let plain = (prominent ? "¥" : "") + LedgerFormat.money(amount)
        var attributed = AttributedString(plain)
        guard prominent else { return attributed }
        if let first = attributed.characters.indices.first {
            let next = attributed.characters.index(after: first)
            attributed[first..<next].font = .system(.title3, design: .rounded, weight: .medium)
        }
        if let dot = attributed.characters.lastIndex(of: ".") {
            attributed[dot..<attributed.endIndex].font = .system(.title3, design: .rounded, weight: .semibold)
        }
        return attributed
    }
}

struct LedgerPickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize { content.pickerStyle(.navigationLink) }
        else { content.pickerStyle(.menu) }
    }
}

extension View {
    func ledgerPickerStyle() -> some View { modifier(LedgerPickerStyle()) }
    func ledgerProminentAction() -> some View {
        // Let the button style color its label without overriding the foreground of any sheet it presents.
        buttonStyle(.borderedProminent).tint(LedgerColor.actionFill)
    }
    func ledgerTapTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

struct LedgerDatePicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    @Binding var selection: Date
    var usesDateEditor = false
    @State private var editing = false

    var body: some View {
        Group {
            if usesDateEditor {
                NavigationLink {
                    TransactionDateEditor(selection: $selection)
                } label: {
                    LedgerValueRow(title: title, value: LedgerFormat.date(selection))
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("ledger.date.\(title)")
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    Text(title)
                    Button { editing = true } label: {
                        Text(LedgerFormat.date(selection)).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("ledger.date.\(title)")
                }
                .buttonStyle(.plain).foregroundStyle(LedgerColor.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                DatePicker(title, selection: $selection, displayedComponents: .date)
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    DatePicker("选择日期", selection: $selection, displayedComponents: .date)
                        .datePickerStyle(.wheel).labelsHidden()
                        .accessibilityIdentifier("ledger.dateEditor")
                }
                .navigationTitle("选择日期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { editing = false } }
                }
            }
        }
    }
}

private struct TransactionDateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var selection: Date

    var body: some View {
        Form {
            if typeSize.isAccessibilitySize {
                DatePicker("选择日期", selection: $selection, displayedComponents: .date)
                    .datePickerStyle(.wheel).labelsHidden()
            } else {
                DatePicker("选择日期", selection: $selection, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
            }
        }
        .navigationTitle("选择日期")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
    }
}

enum LedgerColor {
    static let income = adaptive(.income)
    static let expense = adaptive(.expense)
    static let warning = adaptive(.warning)
    static let accent = adaptive(.accent)
    static let secondary = adaptive(.secondary)
    static let actionFill = Color(uiColor: UIColor { traits in
        let rgb = LedgerPalette.actionFill(dark: traits.userInterfaceStyle == .dark)
        return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    })

    private static func adaptive(_ role: LedgerPalette.Role) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = LedgerPalette.text(role, dark: traits.userInterfaceStyle == .dark)
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
    static func category(_ index: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = LedgerPalette.category(index, dark: traits.userInterfaceStyle == .dark)
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
    static func category(named name: String) -> Color {
        category(LedgerPalette.categoryIndex(for: name))
    }
    static func heat(_ intensity: Double, dark: Bool) -> Color {
        let rgb = LedgerPalette.heat(intensity, dark: dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// 徽章根据实际文字宽度换行，支持长退款金额和辅助功能字号。
struct LedgerFlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width ?? .infinity, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                 anchor: .topLeading, proposal: result.proposals[index])
        }
    }
    private func arrangement(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint], proposals: [ProposedViewSize]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0, rowStart = 0
        var points: [CGPoint] = [], proposals: [ProposedViewSize] = [], sizes: [CGSize] = []
        func alignRow(endIndex: Int, height: CGFloat) {
            for idx in rowStart..<endIndex {
                points[idx].y += (height - sizes[idx].height) / 2
            }
        }
        for (index, subview) in subviews.enumerated() {
            let proposal = ProposedViewSize(width: min(subview.sizeThatFits(.unspecified).width, width), height: nil)
            let size = subview.sizeThatFits(proposal)
            if x > 0 && x + size.width > width {
                alignRow(endIndex: index, height: rowHeight)
                x = 0; y += rowHeight + spacing; rowHeight = 0; rowStart = index
            }
            points.append(CGPoint(x: x, y: y)); proposals.append(proposal); sizes.append(size)
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        alignRow(endIndex: sizes.count, height: rowHeight)
        return (CGSize(width: usedWidth, height: y + rowHeight), points, proposals)
    }
}

struct LedgerSegmentedStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize { content.pickerStyle(.menu).frame(minHeight: 44) }
        else { content.pickerStyle(.segmented) }
    }
}

extension View {
    func ledgerSegmentedStyle() -> some View { modifier(LedgerSegmentedStyle()) }
}

private struct LedgerToastKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var ledgerToast: (String) -> Void {
        get { self[LedgerToastKey.self] }
        set { self[LedgerToastKey.self] = newValue }
    }
}

extension EnvironmentValues {
    @Entry var advanceBalances: [String: Cents] = [:]
    @Entry var categoryIcons: [CategoryIconKey: String] = [:]
}

extension Dictionary where Key == CategoryIconKey, Value == String {
    func symbol(flow: CategoryFlow, parent: String, child: String?) -> String {
        guard let child, !child.isEmpty else { return TransactionCategorySymbol.icon(for: parent) }
        let key = CategoryIconKey(flow: flow, parent: parent, child: child)
        return self[key] ?? TransactionCategorySymbol.icon(for: child)
    }
}

struct TransactionIconBadge: View {
    @Environment(\.categoryIcons) private var icons
    let transaction: LedgerTransaction

    var body: some View {
        let color = badgeColor
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch transaction.kind {
        case .expense: icons.symbol(flow: .expense, parent: transaction.category ?? "", child: transaction.subcategory)
        case .income: "arrow.down.left"
        case .transfer: "arrow.left.arrow.right"
        case .repayment: "creditcard"
        case .refund: "arrow.uturn.backward"
        case .lend: "arrow.up.right"
        case .borrow, .loanRecovery, .advanceRecovery: "arrow.down.to.line"
        case .adjustment, .openingBalance: "wallet.bifold"
        case .reimbursement: "doc.text"
        }
    }

    private var badgeColor: Color {
        switch transaction.kind {
        case .expense: LedgerColor.category(named: transaction.category ?? "")
        case .income, .loanRecovery, .advanceRecovery, .reimbursement: LedgerColor.income
        case .refund: LedgerColor.warning
        default: LedgerColor.accent
        }
    }
}
