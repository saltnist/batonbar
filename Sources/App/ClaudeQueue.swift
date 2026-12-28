import Foundation

/// Gửi một phiếu vào phiên Claude đang rảnh. Sau mỗi lượt, hook `Stop` chạy nền để lại một tiến trình chờ của phiên đó (xem `Sources/Hook/Wait.swift`);
/// BatonBar đưa cho nó một câu, nó thoát mã 2 và Claude Code đánh thức phiên. Phiên chưa xong lượt nào từ lúc nối thì chưa có ai chờ, khi đó chỉ dán được.
enum ClaudeQueue {
    private static func door(_ chat: String) -> Int32? {
        let path = Paths.support + "/cho/" + chat
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(fd); return nil }
        return fd
    }
    /// Có tiến trình đang chờ. Hỏi bằng cách nối thử, vì file có thể còn sót sau khi nó bị tắt.
    static func ready(_ chat: String) -> Bool {
        guard let fd = door(chat) else { return false }
        close(fd); return true
    }

    /// Phiên đang mở có mã này, theo sổ của Claude Code.
    static func live(_ chat: String) -> (pid: Int, idle: Bool)? {
        let dir = NSHomeDirectory() + "/.claude/sessions/"
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            guard let d = FileManager.default.contents(atPath: dir + f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  j["sessionId"] as? String == chat, let pid = j["pid"] as? Int, kill(pid_t(pid), 0) == 0 else { continue }
            return (pid, j["status"] as? String == "idle")
        }
        return nil
    }
    private static func log(_ chat: String) -> String? {
        let root = NSHomeDirectory() + "/.claude/projects/"
        return ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).map { root + $0 + "/\(chat).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
    }

    static func send(_ text: String, key: String, to chat: String) -> Direct.Start {
        guard Ticket.validFileName(key), !text.contains(where: \.isNewline), text.utf8.count < 4000 else { return .failed("Tên file phiếu không hợp lệ") }
        guard let log = log(chat), let size = (try? FileManager.default.attributesOfItem(atPath: log))?[.size] as? UInt64,
              let now = live(chat) else { return .failed("Không đọc được phiên Claude") }
        guard now.idle else { return .busy }
        guard let fd = door(chat) else { return .failed("Phiên này chưa sẵn sàng nhận, hãy dùng nút Dán") }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        // Đây là tin của hook chứ không phải của người dùng, nên nói rõ ai đã bấm.
        let line = Array("gui Người dùng vừa bấm “Gửi luôn” trong BatonBar để chuyển phiếu cho phiên này. \(text)\n".utf8)
        guard write(fd, line, line.count) == line.count else { return .failed("Không gửi được tới phiên Claude") }
        return .sent(Direct.Receipt(chat: chat, key: key, log: log, offset: size))
    }
}
