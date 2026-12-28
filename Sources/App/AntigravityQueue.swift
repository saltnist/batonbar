import AppKit
import SQLite3

/// Gửi một phiếu vào đúng phiên Antigravity qua sidecar "BatonBar: gửi phiếu" (thư mục `sidecar/`), do Antigravity chạy và người dùng tự bật.
/// BatonBar chỉ ghi mã phiên và tên phiếu vào ống `hop-thu`; sidecar tự kiểm tra phiếu rồi mới gửi.
/// Phiên đang bận thì tin sẽ chen giữa các bước của việc đang làm, nên chỉ gửi khi phiên rảnh.
enum AntigravityQueue {
    private static var root: String { NSHomeDirectory() + "/.gemini/antigravity/" }

    /// Antigravity sập thì sidecar có thể còn sót và vẫn giữ ống, nên phải xem cả app.
    static var running: Bool {
        #if DEBUG
        if let v = ProcessInfo.processInfo.environment["BATONBAR_ANTIGRAVITY"] { return FileManager.default.fileExists(atPath: v) }
        #endif
        return !NSRunningApplication.runningApplications(withBundleIdentifier: Courier.bundle("Antigravity")).isEmpty
    }

    /// Mở ống để ghi. Không có ai đọc (sidecar chưa bật, Antigravity đã tắt) thì macOS từ chối ngay.
    private static func pipe() -> Int32? {
        let path = root + "sidecar_data/batonbar-gui-phieu/data/hop-thu"
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFIFO, s.st_uid == getuid() else { return nil }
        let fd = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        return fd < 0 ? nil : fd
    }
    static var ready: Bool {
        guard running else { return false }
        guard let fd = pipe() else { return false }
        close(fd)
        return true
    }

    static func send(file: String, to chat: String) -> Direct.Start {
        guard file.hasSuffix(".md"), !file.contains("/"), !file.contains(where: \.isNewline), file == file.trimmingCharacters(in: .whitespaces) else { return .failed("Tên file phiếu không hợp lệ, hãy dùng nút Dán") }
        let log = log(chat)
        guard let size = logSize(chat), let idle = idle(chat) else { return .failed("Không đọc được phiên Antigravity") }
        guard idle else { return .busy }
        guard running else { return .failed("Antigravity chưa mở") }
        guard let fd = pipe() else { return .failed("Sidecar trong Antigravity chưa bật") }
        defer { close(fd) }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        let said = report(from: 0).end
        let line = Array("\(chat) \(file)\n".utf8)
        guard line.count <= 512, write(fd, line, line.count) == line.count else { return .failed("Không gửi được tới sidecar") }   // tới 512 byte thì ghi trọn hoặc không ghi gì
        return .sent(Direct.Receipt(chat: chat, key: file, log: log, offset: size, said: said))
    }

    /// Thấy trong lịch sử phiên là đã nhận. Chưa thấy thì xem sidecar có từ chối hay báo lỗi không, để khỏi chờ vô ích.
    static func check(_ r: Direct.Receipt) -> Direct.Status {
        if Direct.found(r) { return .taken }
        for line in report(from: r.said).lines {
            let p = line.components(separatedBy: "\t")
            guard p.count == 3, p[0] == r.key else { continue }
            if p[2].hasPrefix("từ chối: ") { return .refused("Sidecar từ chối: " + p[2].dropFirst(9)) }
            if p[2] != "đã gửi" { return .unclear }
        }
        return .gone
    }
    private static func report(from: UInt64) -> (lines: [String], end: UInt64) {
        guard let f = FileHandle(forReadingAtPath: root + "sidecar_data/batonbar-gui-phieu/data/ket-qua.txt") else { return ([], 0) }
        defer { try? f.close() }
        guard let end = try? f.seekToEnd() else { return ([], 0) }
        guard from < end, (try? f.seek(toOffset: from)) != nil, let d = try? f.readToEnd() else { return ([], end) }
        return (String(decoding: d, as: UTF8.self).components(separatedBy: "\n"), end)
    }

    /// Lúc Antigravity không dùng cơ sở dữ liệu thì không có file `-wal`, và chế độ chỉ đọc thường không mở được. Khi đó file chính đã đủ mới, nên đọc thẳng.
    static func idle(_ id: String) -> Bool? { status(id).map { $0 == "CASCADE_RUN_STATUS_IDLE" } }

    private static func log(_ chat: String) -> String { root + "brain/\(chat)/.system_generated/logs/transcript.jsonl" }
    static func logSize(_ chat: String) -> UInt64? { (try? FileManager.default.attributesOfItem(atPath: log(chat)))?[.size] as? UInt64 }
    /// Người dùng có gửi câu mới từ vị trí đó không. Xem nhật ký vì cơ sở dữ liệu chỉ ghi câu của người dùng khi lượt đã xong, muộn hơn cả tín hiệu xong.
    static func spoke(_ chat: String, since: UInt64) -> Bool {
        Direct.found(Direct.Receipt(chat: chat, key: "\"type\":\"USER_INPUT\"", log: log(chat), offset: since))
    }
    private static func status(_ id: String) -> String? {
        let path = root + "conversation_summaries.db"
        if let s = status(id, path, "?mode=ro") { return s }
        return FileManager.default.fileExists(atPath: path + "-wal") ? nil : status(id, path, "?immutable=1")
    }
    private static func status(_ id: String, _ path: String, _ mode: String) -> String? {
        var db: OpaquePointer?, q: OpaquePointer?
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        let uri = URL(fileURLWithPath: path).absoluteString + mode
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        guard sqlite3_prepare_v2(db, "SELECT CASE WHEN not_fully_idle THEN 'busy' ELSE status END FROM conversation_summaries WHERE conversation_id = ?1 AND killed = 0 AND NOT EXISTS (SELECT 1 FROM conversations_fts WHERE conversation_id = ?1 AND archived != 0)", -1, &q, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(q, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(q) == SQLITE_ROW, let c = sqlite3_column_text(q, 0) else { return nil }
        return String(cString: c)
    }
}
