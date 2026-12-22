import CommandAPI
import CryptoKit
import Foundation
import SQLite3

public actor HistoryStore {
    private let directory: URL
    private let file: URL
    private var database: Database?

    public init(directory: URL = .applicationSupportDirectory.appending(path: "Capeshift/History")) {
        self.directory = directory
        file = directory.appending(path: "history.sqlite")
    }

    func record(
        _ content: ClipboardContent, source: String?, at date: Date, keeping since: Date, limit: Int = 1000
    ) throws {
        let database = try create()
        var values: [Database.Value]
        switch content {
        case .text(let text):
            values = [.data(digest("text", Data(text.utf8))), .text(text), .text(folded(text)), .null, .null, .null]
        case .image(let png, let width, let height):
            values = [.data(digest("image", png)), .null, .null, .data(png), .int(Int64(width)), .int(Int64(height))]
        }
        values += [source.map { .text($0) } ?? .null, .double(date.timeIntervalSince1970)]
        try database.transaction {
            try database.run(
                """
                INSERT INTO entries (hash, text, folded, png, width, height, source, date)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (hash) DO UPDATE SET date = excluded.date, source = excluded.source
                WHERE excluded.date > entries.date
                """, values)
            try expire(before: since, in: database)
            try database.run(
                """
                DELETE FROM entries
                WHERE id NOT IN (SELECT id FROM entries ORDER BY date DESC, id DESC LIMIT ?)
                """, [.int(Int64(limit))])
        }
    }

    public func touch(_ id: Int64, at date: Date = .now) throws {
        try existing()?.run(
            "UPDATE entries SET date = max(date, ?) WHERE id = ?", [.double(date.timeIntervalSince1970), .int(id)])
    }

    public func search(_ query: String) throws -> [ClipboardEntry] {
        guard let database = try existing() else { return [] }
        let filter = query.isEmpty ? "" : "WHERE instr(folded, ?) > 0"
        return try database.rows(
            """
            SELECT id, substr(text, 1, 200), width, height, source, date
            FROM entries \(filter) ORDER BY date DESC, id DESC
            """, query.isEmpty ? [] : [.text(folded(query))]
        ) { row in
            let text = row.text(1)
            return ClipboardEntry(
                id: row.int(0),
                title: text.map { $0.components(separatedBy: .newlines).joined(separator: " ") }
                    ?? "Image \(row.int(2))×\(row.int(3))",
                isImage: text == nil, source: row.text(4),
                date: Date(timeIntervalSince1970: row.double(5)))
        }
    }

    public func content(_ id: Int64) throws -> ClipboardContent? {
        try existing()?.rows("SELECT text, png, width, height FROM entries WHERE id = ?", [.int(id)]) { row in
            row.text(0).map { .text($0) }
                ?? .image(png: row.data(1), width: Int(row.int(2)), height: Int(row.int(3)))
        }.first
    }

    public func ids(in period: ClipboardPeriod, now: Date = .now) throws -> [Int64] {
        let start = period.start(from: now)?.timeIntervalSince1970 ?? -.infinity
        return try existing()?.rows("SELECT id FROM entries WHERE date >= ?", [.double(start)]) { $0.int(0) } ?? []
    }

    public func delete(_ ids: [Int64]) throws {
        guard let database = try existing() else { return }
        try database.transaction {
            for id in ids { try database.run("DELETE FROM entries WHERE id = ?", [.int(id)]) }
        }
    }

    func prune(before date: Date) throws {
        guard let database = try existing() else { return }
        try expire(before: date, in: database)
    }

    private func expire(before date: Date, in database: Database) throws {
        try database.run("DELETE FROM entries WHERE date < ?", [.double(date.timeIntervalSince1970)])
    }

    private func create() throws -> Database {
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw Database.failure
            }
            database = nil
        }
        return try open()
    }

    /// Reading never creates the database.
    private func existing() throws -> Database? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try open()
    }

    private func open() throws -> Database {
        if let database { return database }
        let next = try Database(file)
        database = next
        return next
    }
}

private func folded(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }

private func digest(_ kind: String, _ data: Data) -> Data {
    var hash = SHA256()
    hash.update(data: Data(kind.utf8))
    hash.update(data: data)
    return Data(hash.finalize())
}

private final class Database {
    enum Value {
        case null
        case int(Int64)
        case double(Double)
        case text(String)
        case data(Data)
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : String(decoding: data(column), as: UTF8.self)
        }
        func data(_ column: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }
    }

    // SQLite messages can quote values, so they never leave this file.
    static let failure = Failure.message("Couldn’t access clipboard history.")

    private var handle: OpaquePointer?

    init(_ file: URL) throws {
        // A failed initializer still runs deinit, which closes the handle.
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw Self.failure
        }
        sqlite3_busy_timeout(handle, 1000)
        _ = try rows("PRAGMA secure_delete = ON") { _ in }
        switch try rows("PRAGMA user_version", read: { $0.int(0) }).first {
        case 1: break
        case 0:
            try run("PRAGMA auto_vacuum = FULL")
            try transaction {
                try run(
                    """
                    CREATE TABLE entries (
                        id INTEGER PRIMARY KEY AUTOINCREMENT, hash BLOB NOT NULL UNIQUE, text TEXT, folded TEXT,
                        png BLOB, width INTEGER, height INTEGER, source TEXT, date REAL NOT NULL)
                    """)
                try run("PRAGMA user_version = 1")
            }
        default: throw Failure.message("Clipboard history uses an unsupported version.")
        }
    }

    deinit { sqlite3_close_v2(handle) }

    func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try rows(sql, values) { _ in }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], read: (Row) throws -> T) throws -> [T] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw Self.failure
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { try bind(value, at: Int32(index + 1), to: statement) }
        var result = [T]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(try read(Row(statement: statement)))
            case SQLITE_DONE: return result
            default: throw Self.failure
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            // SQLite may already have rolled back, for example when the disk is full.
            try? run("ROLLBACK")
            throw error
        }
    }

    private func bind(_ value: Value, at index: Int32, to statement: OpaquePointer) throws {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let status: Int32 =
            switch value {
            case .null: sqlite3_bind_null(statement, index)
            case .int(let value): sqlite3_bind_int64(statement, index, value)
            case .double(let value): sqlite3_bind_double(statement, index, value)
            case .text(let value): sqlite3_bind_text(statement, index, value, Int32(value.utf8.count), copy)
            case .data(let value):
                value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), copy) }
            }
        guard status == SQLITE_OK else { throw Self.failure }
    }
}
