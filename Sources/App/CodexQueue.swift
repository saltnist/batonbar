import AppKit
import SQLite3

/// Gửi một câu vào đúng phiên Codex bằng lệnh `codex queue` đi kèm ChatGPT. ChatGPT đang mở tự lấy câu đó ra chạy, phiên bận thì chờ hết lượt.
/// Lệnh này chưa có tài liệu chính thức, nên không tin mã thoát: chỉ coi là đã nhận khi thấy tên phiếu trong lịch sử của phiên đó.
/// Chỉ đọc dữ liệu của Codex, không ghi. Mọi hàm chạy ngoài luồng chính.
enum CodexQueue {
    /// Đường dẫn lệnh, hoặc nil nếu ChatGPT không chạy hoặc bản này không có lệnh.
    static var tool: String? {
        #if DEBUG
        if let fake = ProcessInfo.processInfo.environment["BATONBAR_CODEX"] { return fake }
        #endif
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Courier.bundle("Codex")).first?.bundleURL else { return nil }
        let path = app.path + "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// `key` là đoạn chữ chỉ có trong câu này (tên file phiếu), dùng để nhận ra nó.
    static func send(_ text: String, key: String, to thread: String) -> Direct.Start {
        guard Ticket.validFileName(key) else { return .failed("Tên file phiếu không hợp lệ") }
        guard let tool else { return .failed("ChatGPT chưa mở") }
        guard let log = query("state_5.sqlite", "SELECT rollout_path FROM threads WHERE id = ?1", [thread]),
              let size = (try? FileManager.default.attributesOfItem(atPath: log))?[.size] as? UInt64 else { return .failed("Không đọc được phiên Codex") }
        let receipt = Direct.Receipt(chat: thread, key: key, log: log, offset: size)
        guard let code = run(tool, ["queue", "--thread", thread, "--message", text]) else { return .failed("Không chạy được lệnh của Codex") }
        // Lệnh báo lỗi mà câu không nằm trong hàng đợi thì chắc chắn chưa gửi. Quá giờ thì không rõ, để bước kiểm tra kết luận.
        if code > 0, waiting(receipt) == false, !Direct.found(receipt) { return .failed("Codex không nhận câu gửi") }
        return .sent(receipt)
    }

    /// Mã thoát, -1 nếu quá 15 giây, nil nếu không chạy được. Không dùng `Process`, vì nó tách rời dấu tiếng Việt trong câu gửi.
    private static func run(_ tool: String, _ args: [String]) -> Int32? {
        var files: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?, pid = pid_t(0), status: Int32 = 0
        posix_spawn_file_actions_init(&files); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&files); posix_spawnattr_destroy(&attr) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        var argv: [UnsafeMutablePointer<CChar>?] = ([tool] + args).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&pid, tool, &files, &attr, &argv, environ) == 0 else { return nil }
        for _ in 0..<150 {
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid { return status & 0x7f == 0 ? (status >> 8) & 0xff : 1 }
            if r < 0, errno != EINTR { return -1 }
            usleep(100_000)
        }
        kill(pid, SIGTERM); waitpid(pid, &status, 0)
        return -1
    }

    static func check(_ r: Direct.Receipt) -> Direct.Status {
        Direct.found(r) ? .taken : waiting(r) == true ? .waiting : .gone
    }
    /// Câu còn nằm trong hàng đợi không. nil là không đọc được hàng đợi (bản ChatGPT mới có thể đổi chỗ lưu), nên không được chờ mãi.
    private static func waiting(_ r: Direct.Receipt) -> Bool? {
        query("queue_1.sqlite", "SELECT count(*) FROM queued_items WHERE thread_id = ?1 AND instr(payload_json, ?2) > 0", [r.chat, r.key]).map { $0 != "0" }
    }

    private static func query(_ file: String, _ sql: String, _ values: [String]) -> String? {
        var db: OpaquePointer?, q: OpaquePointer?
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        let uri = URL(fileURLWithPath: NSHomeDirectory() + "/.codex/" + file).absoluteString + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return nil }
        for (i, v) in values.enumerated() { sqlite3_bind_text(q, Int32(i + 1), v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard sqlite3_step(q) == SQLITE_ROW, let c = sqlite3_column_text(q, 0) else { return nil }
        return String(cString: c)
    }
}
