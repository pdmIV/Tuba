import Foundation
import SQLite3

// Each discussion has an independent scratch database. An empty filename asks
// SQLite for a temporary file that is deleted when the connection closes.
actor DiscussionArchive {
    struct Size:Sendable {
        var rows = 0
        var bytes = 0
        var timed = 0
    }

    private enum Failure:Error { case database }
    private final class Connection {
        let handle:OpaquePointer
        init(memory:Bool) throws {
            var pointer:OpaquePointer?
            guard sqlite3_open(memory ? ":memory:" : "",&pointer) == SQLITE_OK,let pointer else {
                sqlite3_close(pointer)
                throw Failure.database
            }
            handle = pointer
        }
        deinit { sqlite3_close(handle) }
    }

    private let memory:Bool
    private var connection:Connection?
    private var size = Size()
    // Reuse text and parsed timestamp ranges across overlapping windows.
    private var decoded:[Int64:DiscussionItem] = [:]
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(memory:Bool) { self.memory = memory }

    private func database() throws -> OpaquePointer {
        if let connection { return connection.handle }
        let db = try Connection(memory:memory)
        let schema = """
        PRAGMA page_size=4096;
        PRAGMA max_page_count=25600;
        PRAGMA cache_size=-512;
        PRAGMA temp_store=MEMORY;
        PRAGMA journal_mode=MEMORY;
        CREATE TABLE comments (seq INTEGER PRIMARY KEY, id TEXT UNIQUE, score INTEGER, body TEXT);
        CREATE INDEX popular ON comments(score DESC,seq);
        CREATE TABLE moments (bucket INTEGER, score INTEGER, seq INTEGER,
                              PRIMARY KEY(bucket,score DESC,seq)) WITHOUT ROWID;
        """
        guard sqlite3_exec(db.handle,schema,nil,nil,nil) == SQLITE_OK else { throw Failure.database }
        connection = db
        return db.handle
    }

    private func prepare(_ sql:String) throws -> OpaquePointer {
        var statement:OpaquePointer?
        guard sqlite3_prepare_v2(try database(),sql,-1,&statement,nil) == SQLITE_OK,let statement else {
            throw Failure.database
        }
        return statement
    }

    private func bind(_ string:String,to statement:OpaquePointer,at index:Int32) throws {
        let transient = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement,index,string,-1,transient) == SQLITE_OK else { throw Failure.database }
    }

    // The continuation is advanced by the caller only after a whole batch commits.
    func append(_ rows:[DiscussionItem]) throws -> Size {
        let db = try database()
        let insert = try prepare("INSERT OR IGNORE INTO comments(id,score,body) VALUES(?,?,?)")
        defer { sqlite3_finalize(insert) }
        let mark = try prepare("INSERT OR IGNORE INTO moments VALUES(?,?,?)")
        defer { sqlite3_finalize(mark) }
        let pages = try prepare("PRAGMA page_count")
        defer { sqlite3_finalize(pages) }
        var updated = size
        guard sqlite3_exec(db,"BEGIN",nil,nil,nil) == SQLITE_OK else { throw Failure.database }
        do {
            for row in rows {
                try Task.checkCancellation()
                let score = Int64(min(1_000_000_000,max(0,row.likes ?? 0))) +
                    (row.isPinned || row.isHeartedByCreator ? 2_000_000_000 : 0)
                sqlite3_reset(insert)
                try bind(row.id,to:insert,at:1)
                sqlite3_bind_int64(insert,2,score)
                try bind(String(decoding:try encoder.encode(row),as:UTF8.self),to:insert,at:3)
                guard sqlite3_step(insert) == SQLITE_DONE else { throw Failure.database }
                guard sqlite3_changes(db) > 0 else { continue }
                let seq = sqlite3_last_insert_rowid(db)
                updated.rows += 1
                var buckets = Set(row.timestamps.map { $0.seconds / 5 })
                if let t = row.playbackSeconds,t.isFinite,t >= 0,t < 1e9 { buckets.insert(Int(t / 5)) }
                if !buckets.isEmpty { updated.timed += 1 }
                for bucket in buckets {
                    sqlite3_reset(mark)
                    sqlite3_bind_int64(mark,1,Int64(bucket))
                    sqlite3_bind_int64(mark,2,score)
                    sqlite3_bind_int64(mark,3,seq)
                    guard sqlite3_step(mark) == SQLITE_DONE else { throw Failure.database }
                }
            }
            guard sqlite3_step(pages) == SQLITE_ROW else { throw Failure.database }
            updated.bytes = Int(sqlite3_column_int64(pages,0)) * 4096
            sqlite3_reset(pages)
            guard sqlite3_exec(db,"COMMIT",nil,nil,nil) == SQLITE_OK else { throw Failure.database }
            size = updated
            return updated
        } catch {
            sqlite3_exec(db,"ROLLBACK",nil,nil,nil)
            throw error
        }
    }

    private func read(_ statement:OpaquePointer,limit:Int = .max) throws -> [DiscussionItem] {
        var result = [DiscussionItem]()
        var cost = 0
        var kept = [Int64:DiscussionItem]()
        defer { if limit != .max && !Task.isCancelled { decoded = kept } }
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                guard let body = sqlite3_column_text(statement,0) else { throw Failure.database }
                let length = Int(sqlite3_column_bytes(statement,0))
                cost += length * 2 + 512
                if cost > limit && !result.isEmpty { return result }
                let key = sqlite3_column_int64(statement,1)
                let row:DiscussionItem
                if let cached = decoded[key] { row = cached }
                else {
                    var item = try decoder.decode(DiscussionItem.self,from:Data(bytes:body,count:length))
                    item.timestamps = CommentTimestamp.matches(item.text)
                    row = item
                }
                if limit != .max { kept[key] = row }
                result.append(row)
            default: throw Failure.database
            }
        }
    }

    func releaseWindow() { decoded.removeAll() }

    func page(after offset:Int) throws -> [DiscussionItem] {
        let query = try prepare("SELECT body,seq FROM comments WHERE seq > ? ORDER BY seq LIMIT 100")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query,1,Int64(offset))
        return try read(query)
    }

    // Limit each five-second interval independently so a viral moment cannot
    // displace every other timestamp. Include lookahead for the next refresh.
    func window(around seconds:Int) throws -> [DiscussionItem] {
        let center = seconds / 5
        let bucket = try prepare("SELECT seq FROM moments WHERE bucket=? ORDER BY score DESC,seq LIMIT 12")
        defer { sqlite3_finalize(bucket) }
        var keys = Set<Int64>()
        for slot in max(0,center - 20)...(center + 21) {
            sqlite3_reset(bucket)
            sqlite3_bind_int64(bucket,1,Int64(slot))
            var status = sqlite3_step(bucket)
            while status == SQLITE_ROW {
                keys.insert(sqlite3_column_int64(bucket,0))
                status = sqlite3_step(bucket)
            }
            guard status == SQLITE_DONE else { throw Failure.database }
        }
        // Only integer row IDs from SQLite are interpolated here.
        let ids = keys.map { String($0) }.joined(separator:",")
        let query = try prepare("""
        SELECT body,seq FROM comments WHERE seq IN (
          SELECT seq FROM comments WHERE seq <= 24
          UNION SELECT seq FROM (SELECT seq FROM comments ORDER BY score DESC,seq LIMIT 24)
          UNION SELECT seq FROM comments WHERE seq IN (\(ids))
        ) ORDER BY seq
        """)
        defer { sqlite3_finalize(query) }
        return try read(query,limit:8 * 1024 * 1024)
    }
}
