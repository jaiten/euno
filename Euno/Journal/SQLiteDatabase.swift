import Foundation
import SQLite3

/// A small, synchronous SQLite wrapper. Not thread-safe: use one instance from one actor or queue.
final class SQLiteDatabase {
    enum Value: Equatable {
        case null, int(Int64), double(Double), text(String)
    }

    struct Row {
        let values: [String: Value]
        subscript(_ column: String) -> Value { values[column] ?? .null }
        func string(_ column: String) -> String? { if case .text(let v) = self[column] { return v }; return nil }
        func int(_ column: String) -> Int? {
            switch self[column] { case .int(let v): return Int(v); case .double(let v): return Int(v); default: return nil }
        }
        func double(_ column: String) -> Double? {
            switch self[column] { case .double(let v): return v; case .int(let v): return Double(v); default: return nil }
        }
        func bool(_ column: String) -> Bool { (int(column) ?? 0) != 0 }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { "Database error: \(message)" }
    }

    private var handle: OpaquePointer?
    let path: String

    /// Opens (creating if needed) a database. Pass ":memory:" for an in-memory database in tests.
    init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open"
            sqlite3_close(handle)
            throw Failure(message: message)
        }
        sqlite3_busy_timeout(handle, 2000)
        // Privacy: overwrite deleted content instead of leaving it in free pages.
        try execute("PRAGMA secure_delete = ON")
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" { try execute("PRAGMA journal_mode = WAL") }
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw Failure(message: message)
        }
    }

    @discardableResult
    func run(_ sql: String, _ arguments: [Value?] = []) throws -> Int {
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { throw lastError() }
        return Int(sqlite3_changes(handle))
    }

    func query(_ sql: String, _ arguments: [Value?] = []) throws -> [Row] {
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw lastError() }
            var values: [String: Value] = [:]
            for i in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, i))
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: values[name] = .int(sqlite3_column_int64(statement, i))
                case SQLITE_FLOAT: values[name] = .double(sqlite3_column_double(statement, i))
                case SQLITE_TEXT: values[name] = .text(String(cString: sqlite3_column_text(statement, i)))
                default: values[name] = .null
                }
            }
            rows.append(Row(values: values))
        }
        return rows
    }

    func scalarInt(_ sql: String, _ arguments: [Value?] = []) throws -> Int? {
        try query(sql, arguments).first.flatMap { row in row.values.values.first.flatMap { value -> Int? in
            if case .int(let v) = value { return Int(v) }; return nil } }
    }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    /// Runs `body` in a transaction, rolling back if it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ arguments: [Value?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        for (offset, argument) in arguments.enumerated() {
            let index = Int32(offset + 1)
            switch argument ?? .null {
            case .null: sqlite3_bind_null(statement, index)
            case .int(let v): sqlite3_bind_int64(statement, index, v)
            case .double(let v): sqlite3_bind_double(statement, index, v)
            case .text(let v): sqlite3_bind_text(statement, index, v, -1, SQLiteDatabase.transient)
            }
        }
        return statement
    }

    private func lastError() -> Failure { Failure(message: String(cString: sqlite3_errmsg(handle))) }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

extension SQLiteDatabase.Value {
    static func from(_ value: String?) -> Self { value.map { .text($0) } ?? .null }
    static func from(_ value: Int?) -> Self { value.map { .int(Int64($0)) } ?? .null }
    static func from(_ value: Double?) -> Self { value.map { .double($0) } ?? .null }
    static func from(_ value: Bool) -> Self { .int(value ? 1 : 0) }
}
