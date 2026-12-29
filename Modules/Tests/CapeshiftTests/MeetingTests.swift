import XCTest

@testable import Meetings

final class MeetingTests: XCTestCase {
    func testMeetings() {
        func link(_ texts: String?...) -> String? { MeetingLink.first(in: texts)?.url.absoluteString }
        let zoom = "https://acme.zoom.us/j/123456789?pwd=aB-c_1.1"
        XCTAssertEqual(link(nil, "会議室A", "参加: \(zoom)、パスコード 1"), zoom)
        XCTAssertEqual(link("https://zoom.us/u/abc https://support.zoom.us/hc \(zoom)"), zoom)
        XCTAssertEqual(link("https://meet.google.com/abc-defg-hij", zoom), "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(
            link(#"<a href="https://zoom.us/j/123456789?a=1&amp;pwd=x">Join</a>"#), "https://zoom.us/j/123456789?a=1&pwd=x")
        XCTAssertEqual(link("Join<br>\(zoom)<br>ID&nbsp;1"), zoom)
        XCTAssertEqual(link("https://www.google.com/url?q=https://zoom.us/j/123456789?pwd%3Dabc&sa=D"),
            "https://zoom.us/j/123456789?pwd=abc")
        XCTAssertEqual(
            link("https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2F19%253ameeting_abc%2540thread.v2%2F0&data=05"),
            "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0")
        for text in ["https://zoom.us.example.com/j/123456789", "http://zoom.us/j/123456789", "https://meet.google.com/", "https://teams.microsoft.com/"] {
            XCTAssertNil(link(text), text)
        }
        func app(_ text: String) -> String? { MeetingLink.first(in: [text])?.appURL?.absoluteString }
        XCTAssertEqual(app(zoom), "zoommtg://acme.zoom.us/join?action=join&confno=123456789&pwd=aB-c_1.1")
        XCTAssertNil(app("https://zoom.us/my/someone"))
        XCTAssertNil(app("https://meet.google.com/abc-defg-hij"))
        XCTAssertEqual(app("https://teams.live.com/meet/123?p=x"), "msteams://teams.live.com/meet/123?p=x")

        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        func meeting(_ id: String, _ from: Double = 0, _ to: Double = 30, link: Bool = true, title: String = "MTG") -> Meeting {
            Meeting(id: id, title: title, start: at(from), end: at(to),
                link: link ? MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij")!) : nil)
        }
        var agenda = Agenda()
        agenda.replace([meeting("b", 10, 40), meeting("a"), meeting("a"), meeting("c", link: false)], at: at(-1))
        XCTAssertEqual(agenda.alerts, [])
        agenda.advance(to: start)
        XCTAssertEqual(agenda.alerts.map(\.id), ["a"])
        agenda.advance(to: at(29))
        XCTAssertEqual(agenda.alerts.map(\.id), ["a"])  // b の開始から 5 分を過ぎて初めて更新された
        agenda.advance(to: at(30))
        XCTAssertEqual(agenda.alerts, [])

        agenda.replace([meeting("e", 40, 40)], at: at(40))
        XCTAssertEqual(agenda.alerts.map(\.id), ["e"])

        agenda = Agenda()
        agenda.replace([meeting("a"), meeting("b"), meeting("c", 10, 40)], at: at(-5))
        agenda.join("a")
        XCTAssertEqual(agenda.next(at: at(-5), lead: nil)?.id, "a")
        agenda.dismiss("b")
        agenda.advance(to: start)
        XCTAssertEqual(agenda.alerts, [])
        XCTAssertEqual(agenda.next(at: at(4), lead: nil)?.id, "a")
        XCTAssertEqual(agenda.next(at: at(5), lead: nil)?.id, "c")
        XCTAssertNil(agenda.next(at: at(5), lead: 4))
        XCTAssertEqual(agenda.next(at: at(5), lead: 5)?.id, "c")
        agenda.advance(to: at(10))
        agenda.replace([], at: at(11))
        XCTAssertEqual(agenda.alerts, [])
        agenda.replace([meeting("d", 24 * 60 + 1, 24 * 60 + 30)], at: start)
        XCTAssertNil(agenda.next(at: start, lead: nil))

        XCTAssertEqual(meeting("a").label(at: at(-11.5)), "MTG · in 12 min")
        XCTAssertEqual(meeting("a").label(at: at(-65)), "MTG · in 1 h 5 min")
        XCTAssertEqual(meeting("a").label(at: at(-120)), "MTG · in 2 h")
        XCTAssertEqual(meeting("a", title: "週次\n定例").label(at: start), "週次 定例 · now")
        XCTAssertEqual(meeting("a", title: " ").label(at: start), "Untitled Event · now")
        XCTAssertEqual(
            meeting("a", title: String(repeating: "あ", count: 25)).label(at: start),
            String(repeating: "あ", count: 24) + "… · now")
    }
}
