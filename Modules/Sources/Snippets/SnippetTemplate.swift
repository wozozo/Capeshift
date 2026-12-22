import Foundation

/// A snippet's text split into literal text and placeholders. Anything that isn’t a valid placeholder stays as typed.
public struct SnippetTemplate {
    private enum Part {
        case text(String)
        case clipboard, cursor, uuid
        case date(Stamp)

        var isCursor: Bool { if case .cursor = self { true } else { false } }
    }

    private struct Stamp {
        var dateStyle = DateFormatter.Style.none
        var timeStyle = DateFormatter.Style.none
        var format: String?
        var offset = [(Calendar.Component, Int)]()

        func string(_ now: Date, calendar: Calendar, locale: Locale) -> String {
            let date = offset.reduce(now) { calendar.date(byAdding: $1.0, value: $1.1, to: $0) ?? $0 }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            if let format {
                formatter.dateFormat = format
            } else {
                formatter.dateStyle = dateStyle
                formatter.timeStyle = timeStyle
            }
            return formatter.string(from: date)
        }
    }

    private var parts = [Part]()
    /// Placeholders left as text, in order of appearance.
    private(set) var problems = [String]()

    public init(_ text: String) {
        var literal = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            literal += rest[..<open]
            rest = rest[open...]
            guard let end = Self.placeholderEnd(rest) else {
                literal.append("{")
                rest = rest.dropFirst()
                continue
            }
            let source = rest[...end]
            rest = rest[rest.index(after: end)...]
            let part = Self.part(source.dropFirst().dropLast())
            if let part, !(part.isCursor && parts.contains(where: \.isCursor)) {
                if !literal.isEmpty { parts.append(.text(literal)) }
                literal = ""
                parts.append(part)
            } else {
                literal += source
                problems.append(String(source))
            }
        }
        literal += rest
        if !literal.isEmpty { parts.append(.text(literal)) }
    }

    public var usesClipboard: Bool {
        parts.contains { if case .clipboard = $0 { true } else { false } }
    }

    /// `trailing` counts the characters after `{cursor}`, or is 0 without one.
    public func resolve(
        clipboard: String, now: Date = .now, locale: Locale = .current, timeZone: TimeZone = .current
    ) -> (text: String, trailing: Int) {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        var head = ""
        var tail = ""
        var afterCursor = false
        for part in parts {
            let value: String
            switch part {
            case .text(let text): value = text
            case .clipboard: value = clipboard
            case .uuid: value = UUID().uuidString
            case .date(let stamp): value = stamp.string(now, calendar: calendar, locale: locale)
            case .cursor:
                afterCursor = true
                continue
            }
            if afterCursor { tail += value } else { head += value }
        }
        return (head + tail, tail.count)
    }

    /// The closing brace of `{name...}`, where the name is lowercase ASCII letters.
    private static func placeholderEnd(_ text: Substring) -> Substring.Index? {
        let body = text.dropFirst()
        guard body.first.map(isName) == true, let end = body.firstIndex(where: { $0 == "{" || $0 == "}" }),
            body[end] == "}"
        else { return nil }
        return end
    }

    /// Rewrites Raycast's older `{date "YYYY-MM-dd" +3d}` as `{date format="yyyy-MM-dd" offset="+3d"}`.
    static func converted(_ text: String) -> String {
        text.replacing(#/\{(date|time|datetime|day) +"([^"{}]*)"([^"{}]*)\}/#) { match in
            let offset = match.3.split(separator: " ").joined(separator: " ")
            let new = "{\(match.1) format=\"\(calendarYears(match.2))\"" + (offset.isEmpty ? "" : " offset=\"\(offset)\"") + "}"
            return SnippetTemplate(new).problems.isEmpty ? new : String(match.0)
        }
    }

    /// `Y` is the year of the week, which is off by one around New Year. Quoted text is left alone.
    private static func calendarYears(_ format: Substring) -> String {
        var quoted = false
        return String(format.map { character in
            if character == "'" { quoted.toggle() }
            return character == "Y" && !quoted ? "y" : character
        })
    }

    private static func isName(_ character: Character) -> Bool { character.isASCII && character.isLowercase }

    private static func part(_ body: Substring) -> Part? {
        let name = body.prefix(while: isName)
        guard let arguments = arguments(body.dropFirst(name.count)) else { return nil }
        let simple: [Substring: Part] = ["clipboard": .clipboard, "cursor": .cursor, "uuid": .uuid]
        if let part = simple[name] { return arguments.isEmpty ? part : nil }
        var stamp = Stamp()
        switch name {
        case "date": stamp.dateStyle = .medium
        case "time": stamp.timeStyle = .short
        case "datetime": (stamp.dateStyle, stamp.timeStyle) = (.medium, .short)
        case "day": stamp.format = "EEEE"
        default: return nil
        }
        guard Set(arguments.keys).isSubset(of: ["format", "offset"]) else { return nil }
        if let format = arguments["format"] { stamp.format = format }
        if let value = arguments["offset"] {
            guard let offset = offset(value) else { return nil }
            stamp.offset = offset
        }
        return .date(stamp)
    }

    /// Parses ` key="value"` or ` key=value` pairs.
    private static func arguments(_ text: Substring) -> [String: String]? {
        var rest = text
        var result = [String: String]()
        while !rest.isEmpty {
            guard rest.first?.isWhitespace == true else { return nil }
            rest = rest.drop(while: \.isWhitespace)
            if rest.isEmpty { break }
            let key = String(rest.prefix { $0 != "=" && !$0.isWhitespace })
            rest = rest.dropFirst(key.count)
            guard !key.isEmpty, rest.first == "=", result[key] == nil else { return nil }
            rest = rest.dropFirst()
            if rest.first == "\"" {
                rest = rest.dropFirst()
                guard let close = rest.firstIndex(of: "\"") else { return nil }
                result[key] = String(rest[..<close])
                rest = rest[rest.index(after: close)...]
            } else {
                let value = rest.prefix { !$0.isWhitespace && $0 != "\"" }
                guard !value.isEmpty else { return nil }
                result[key] = String(value)
                rest = rest.dropFirst(value.count)
            }
        }
        return result
    }

    /// Parses `+3M -5d`: a sign, up to 6 digits and a unit, applied from left to right.
    private static func offset(_ value: String) -> [(Calendar.Component, Int)]? {
        let units: [Character: Calendar.Component] = ["m": .minute, "h": .hour, "d": .day, "M": .month, "y": .year]
        var result = [(Calendar.Component, Int)]()
        for token in value.split(whereSeparator: \.isWhitespace) {
            let digits = token.dropFirst().dropLast()
            guard let sign = token.first, sign == "+" || sign == "-", let unit = token.last.flatMap({ units[$0] }),
                (1...6).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                let count = Int(digits)
            else { return nil }
            result.append((unit, sign == "-" ? -count : count))
        }
        return result
    }
}
