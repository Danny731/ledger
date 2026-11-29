import Foundation

/// Number of CNY per unit of source currency. The provider date is a calendar day.
public struct ForeignExpense: Codable, Equatable, Sendable {
    public let currency: String
    public let amount: Decimal
    public let cnyPerUnit: Decimal?
    public let rateDate: String?

    public init(currency: String, amount: Decimal, cnyPerUnit: Decimal?, rateDate: String?) {
        self.currency = currency
        self.amount = amount
        self.cnyPerUnit = cnyPerUnit
        self.rateDate = rateDate
    }

    public var estimatedCents: Cents? {
        guard let cnyPerUnit, cnyPerUnit > 0, amount > 0 else { return nil }
        var value = amount * cnyPerUnit
        guard !value.isNaN else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return Money.parse(NSDecimalNumber(decimal: rounded).stringValue)
    }

    public var isValid: Bool {
        guard currency.utf8.count == 3, currency.utf8.allSatisfy({ (65...90).contains($0) }),
              currency != "CNY", amount > 0 else { return false }
        if cnyPerUnit == nil { return rateDate == nil }
        return estimatedCents != nil && rateDate.map(ExchangeRates.validDay) == true
    }
}

/// Frankfurter /v1/latest?base=CNY quotes foreign units per yuan.
public struct ExchangeRates: Codable, Sendable {
    public let base: String
    public let date: String
    public let rates: [String: Decimal]

    public static func validDay(_ day: String) -> Bool {
        let style = Date.ISO8601FormatStyle().year().month().day()
        guard let parsed = try? style.parse(day) else { return false }
        return style.format(parsed) == day
    }

    public var isValid: Bool {
        base == "CNY" && Self.validDay(date) && !rates.isEmpty && rates.values.allSatisfy { $0 > 0 }
    }

    public func expense(amount: Decimal, currency: String) -> ForeignExpense? {
        guard isValid, let units = rates[currency] else { return nil }
        var inverse = 1 / units
        var rate = Decimal()
        NSDecimalRound(&rate, &inverse, 12, .plain)
        let expense = ForeignExpense(currency: currency, amount: amount, cnyPerUnit: rate, rateDate: date)
        return expense.isValid ? expense : nil
    }
}

/// Plain decimal numbers and four arithmetic operators, with normal precedence.
public enum CurrencyExpression {
    public static func amount(_ input: String) -> Decimal? {
        guard input.utf8.count <= 160 else { return nil }
        let scanner = Scanner(string: input)
        scanner.charactersToBeSkipped = .whitespaces
        let digits = CharacterSet(charactersIn: "0123456789.")
        func number() -> Decimal? {
            guard let raw = scanner.scanCharacters(from: digits), raw.count <= 20,
                  raw.filter({ $0 == "." }).count <= 1, raw.contains(where: { $0.isNumber }) else { return nil }
            return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        }
        func term() -> Decimal? {
            guard var value = number() else { return nil }
            while let op = scanner.scanCharacters(from: CharacterSet(charactersIn: "*/×÷")) {
                guard op.count == 1, let rhs = number() else { return nil }
                if op == "*" || op == "×" { value *= rhs }
                else {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                }
                guard !value.isNaN else { return nil }
            }
            return value
        }
        guard var result = term() else { return nil }
        while !scanner.isAtEnd {
            guard let op = scanner.scanCharacters(from: CharacterSet(charactersIn: "+-")),
                  op.count == 1, let rhs = term() else { return nil }
            result = op == "+" ? result + rhs : result - rhs
            guard !result.isNaN else { return nil }
        }
        return result > 0 ? result : nil
    }
}
