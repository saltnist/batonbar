import Foundation

/// Chế độ "cho", chỉ dùng cho Claude: hook `Stop` chạy nền (`asyncRewake`), nằm chờ sau mỗi lượt. Khi người dùng bấm "Gửi luôn" trong BatonBar,
/// nó in câu nhờ đọc phiếu ra stderr rồi thoát mã 2, và Claude Code đánh thức đúng phiên đó. Không hỏi vòng: chỉ thức khi có tin hoặc khi phiên đóng.

func waitForTicket(_ session: String, _ agent: pid_t) -> Never {
    // Chỉ phiên của app Claude. Phiên trong Terminal hay `claude -p` có thể phải đợi hook xong mới thoát.
    guard UUID(uuidString: session) != nil, agent > 0,
          let d = FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude/sessions/\(agent).json"),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          j["sessionId"] as? String == session, j["entrypoint"] as? String == "claude-desktop" else { exit(0) }
    let dir = NSHomeDirectory() + "/Library/Application Support/BatonBar/cho", path = dir + "/" + session
    umask(0o077); mkdir(dir, 0o700)

    var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { exit(0) }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    func call(_ f: (UnsafePointer<sockaddr>) -> Int32) -> Bool { withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0) == 0 } } }

    // Đổi chủ và dọn đường dẫn đều làm dưới khóa của thư mục, để bản cũ chạy chậm không xóa mất đường dẫn của bản mới.
    let key = open(dir, O_RDONLY | O_CLOEXEC)
    var tries = 0
    while flock(key, LOCK_EX | LOCK_NB) != 0 { tries += 1; guard key >= 0, tries < 300 else { exit(0) }; usleep(10_000) }

    // Bản chờ của lượt trước nhường chỗ, rồi đợi nó đóng hẳn.
    let old = socket(AF_UNIX, SOCK_STREAM, 0)
    if call({ connect(old, $0, size) }) {
        limit(old); _ = write(old, "thay\n", 5)
        var c: UInt8 = 0; _ = read(old, &c, 1)
    }
    close(old); unlink(path)

    let door = socket(AF_UNIX, SOCK_STREAM, 0)
    guard door >= 0, call({ bind(door, $0, size) }), listen(door, 4) == 0 else { exit(0) }
    func mark() -> ino_t { var s = stat(); return lstat(path, &s) == 0 ? s.st_ino : 0 }
    let mine = mark()
    flock(key, LOCK_UN)
    /// Chỉ xóa đường dẫn do chính mình tạo. Không lấy được khóa thì để lại: file sót không nối được, và bản sau sẽ thay.
    func leave(_ code: Int32) -> Never {
        if flock(key, LOCK_EX | LOCK_NB) == 0, mine != 0, mark() == mine { unlink(path) }
        exit(code)
    }

    signal(SIGTERM, SIG_IGN)   // nhận qua kqueue bên dưới
    let q = kqueue()
    var watch = [kevent(ident: UInt(door), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil),
                 kevent(ident: UInt(agent), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil),
                 kevent(ident: UInt(SIGTERM), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)]
    guard kevent(q, &watch, 3, nil, 0, nil) == 0 else { leave(0) }   // phiên đã đóng mất rồi
    while true {
        var e = kevent()
        let n = kevent(q, nil, 0, &e, 1, nil)
        if n < 0, errno == EINTR { continue }
        guard n > 0, e.filter == Int16(EVFILT_READ) else { leave(0) }
        let c = accept(door, nil, nil)
        guard c >= 0 else { continue }
        limit(c)
        var uid: uid_t = 0, gid: gid_t = 0
        var data = [UInt8](), chunk = [UInt8](repeating: 0, count: 4096)
        if getpeereid(c, &uid, &gid) == 0, uid == getuid() {
            while data.count < 4096, data.last != 10 {
                let n = read(c, &chunk, chunk.count)
                if n <= 0 { break }
                data += chunk[0..<n]
            }
        }
        // Thiếu dấu xuống dòng là câu bị cắt, hoặc BatonBar chỉ hỏi xem có ai chờ không.
        if data.last == 10 {
            let line = String(decoding: data.dropLast(), as: UTF8.self)
            if line == "thay" { exit(0) }
            if line.hasPrefix("gui ") {
                _ = write(c, "ok\n", 3)
                FileHandle.standardError.write(Data((line.dropFirst(4) + "\n").utf8))
                leave(2)
            }
        }
        close(c)
    }
}

/// Không để một kết nối treo giữ bản chờ lại.
private func limit(_ fd: Int32) {
    var t = timeval(tv_sec: 1, tv_usec: 0), on: Int32 = 1
    for o in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(fd, SOL_SOCKET, o, &t, socklen_t(MemoryLayout<timeval>.size)) }
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
}
