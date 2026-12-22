import Foundation

/// Calculates an expression with at least one operator and names its operation, such as “Sum”.
/// Dates, phone numbers and unfinished input give nil.
func evaluate(_ text: String) -> (value: Decimal, operation: String)? {
    let text = text.trimmingCharacters(in: .whitespaces)
    guard text.count <= 200, !text.matches("[0-9]{4}([-/])[0-9]{1,2}\\1[0-9]{1,2}") else { return nil }
    var parser = Parser(text)
    guard let value = parser.sum(), parser.finished, let operation = parser.operation else { return nil }
    return (value, operation)
}

/// Reads digits with optional thousands separators and decimals. A leading zero marks a code, not an amount.
func readNumber(_ text: inout Substring) -> Decimal? {
    let digits = text.prefix { $0.isASCII && $0.isNumber || $0 == "," || $0 == "." }
    guard String(digits).matches(#"(0|[1-9][0-9]{0,2}(,[0-9]{3})+|[1-9][0-9]*)(\.[0-9]+)?|\.[0-9]+"#) else { return nil }
    text = text.dropFirst(digits.count)
    return Decimal(string: digits.filter { $0 != "," }, locale: Locale(identifier: "en_US_POSIX"))
}

extension String {
    /// Whether the whole text matches.
    func matches(_ pattern: String) -> Bool { range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
}

private struct Parser {
    /// `percent` marks a single value such as `10%`, which `+` and `-` take relative to the left side.
    private typealias Term = (value: Decimal, percent: Bool)

    private var rest: Substring
    private var depth = 0
    /// “Expression” when it mixes operators, or nil before the first one.
    private(set) var operation: String?

    init(_ text: String) { rest = Substring(text) }

    var finished: Bool { rest.allSatisfy(\.isWhitespace) }

    private mutating func take(_ symbols: Character...) -> Character? {
        rest = rest.drop(while: \.isWhitespace)
        guard let next = rest.first, symbols.contains(next) else { return nil }
        rest.removeFirst()
        return next
    }

    mutating func sum() -> Decimal? {
        guard var value = product()?.value else { return nil }
        while let symbol = take("+", "-", "−") {
            guard let term = product() else { return nil }
            let amount = term.percent ? value * term.value : term.value
            guard let next = checked(symbol == "+" ? value + amount : value - amount) else { return nil }
            note(symbol == "+" ? "Sum" : "Difference")
            value = next
        }
        return value
    }

    private mutating func product() -> Term? {
        guard var term = signed() else { return nil }
        while let symbol = take("*", "×", "/", "÷") {
            guard let factor = signed()?.value else { return nil }
            let divides = symbol == "/" || symbol == "÷"
            if divides && factor.isZero { return nil }
            guard let next = checked(divides ? term.value / factor : term.value * factor) else { return nil }
            note(divides ? "Quotient" : "Product")
            term = (next, false)
        }
        return term
    }

    private mutating func signed() -> Term? {
        guard let sign = take("-", "−", "+") else { return power() }
        guard let term = signed() else { return nil }
        return (sign == "+" ? term.value : -term.value, term.percent)
    }

    private mutating func power() -> Term? {
        guard let base = percentage() else { return nil }
        guard take("^") != nil else { return base }
        guard let exponent = signed()?.value, abs(exponent) <= 1000 else { return nil }
        let count = NSDecimalNumber(decimal: abs(exponent)).intValue
        guard Decimal(count) == abs(exponent) else { return nil }
        var value = Decimal(1)
        for _ in 0..<count {
            guard let next = checked(value * base.value) else { return nil }
            value = next
        }
        if exponent < 0 {
            guard !value.isZero, let inverse = checked(1 / value) else { return nil }
            value = inverse
        }
        note("Power")
        return (value, false)
    }

    private mutating func percentage() -> Term? {
        guard let value = operand() else { return nil }
        return take("%") == nil ? (value, false) : (value / 100, true)
    }

    private mutating func operand() -> Decimal? {
        guard take("(") != nil else {
            rest = rest.drop(while: \.isWhitespace)
            return readNumber(&rest)
        }
        guard depth < 50 else { return nil }
        depth += 1
        defer { depth -= 1 }
        guard let value = sum(), take(")") != nil else { return nil }
        return value
    }

    private mutating func note(_ name: String) {
        operation = operation == nil || operation == name ? name : "Expression"
    }

    private func checked(_ value: Decimal) -> Decimal? { value.isPrecise ? value : nil }
}

extension Decimal {
    /// Decimal keeps 38 digits, so this leaves ten for decimals.
    var isPrecise: Bool { !isNaN && abs(self) < Decimal(sign: .plus, exponent: 28, significand: 1) }

    func rounded(_ places: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, places, .plain)
        return result
    }

    /// Keeps four significant digits of a value below 1.
    var roundedToSignificant: Decimal {
        guard !isZero else { return self }
        var places = 4
        var value = abs(self)
        while value < Decimal(sign: .plus, exponent: -1, significand: 1), places < 40 {
            value *= 10
            places += 1
        }
        return rounded(places)
    }

    /// The digits with thousands separators.
    var grouped: String {
        let parts = description.split(separator: ".", maxSplits: 1)
        var digits = String(parts[0].drop { $0 == "-" })
        var groups = [String]()
        while digits.count > 3 {
            groups.insert(String(digits.suffix(3)), at: 0)
            digits.removeLast(3)
        }
        let whole = (self < 0 ? "-" : "") + ([digits] + groups).joined(separator: ",")
        return parts.count == 1 ? whole : whole + "." + parts[1]
    }
}
