import Foundation
import SQLite3

/// One database per workspace. A commit can update a reply, its draft and its usage together.
final class LocalRecords {
    enum Kind: Int32 {
        case settings, conversation, message, draft, usage, usageDate
    }

    struct Row {
        let owner: String
        let slot: Int
        let data: Data
        let position: Int64
    }

    private let handle: OpaquePointer
    private let cipher: VaultCipher?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(file: URL, cipher: VaultCipher?, create: Bool = false) throws {
        if create {
            let descriptor = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(descriptor)
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw CocoaError(.fileReadUnknown)
        }
        handle = db
        self.cipher = cipher
        try execute("PRAGMA secure_delete = ON")
        if create {
            try execute("""
                CREATE TABLE records (
                    kind INTEGER NOT NULL, owner TEXT NOT NULL, slot INTEGER NOT NULL, position INTEGER NOT NULL, data BLOB NOT NULL,
                    PRIMARY KEY (kind, owner, slot)
                ) WITHOUT ROWID;
                CREATE INDEX record_order ON records (kind, position);
                PRAGMA user_version = 1;
                """)
        } else {
            try statement("PRAGMA user_version") { stmt in
                try check(sqlite3_step(stmt), expecting: SQLITE_ROW)
                guard sqlite3_column_int(stmt, 0) == 1 else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }

    deinit { sqlite3_close(handle) }

    func transaction(_ change: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try change()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func key(_ id: String) throws -> String { try cipher?.recordKey(id) ?? id }

    func write<T: Encodable>(_ value: T, kind: Kind, owner: String = "", slot: Int = 0, moveToEnd: Bool = false) throws {
        let encoded = try JSONEncoder().encode(value)
        let data = try cipher?.seal(encoded, scope: scope(kind, owner, slot)) ?? encoded
        try statement("""
            INSERT INTO records (kind, owner, slot, position, data)
            VALUES (?1, ?2, ?3, CASE WHEN ?5 THEN
                (SELECT COALESCE(MAX(position), 0) + 1 FROM records WHERE kind = ?1)
                ELSE 0 END, ?4)
            ON CONFLICT (kind, owner, slot) DO UPDATE SET data = excluded.data,
                position = CASE WHEN ?5 THEN excluded.position ELSE records.position END
            """) { stmt in
            try bind(stmt, kind, owner, slot)
            try check(data.withUnsafeBytes {
                sqlite3_bind_blob64(stmt, 4, $0.baseAddress, UInt64($0.count), Self.transient)
            })
            try check(sqlite3_bind_int(stmt, 5, moveToEnd ? 1 : 0))
            try check(sqlite3_step(stmt), expecting: SQLITE_DONE)
        }
    }

    func remove(_ kind: Kind, owner: String, from slot: Int = 0) throws {
        try statement("DELETE FROM records WHERE kind = ?1 AND owner = ?2 AND slot >= ?3") { stmt in
            try bind(stmt, kind, owner, slot)
            try check(sqlite3_step(stmt), expecting: SQLITE_DONE)
        }
    }

    func readRows(_ kind: Kind, owner: String? = nil, newestFirst: Bool = false,
                  usageRange: Range<Date>? = nil, missing: Kind? = nil, _ read: (Row) throws -> Void) throws {
        let order = switch (kind, newestFirst) {
        case (_, true): "position DESC"
        case (.usage, false): "position"
        default: "owner, slot"
        }
        let ownerFilter = owner == nil ? "" : " AND owner = ?2"
        let missingFilter = missing.map { """
             AND NOT EXISTS (SELECT 1 FROM records AS other WHERE other.kind = \($0.rawValue) AND other.owner = records.owner)
            """ } ?? ""
        let sql = usageRange == nil
            ? "SELECT owner, slot, data, position FROM records WHERE kind = ?1\(ownerFilter)\(missingFilter) ORDER BY \(order)"
            : """
                SELECT records.owner, records.slot, records.data, records.position FROM usage_dates
                CROSS JOIN records ON records.kind = ?1 AND records.owner = usage_dates.owner
                WHERE usage_dates.date >= ?3 AND usage_dates.date < ?4 ORDER BY records.position
                """
        try statement(sql) { stmt in
            try check(sqlite3_bind_int(stmt, 1, kind.rawValue))
            if let owner { try bindOwner(stmt, owner) }
            if let usageRange {
                try check(sqlite3_bind_double(stmt, 3, usageRange.lowerBound.timeIntervalSinceReferenceDate))
                try check(sqlite3_bind_double(stmt, 4, usageRange.upperBound.timeIntervalSinceReferenceDate))
            }
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return }
                try check(status, expecting: SQLITE_ROW)
                guard let text = sqlite3_column_text(stmt, 0), let bytes = sqlite3_column_blob(stmt, 2) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let owner = String(decoding: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(stmt, 0))), as: UTF8.self)
                let slot = Int(sqlite3_column_int64(stmt, 1))
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
                let decoded = try cipher?.open(data, scope: scope(kind, owner, slot)) ?? data
                try read(Row(owner: owner, slot: slot, data: decoded, position: sqlite3_column_int64(stmt, 3)))
            }
        }
    }

    func hasRows(_ kind: Kind, owner: String? = nil) throws -> Bool {
        let ownerFilter = owner == nil ? "" : " AND owner = ?2"
        return try statement("SELECT 1 FROM records WHERE kind = ?1\(ownerFilter) LIMIT 1") { stmt in
            try check(sqlite3_bind_int(stmt, 1, kind.rawValue))
            if let owner { try bindOwner(stmt, owner) }
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return false }
            try check(status, expecting: SQLITE_ROW)
            return true
        }
    }

    // Ordinary dates can be queried by SQLite. The private projection uses
    // sealed records, so neither dates nor month/day groupings are exposed.
    private var usageIndexReady = false
    private var privateDates: [String: Date]?

    func prepareUsageIndex() throws {
        guard cipher == nil, !usageIndexReady else { return }
        let kind = Kind.usage.rawValue
        try transaction {
            try execute("""
                CREATE TABLE IF NOT EXISTS usage_dates (owner TEXT PRIMARY KEY, date REAL NOT NULL) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS usage_date_order ON usage_dates (date);
                CREATE TRIGGER IF NOT EXISTS usage_date_delete AFTER DELETE ON records WHEN OLD.kind = \(kind)
                    BEGIN DELETE FROM usage_dates WHERE owner = OLD.owner; END;
                """)
            let decoder = JSONDecoder()
            try statement("""
                SELECT owner, data FROM records WHERE kind = \(kind) AND
                    NOT EXISTS (SELECT 1 FROM usage_dates WHERE usage_dates.owner = records.owner)
                """) { stmt in
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW)
                    try Task.checkCancellation()
                    guard let owner = sqlite3_column_text(stmt, 0), let bytes = sqlite3_column_blob(stmt, 1) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let key = String(decoding: UnsafeBufferPointer(start: owner, count: Int(sqlite3_column_bytes(stmt, 0))), as: UTF8.self)
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
                    let record = try decoder.decode(UsageRecord.self, from: data)
                    try setUsageDate(record.date, for: key)
                }
            }
        }
        usageIndexReady = true
    }

    func privateUsageOwners(in range: Range<Date>) throws -> [String] {
        if privateDates == nil {
            let decoder = JSONDecoder()
            try transaction {
                try readRows(.usage, missing: .usageDate) { row in
                    try Task.checkCancellation()
                    let record = try decoder.decode(UsageRecord.self, from: row.data)
                    try write(record.date, kind: .usageDate, owner: row.owner)
                }
            }
            var index: [String: Date] = [:]
            try readRows(.usageDate) { row in
                try Task.checkCancellation()
                index[row.owner] = try decoder.decode(Date.self, from: row.data)
            }
            privateDates = index
        }
        return privateDates?.compactMap { range.contains($0.value) ? $0.key : nil } ?? []
    }

    func writeUsage(_ record: UsageRecord) throws {
        let owner = try key(record.id)
        guard try !hasRows(.usage, owner: owner) else { return }
        try write(record, kind: .usage, owner: owner, moveToEnd: true)
        if cipher != nil {
            try write(record.date, kind: .usageDate, owner: owner)
            privateDates?[owner] = record.date
        } else if usageIndexReady {
            try setUsageDate(record.date, for: owner)
        }
    }

    func removeUsage(_ id: String) throws {
        let owner = try key(id)
        try remove(.usage, owner: owner)
        if cipher != nil {
            try remove(.usageDate, owner: owner)
            privateDates?[owner] = nil
        }
    }

    private func setUsageDate(_ date: Date, for owner: String) throws {
        try statement("INSERT INTO usage_dates (owner, date) VALUES (?2, ?3)") { stmt in
            try bindOwner(stmt, owner)
            try check(sqlite3_bind_double(stmt, 3, date.timeIntervalSinceReferenceDate))
            try check(sqlite3_step(stmt), expecting: SQLITE_DONE)
        }
    }

    private func scope(_ kind: Kind, _ owner: String, _ slot: Int) -> String {
        "records:\(kind.rawValue):\(slot):\(owner)"
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    private func statement<T>(_ sql: String, _ run: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        guard let statement else { throw CocoaError(.fileReadCorruptFile) }
        defer { sqlite3_finalize(statement) }
        return try run(statement)
    }

    private func bind(_ statement: OpaquePointer, _ kind: Kind, _ owner: String, _ slot: Int) throws {
        try check(sqlite3_bind_int(statement, 1, kind.rawValue))
        try bindOwner(statement, owner)
        try check(sqlite3_bind_int64(statement, 3, Int64(slot)))
    }

    private func bindOwner(_ statement: OpaquePointer, _ owner: String) throws {
        try check(owner.withCString {
            sqlite3_bind_text64(statement, 2, $0, UInt64(owner.utf8.count), Self.transient, UInt8(SQLITE_UTF8))
        })
    }

    private func check(_ status: Int32, expecting expected: Int32 = SQLITE_OK) throws {
        guard status == expected else {
            throw NSError(domain: "SQLite", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))])
        }
    }
}
