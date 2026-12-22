import CommandAPI
import Foundation

public struct Answer: Equatable, Sendable {
    /// What was typed, without the target of a conversion.
    public let input: String
    public let inputLabel: String
    public let text: String
    public let label: String
    /// The number alone, without thousands separators.
    public let copy: String
    /// Where the rate came from and its date.
    public let source: String?

    public var candidate: Candidate {
        Candidate(
            Calculator.descriptor("= " + text), value: .text(copy), verb: "Copy Answer",
            card: Card(input: input, inputLabel: inputLabel, result: text, resultLabel: label, note: source))
    }
}

public enum Outcome: Equatable, Sendable {
    case answer(Answer)
    /// The input converts currencies, but no rates were given.
    case needsRates
}

public enum Calculator {
    /// Copies the result. The app runs it with the clipboard's own command.
    public static let copy = descriptor("Copy Result")

    fileprivate static func descriptor(_ title: String) -> Descriptor {
        Descriptor("calculator.copy", title, "equal", input: .text, visible: false, completion: "Copied")
    }

    /// Calculates an expression or converts units and currencies, or gives nil for anything else.
    /// A currency without a target is converted to the `local` one.
    public static func answer(
        _ input: String, rates: Rates? = nil, local: String? = Locale.current.currency?.identifier
    ) -> Outcome? {
        let input = narrowed(input)
        if let (value, operation) = evaluate(input) {
            let decimals = value.rounded(10)
            let rounded = decimals.isZero ? value.roundedToSignificant : decimals
            return .answer(Answer(
                input: input.trimmingCharacters(in: .whitespaces), inputLabel: operation, text: rounded.grouped,
                label: spelled(rounded) ?? "Result", copy: rounded.description, source: nil))
        }
        guard let (source, value, from, to) = conversion(input, local: local) else { return nil }
        guard from.kind == .currency else {
            // Factors such as 5/9 are inexact, which would leave a trace where the result is 0.
            let result = from.convert(value, to: to).rounded(20)
            guard result.isPrecise else { return nil }
            let rounded = abs(result) < 1 ? result.roundedToSignificant : result.rounded(4)
            return .answer(Answer(
                input: source, inputLabel: from.label, text: rounded.grouped + " " + to.symbol, label: to.label,
                copy: rounded.description, source: nil))
        }
        guard let rates else { return .needsRates }
        guard let result = rates.convert(value, from: from.symbol, to: to.symbol), result.isPrecise else { return nil }
        let usual = decimals(of: to.symbol)
        let rounded = result.rounded(usual).isZero ? result.roundedToSignificant : result.rounded(usual)
        let style = Decimal.FormatStyle.Currency(code: to.symbol, locale: Locale(identifier: "en_US"))
            .precision(.fractionLength(max(usual, -rounded.exponent)))
        return .answer(Answer(
            input: source, inputLabel: from.label, text: rounded.formatted(style), label: to.label,
            copy: rounded.description, source: "ECB · " + rates.date))
    }

    /// Whether the input is a finished currency conversion.
    public static func usesRates(
        _ input: String, local: String? = Locale.current.currency?.identifier
    ) -> Bool { conversion(narrowed(input), local: local)?.from.kind == .currency }

    /// A whole number in words, if they are short enough to read.
    private static func spelled(_ value: Decimal) -> String? {
        guard value == value.rounded(0), abs(value) <= 1000 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        guard let words = formatter.string(from: value as NSDecimalNumber) else { return nil }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func decimals(of currency: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.maximumFractionDigits
    }

    /// Reads “10 km to mi” or “10kmをマイルに”. “in” is also a unit, so every split is tried until the kinds match.
    private static func conversion(
        _ input: String, local: String?
    ) -> (source: String, value: Decimal, from: Unit, to: Unit)? {
        guard input.count <= 200 else { return nil }
        let words = input.split(whereSeparator: \.isWhitespace)
        var sides = words.indices.filter { ["to", "in"].contains(words[$0].lowercased()) }.map {
            (words[..<$0].joined(separator: " "), words[($0 + 1)...].joined(separator: " "))
        }
        let halves = words.joined(separator: " ").split(separator: "を", omittingEmptySubsequences: false)
        if halves.count == 2 {
            let target = halves[1].hasSuffix("に") ? halves[1].dropLast() : halves[1]
            sides.append((String(halves[0]), target.trimmingCharacters(in: .whitespaces)))
        }
        for (source, target) in sides {
            guard let (value, name) = amount(source) else { continue }
            for from in Unit.named(name) {
                if let to = Unit.named(target).first(where: { $0.kind == from.kind }) { return (source, value, from, to) }
            }
        }
        let whole = words.joined(separator: " ")
        guard let local, let (value, name) = amount(whole),
            let from = Unit.named(name).first(where: { $0.kind == .currency }), from.symbol != local,
            let to = Unit.named(local).first(where: { $0.kind == .currency })
        else { return nil }
        return (whole, value, from, to)
    }

    private static func amount(_ text: String) -> (Decimal, String)? {
        var rest = Substring(text)
        let negative = rest.hasPrefix("-")
        if negative { rest.removeFirst() }
        let sign = rest.first.flatMap { "$€£¥￥₩₹".contains($0) ? String($0) : nil }
        if sign != nil { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        guard let value = readNumber(&rest) else { return nil }
        let name = rest.trimmingCharacters(in: .whitespaces)
        // “$100” has its unit in front, so nothing may follow.
        if let sign { return name.isEmpty ? (negative ? -value : value, sign) : nil }
        return (negative ? -value : value, name)
    }

    /// Full-width letters, digits and symbols as their ASCII forms. Kana stay as they are.
    private static func narrowed(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0xFF01...0xFF5E: Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar
            case 0x3000: " "
            default: scalar
            }
        }))
    }
}
