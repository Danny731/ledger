import Foundation

/// 金额统一用「分」的整数表示，避免浮点误差。
public typealias Cents = Int

public enum Money {
    /// 严格解析十进制金额文本："12.5" → 1250，"-0.05" → -5。
    /// 空串、非数字、超过两位小数都返回 nil，不做四舍五入。
    public static func parse(_ text: String) -> Cents? {
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        guard !body.isEmpty else { return nil }

        var negative = false
        if body.hasPrefix("-") {
            negative = true
            body = body.dropFirst()
        } else if body.hasPrefix("+") {
            body = body.dropFirst()
        }

        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let whole = parts[0]
        let fraction = parts.count == 2 ? parts[1] : ""
        guard !whole.isEmpty || !fraction.isEmpty else { return nil }
        guard fraction.count <= 2 else { return nil }
        guard whole.allSatisfy(isDigit), fraction.allSatisfy(isDigit) else { return nil }

        guard let wholeValue = whole.isEmpty ? 0 : Int(whole) else { return nil }
        let padded = fraction + String(repeating: "0", count: 2 - fraction.count)
        guard let fractionValue = Int(padded) else { return nil }

        let (scaled, overflow1) = wholeValue.multipliedReportingOverflow(by: 100)
        let (total, overflow2) = scaled.addingReportingOverflow(fractionValue)
        guard !overflow1, !overflow2 else { return nil }
        return negative ? -total : total
    }

    /// 1250 → "12.50"，-5 → "-0.05"。
    public static func format(_ cents: Cents) -> String {
        let magnitude = cents.magnitude
        let fraction = magnitude % 100
        let sign = cents < 0 ? "-" : ""
        return "\(sign)\(magnitude / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    private static func isDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }
}
