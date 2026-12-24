import Foundation
import SQLite3

enum SQLValue {
    case null
    case int(Int64)
    case text(String)
    case blob(Data)

    static func uuid(_ id: UUID?) -> SQLValue { id.map { .text($0.uuidString) } ?? .null }

    var int: Int64? { if case .int(let value) = self { value } else { nil } }
    var text: String? { if case .text(let value) = self { value } else { nil } }
    var blob: Data? { if case .blob(let value) = self { value } else { nil } }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal wrapper over the system SQLite. Not thread safe: owned by one actor.
final class SQLiteDatabase {
    private(set) var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close_v2(handle)
            throw InventoryError.database(message)
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close_v2(handle) }

    private var lastError: InventoryError {
        .database(String(cString: sqlite3_errmsg(handle)))
    }

    /// Runs one or more statements that take no parameters.
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError }
    }

    @discardableResult
    func query(_ sql: String, _ parameters: [SQLValue] = []) throws -> [[SQLValue]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError }
        defer { sqlite3_finalize(statement) }

        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32 =
                switch parameter {
                case .null: sqlite3_bind_null(statement, index)
                case .int(let value): sqlite3_bind_int64(statement, index, value)
                case .text(let value): sqlite3_bind_text(statement, index, value, -1, transient)
                case .blob(let data):
                    data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient)
                    }
                }
            guard status == SQLITE_OK else { throw lastError }
        }

        var rows: [[SQLValue]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                return rows
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER:
                        return .int(sqlite3_column_int64(statement, column))
                    case SQLITE_TEXT:
                        return .text(String(cString: sqlite3_column_text(statement, column)))
                    case SQLITE_BLOB:
                        let count = Int(sqlite3_column_bytes(statement, column))
                        guard let bytes = sqlite3_column_blob(statement, column) else { return .blob(Data()) }
                        return .blob(Data(bytes: bytes, count: count))
                    default:
                        return .null
                    }
                })
            default:
                throw lastError
            }
        }
    }

    func scalar(_ sql: String, _ parameters: [SQLValue] = []) throws -> SQLValue {
        try query(sql, parameters).first?.first ?? .null
    }

    private var depth = 0

    /// All-or-nothing. Nested calls join the outer transaction.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        if depth > 0 { return try body() }
        try execute("BEGIN IMMEDIATE")
        depth += 1
        defer { depth -= 1 }
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Replaces this database's contents with `source`'s using SQLite's online backup API.
    func copyContents(from source: SQLiteDatabase) throws {
        guard let backup = sqlite3_backup_init(handle, "main", source.handle, "main") else { throw lastError }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else { throw lastError }
    }
}
