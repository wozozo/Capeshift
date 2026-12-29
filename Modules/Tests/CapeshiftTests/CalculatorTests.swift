import XCTest

@testable import Calculator
@testable import Clipboard

final class CalculatorTests: XCTestCase {
    @MainActor func testCalculator() async throws {
        func plain(_ text: String) -> Answer? {
            guard case .answer(let answer) = Calculator.answer(text) else { return nil }
            return answer
        }
        func copy(_ text: String) -> String? { plain(text)?.copy }
        for (input, result) in [
            "12*(3+4)": "84", "0.1+0.2": "0.3", "-2^2": "-4", "2^3^2": "512", "2^-1": "0.5",
            "200*10%": "20", "200+10%": "220", "200-10%": "180", "1,200 × 2": "2400",
            "（１＋２）÷４": "0.75", "1/3": "0.3333333333",
            "10 km to mi": "6.2137", "10kmをマイルに": "6.2137", "72f to c": "22.2222", "-40 °F in °C": "-40", "32 f to c": "0",
            "10 in to cm": "25.4", "10 cm in in": "3.937", "1 lb to kg": "0.4536", "1坪を m2": "3.3058",
            "1 gal to l": "3.7854", "100 km/h to mph": "62.1371", "90 min to h": "1.5",
            "100 mb to gb": "0.1", "8 Mb to MB": "1", "1 Mb to Kb": "1000", "1 GiB to MB": "1073.7418",
        ] { XCTAssertEqual(copy(input), result, input) }
        for input in [
            "", "42", "-5", "2+", "(1+2", "1/0", "2^0.5", "9^9^9", "1,20+1", "2026-12-22", "2026/12/22", "03-1234-5678",
            "5 m to kg", "10 km", "10 km to", "c++", String(repeating: "(", count: 10_000) + "1",
        ] { XCTAssertNil(copy(input), input) }
        XCTAssertEqual(plain("1000*1234.5")?.text, "1,234,500")
        XCTAssertEqual(
            plain("72f to c"),
            Answer(input: "72f", inputLabel: "Fahrenheit", text: "22.2222 °C", label: "Celsius", copy: "22.2222", source: nil))

        let xml = Data("""
            <Envelope><Cube><Cube time='2026-12-21'><Cube currency='USD' rate='1.0707'/>
            <Cube currency='JPY' rate='173.05'/><Cube currency='GBP' rate='0.83743'/></Cube></Cube></Envelope>
            """.utf8)
        let rates = try XCTUnwrap(Rates(xml: xml))
        func money(_ text: String) -> Answer? {
            guard case .answer(let answer) = Calculator.answer(text, rates: rates, local: "JPY") else { return nil }
            return answer
        }
        XCTAssertEqual(
            money("100 usd to jpy"),
            Answer(
                input: "100 usd", inputLabel: "US Dollar", text: "¥16,162", label: "Japanese Yen", copy: "16162",
                source: "ECB · 2026-12-21"))
        XCTAssertEqual(money("1usd")?.text, "¥162")
        XCTAssertNil(money("100円"))
        XCTAssertEqual(money("5.5 eur to usd")?.text, "$5.89")
        for text in ["$100 to ¥", "100ドルを円", "100 USD in yen"] { XCTAssertEqual(money(text)?.copy, "16162", text) }
        XCTAssertEqual(money("1 eur to usd")?.copy, "1.07")
        XCTAssertEqual(money("0.5 jpy to usd")?.copy, "0.003094")
        XCTAssertEqual(money("1ポンドを円")?.copy, "207")
        XCTAssertEqual(money("1ポンドをkg")?.copy, "0.4536")
        XCTAssertNil(money("100 usd to twd"))
        XCTAssertEqual(Calculator.answer("100 usd to jpy"), .needsRates)
        XCTAssertTrue(Calculator.usesRates("100 usd to jpy"))
        XCTAssertTrue(Calculator.usesRates("100 usd", local: "JPY"))
        for text in ["100 jpy", "1 lb to kg", "10 km", "1+1"] { XCTAssertFalse(Calculator.usesRates(text, local: "JPY"), text) }
        for bad in ["", "<a/>", "<Cube time='2026-12-21'><Cube currency='USD' rate='0'/></Cube>"] {
            XCTAssertNil(Rates(xml: Data(bad.utf8)), bad)
        }

        var saves = 0
        let start = Date(timeIntervalSince1970: 0)
        let good = ExchangeRates(nil, save: { _ in saves += 1 }, fetch: { xml })
        let first = try XCTUnwrap(good.refresh(now: start))
        XCTAssertNil(good.refresh(now: start))  // Still fetching.
        await first.value
        XCTAssertEqual(good.rates, rates)
        XCTAssertEqual(saves, 1)
        XCTAssertNil(good.refresh(now: start + 6 * 3600 - 1))
        XCTAssertNotNil(good.refresh(now: start + 6 * 3600))
        let old = SavedRates(rates: rates, fetched: start - 7 * 3600)
        let broken = ExchangeRates(old, save: { _ in XCTFail() }, fetch: { Data("<a/>".utf8) })
        await broken.refresh(now: start)?.value
        XCTAssertEqual(broken.rates, rates)
        XCTAssertEqual(broken.status, "Exchange rates are unavailable")
        XCTAssertNil(broken.refresh(now: start + 59))
        XCTAssertNotNil(broken.refresh(now: start + 60))
    }
}
