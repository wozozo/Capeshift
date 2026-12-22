import Foundation

struct Unit: Sendable {
    enum Kind: Sendable { case length, mass, temperature, area, volume, speed, time, data, currency }

    let kind: Kind
    /// The code for a currency.
    let symbol: String
    /// The full name, in the plural.
    let label: String
    let names: [String]
    /// `(value + offset) * factor` is the amount in the base unit of its kind. Currencies need rates instead.
    let factor: Decimal
    let offset: Decimal

    /// The units with this name. “Pound” can mean more than one.
    static func named(_ name: String) -> [Unit] { exact[name] ?? folded[name.lowercased()] ?? [] }

    func convert(_ value: Decimal, to target: Unit) -> Decimal {
        (value + offset) * factor / target.factor - target.offset
    }

    private static let exact = Dictionary(grouping: all.flatMap { unit in unit.names.map { ($0, unit) } }, by: \.0)
        .mapValues { $0.map(\.1) }

    // Bytes come before bits, so “mb” in any other case means bytes.
    private static let folded: [String: [Unit]] = all.reduce(into: [:]) { table, unit in
        for name in Set(unit.names.map { $0.lowercased() }) where !(table[name]?.contains { $0.kind == unit.kind } ?? false) {
            table[name, default: []].append(unit)
        }
    }

    /// `words` are English names that also have a plural in “s”.
    private init(
        _ kind: Kind, _ symbol: String, _ factor: Decimal, offset: Decimal = 0, _ names: [String] = [], words: [String] = [],
        label: String? = nil
    ) {
        self.kind = kind
        self.symbol = symbol
        self.factor = factor
        self.offset = offset
        self.label = label ?? words.first.map { $0.capitalized + "s" } ?? symbol
        self.names = [symbol] + names + words + words.map { $0 + "s" }
    }

    /// An exact decimal. Literals would go through a binary fraction.
    private static func exactly(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

    private static let all: [Unit] = lengths + masses + temperatures + areas + volumes + speeds + times + data + currencies

    private static let lengths = [
        Unit(.length, "mm", exactly("0.001"), ["ミリ", "ミリメートル"], words: ["millimeter", "millimetre"]),
        Unit(.length, "cm", exactly("0.01"), ["センチ", "センチメートル"], words: ["centimeter", "centimetre"]),
        Unit(.length, "m", 1, ["メートル"], words: ["meter", "metre"]),
        Unit(.length, "km", 1000, ["キロ", "キロメートル"], words: ["kilometer", "kilometre"]),
        Unit(.length, "in", exactly("0.0254"), ["inches", "インチ"], words: ["inch"], label: "Inches"),
        Unit(.length, "ft", exactly("0.3048"), ["foot", "feet", "フィート"], label: "Feet"),
        Unit(.length, "yd", exactly("0.9144"), ["ヤード"], words: ["yard"]),
        Unit(.length, "mi", exactly("1609.344"), ["マイル"], words: ["mile"]),
    ]

    private static let masses = [
        Unit(.mass, "mg", exactly("0.000001"), ["ミリグラム"], words: ["milligram"]),
        Unit(.mass, "g", exactly("0.001"), ["グラム"], words: ["gram"]),
        Unit(.mass, "kg", 1, ["キロ", "キログラム"], words: ["kilogram", "kilo"]),
        Unit(.mass, "t", 1000, ["トン"], words: ["ton", "tonne"]),
        Unit(.mass, "oz", exactly("0.028349523125"), ["オンス"], words: ["ounce"]),
        Unit(.mass, "lb", exactly("0.45359237"), ["lbs", "ポンド"], words: ["pound"]),
    ]

    private static let temperatures = [
        Unit(.temperature, "°C", 1, offset: exactly("273.15"), ["C", "℃", "celsius", "摂氏", "度"], label: "Celsius"),
        Unit(.temperature, "°F", Decimal(5) / 9, offset: exactly("459.67"), ["F", "℉", "fahrenheit", "華氏"], label: "Fahrenheit"),
        Unit(.temperature, "K", 1, ["kelvin", "ケルビン"], label: "Kelvin"),
    ]

    private static let areas = [
        Unit(.area, "mm²", exactly("0.000001"), ["mm2", "平方ミリメートル"], label: "Square Millimeters"),
        Unit(.area, "cm²", exactly("0.0001"), ["cm2", "平方センチ", "平方センチメートル"], label: "Square Centimeters"),
        Unit(.area, "m²", 1, ["m2", "㎡", "sqm", "平米", "平方メートル"], label: "Square Meters"),
        Unit(.area, "km²", 1_000_000, ["km2", "平方キロ", "平方キロメートル"], label: "Square Kilometers"),
        Unit(.area, "ha", 10_000, ["ヘクタール"], words: ["hectare"]),
        Unit(.area, "acre", exactly("4046.8564224"), ["acres", "エーカー"], label: "Acres"),
        Unit(.area, "ft²", exactly("0.09290304"), ["ft2", "sqft", "sq ft", "平方フィート"], label: "Square Feet"),
        Unit(.area, "坪", Decimal(400) / 121, ["tsubo"], label: "Tsubo"),
    ]

    private static let gallon = exactly("3.785411784")
    private static let volumes = [
        Unit(.volume, "mL", exactly("0.001"), ["cc", "ミリリットル"], words: ["milliliter", "millilitre"]),
        Unit(.volume, "L", 1, ["リットル"], words: ["liter", "litre"]),
        Unit(.volume, "m³", 1000, ["m3", "立方メートル", "立米"], label: "Cubic Meters"),
        Unit(.volume, "tsp", gallon / 768, ["小さじ"], words: ["teaspoon"]),
        Unit(.volume, "tbsp", gallon / 256, ["大さじ"], words: ["tablespoon"]),
        Unit(.volume, "fl oz", gallon / 128, ["floz", "液量オンス"], words: ["fluid ounce"]),
        Unit(.volume, "cup", gallon / 16, ["cups", "カップ"], label: "Cups"),
        Unit(.volume, "pt", gallon / 8, ["パイント"], words: ["pint"]),
        Unit(.volume, "qt", gallon / 4, ["クォート"], words: ["quart"]),
        Unit(.volume, "gal", gallon, ["ガロン"], words: ["gallon"]),
    ]

    private static let speeds = [
        Unit(.speed, "m/s", 1, ["mps"], label: "Meters per Second"),
        Unit(.speed, "km/h", Decimal(5) / 18, ["kmh", "kph"], label: "Kilometers per Hour"),
        Unit(.speed, "mph", exactly("0.44704"), ["mi/h"], label: "Miles per Hour"),
        Unit(.speed, "kn", Decimal(463) / 900, ["kt", "ノット"], words: ["knot"]),
    ]

    private static let times = [
        Unit(.time, "ms", exactly("0.001"), ["ミリ秒"], words: ["millisecond"]),
        Unit(.time, "s", 1, ["秒"], words: ["second", "sec"]),
        Unit(.time, "min", 60, ["分"], words: ["minute", "min"]),
        Unit(.time, "h", 3600, ["時間"], words: ["hour", "hr"]),
        Unit(.time, "d", 86_400, ["日"], words: ["day"]),
        Unit(.time, "wk", 604_800, ["週", "週間"], words: ["week"]),
    ]

    private static let currencies: [Unit] = {
        func currency(_ code: String, _ names: String..., words: [String] = []) -> Unit {
            let label = Locale(identifier: "en_US").localizedString(forCurrencyCode: code)
            return Unit(.currency, code, 1, names, words: words, label: label)
        }
        let named = [
            currency("USD", "$", "ドル", "米ドル", words: ["dollar"]),
            currency("EUR", "€", "ユーロ", words: ["euro"]),
            currency("JPY", "¥", "￥", "円", "日本円", "yen"),
            currency("GBP", "£", "ポンド", "英ポンド", words: ["pound"]),
            currency("CHF", "スイスフラン"), currency("CNY", "元", "人民元", "yuan"), currency("KRW", "₩", "ウォン", "won"),
            currency("AUD", "豪ドル"), currency("CAD", "カナダドル"), currency("HKD", "香港ドル"),
            currency("SGD", "シンガポールドル"), currency("THB", "バーツ", "baht"), currency("INR", "₹", "ルピー"),
        ]
        let others = [
            "CZK", "DKK", "HUF", "PLN", "RON", "SEK", "ISK", "NOK", "TRY", "BRL", "IDR", "ILS", "MXN", "MYR", "NZD",
            "PHP", "ZAR",
        ]
        return named + others.map { currency($0) }
    }()

    private static let data: [Unit] = {
        let decimal: [(String, String, Decimal)] = [
            ("", "", 1), ("k", "kilo", 1000), ("M", "mega", 1_000_000), ("G", "giga", 1_000_000_000),
            ("T", "tera", 1_000_000_000_000),
        ]
        let binary: [(String, String, Decimal)] = [
            ("Ki", "kibi", 1024), ("Mi", "mebi", 1_048_576), ("Gi", "gibi", 1_073_741_824), ("Ti", "tebi", 1_099_511_627_776),
        ]
        let japanese = ["": "バイト", "k": "キロバイト", "M": "メガバイト", "G": "ギガバイト", "T": "テラバイト"]
        let bytes = (decimal + binary).map { prefix, word, factor in
            let symbol = prefix == "k" ? "KB" : prefix + "B"
            let lower = prefix.isEmpty ? [] : [symbol.lowercased()]
            return Unit(.data, symbol, factor * 8, lower + [japanese[prefix]].compactMap { $0 }, words: [word + "byte"])
        }
        let bits = (decimal + binary).map { prefix, word, factor in
            Unit(.data, prefix.isEmpty ? "bit" : prefix == "k" ? "Kb" : prefix + "b", factor,
                 [prefix.lowercased() + "bit"], words: [word + "bit"])
        }
        return bytes + bits
    }()
}
