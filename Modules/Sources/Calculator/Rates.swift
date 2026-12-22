import Foundation

/// The European Central Bank's reference rates for one day.
public struct Rates: Codable, Equatable, Sendable {
    /// Such as `2026-12-21`.
    let date: String
    /// Units of each currency for one euro, including the euro itself.
    let perEuro: [String: Decimal]

    /// Gives nil unless the whole response is usable.
    init?(xml: Data) {
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse(), !reader.invalid, let date = reader.date, !reader.rates.isEmpty else { return nil }
        self.date = date
        perEuro = reader.rates.merging(["EUR": 1]) { $1 }
    }

    func convert(_ value: Decimal, from: String, to: String) -> Decimal? {
        guard let from = perEuro[from], let to = perEuro[to] else { return nil }
        return value * to / from
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var date: String?
        var rates = [String: Decimal]()
        var invalid = false

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            if let time = attributes["time"] {
                if time.matches("[0-9]{4}-[0-9]{2}-[0-9]{2}") { date = time } else { invalid = true }
            }
            guard let currency = attributes["currency"] else { return }
            var rest = Substring(attributes["rate"] ?? "")
            if let rate = readNumber(&rest), rest.isEmpty, rate > 0 { rates[currency] = rate } else { invalid = true }
        }
    }
}
