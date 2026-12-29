import XCTest

@testable import AppShell
@testable import SystemCommands

final class ProcessTests: XCTestCase {
    func testPortSearchAndOpenFiles() throws {
        XCTAssertEqual(PortQuery("3000"), .search)
        XCTAssertEqual(PortQuery("3000", ports: true), .number(3000))
        XCTAssertEqual(PortQuery(" :3000 "), .number(3000))
        XCTAssertEqual(PortQuery("port:65535"), .number(65535))
        XCTAssertEqual(PortQuery(":"), .all)
        for query in [":0", "port:65536", ":3000x", ":-1"] { XCTAssertEqual(PortQuery(query), .invalid) }

        let socket = "f6\0tIPv4\0n*:3000\0TST=LISTEN\0\n"
        let files = try OpenFiles("p42\0\n" + socket + socket + "f7\0tIPv6\0n[::1]:3000\0TST=LISTEN\0\np43\0\n" + socket)
        let owners = try files.bindings()
        XCTAssertEqual(owners[42]?[3000], ["*:3000 (IPv4)", "[::1]:3000 (IPv6)"])
        XCTAssertEqual(owners[43]?[3000]?.count, 1)
        let details = try OpenFiles(
            "p42\0\nftxt\0tREG\0n/bin/node\0\nf3\0tREG\0n/tmp/日本 語\nfile\0\nf4\0tIPv4\0na:1->b:2\0TST=ESTABLISHED\0\n")
        XCTAssertEqual(details.values(connections: false), ["/tmp/日本 語\nfile"])
        XCTAssertEqual(details.values(connections: true), ["a:1->b:2"])
        XCTAssertThrowsError(try details.bindings())
        XCTAssertThrowsError(try OpenFiles("lsof: failed\n"))
    }

    @MainActor func testProcessSortingAndPortConfirmation() async throws {
        struct Owner: ProcessItem {
            let pid: Int32, memory: Int64, cpu: Double, port: Int?
            var id: String { String(pid) }
            let name = "node", path = "/bin/node", isApp = false
            let restriction: String? = nil, directory: String? = "/tmp/project"
            let listeners = [3000: ["*:3000"]]
            static func load(ports: Bool, port: Int?) async throws -> [Self] {
                let first = Self(pid: 42, memory: 10, cpu: 90, port: port)
                return ports ? [first] : [first, Self(pid: 43, memory: 100, cpu: 5, port: nil)]
            }
            func reviewed() async throws -> Self { self }
            func inspect(connections: Bool) async throws -> [String] { [] }
            func stop(force: Bool) async throws -> (message: String, close: Bool) { ("stopped", true) }
        }
        let list = ProcessModel<Owner>(ports: false, port: nil, close: {}, notice: { _ in })
        list.reload()
        for _ in 0..<1000 where list.loading { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertNil(list.selection)
        list.move(1)
        XCTAssertEqual(list.selected?.pid, 42)
        list.memory = true
        XCTAssertNil(list.selection)
        list.move(1)
        XCTAssertEqual(list.selected?.pid, 43)
        list.filterRows()
        XCTAssertEqual(list.selected?.pid, 43)
        list.change(ports: false, query: "node")
        XCTAssertNil(list.selection)
        list.move(1)
        list.open(3000)
        list.open(3001)
        list.back()
        XCTAssertEqual(list.query, "3000")
        list.back()
        XCTAssertEqual(list.query, "node")
        XCTAssertEqual(list.selection, "43")
        list.dismiss()

        var results = [String]()
        let model = ProcessModel<Owner>(ports: true, port: 3000, close: {}, notice: { results.append($0) })
        defer { model.dismiss() }
        model.reload(autoOpen: true)
        for _ in 0..<1000 where model.target == nil { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(model.target?.pid, 42)
        XCTAssertFalse(model.confirms)
        model.move(1)
        model.showDetails()
        model.accept()
        model.back()
        XCTAssertFalse(model.confirms)
        XCTAssertTrue(results.isEmpty)
        model.move(1)
        model.accept()
        model.accept()
        for _ in 0..<1000 where results.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(results, ["stopped"])
    }
}
