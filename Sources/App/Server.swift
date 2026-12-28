import Foundation

/// Một kết nối từ hook. Với yêu cầu duyệt quyền, kết nối được giữ mở tới khi có quyết định.
final class Connection: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var open = true
    init(fd: Int32) { self.fd = fd }

    /// Trả false nếu Claude đã thôi chờ (đã trả lời ở nơi khác hoặc phiên bị dừng).
    @discardableResult
    func reply(_ word: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard open else { return false }
        let bytes = Array((word + "\n").utf8)
        var limit = timeval(tv_sec: 1, tv_usec: 0), sent = 0
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            sent += n
        }
        let ok = sent == bytes.count
        shutdown(fd, SHUT_RDWR)
        return ok
    }

    func readLine() -> Data? {
        var limit = timeval(tv_sec: 5, tv_usec: 0)   // chỉ giới hạn lúc nhận tin, không giới hạn lúc chờ bạn duyệt
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        defer { limit.tv_sec = 0; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)) }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        while data.count < 8_000_000 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            if let end = chunk[0..<n].firstIndex(of: 10) { return data + chunk[0..<end] }
            data.append(contentsOf: chunk[0..<n])
        }
        return nil
    }

    func waitForClose() { var b: UInt8 = 0; while read(fd, &b, 1) > 0 {} }
    func close() { lock.lock(); open = false; Darwin.close(fd); lock.unlock() }
}

enum Server {
    /// Trả false nếu đã có một bản BatonBar khác đang chạy.
    static func start(path: String, onMessage: @escaping @Sendable ([String: Any], Connection) -> Void,
                      onClose: @escaping @Sendable (Connection) -> Void) -> Bool {
        signal(SIGPIPE, SIG_IGN)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        func with(_ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    call($0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        let running = with { connect(probe, $0, $1) } == 0
        Darwin.close(probe)
        if running { return false }

        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, with({ bind(fd, $0, $1) }) == 0 else { return false }
        chmod(path, 0o600)
        guard listen(fd, 64) == 0 else { return false }
        let slots = DispatchSemaphore(value: 128)   // quá nhiều kết nối thì từ chối; hook sẽ để Claude hỏi như thường
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { usleep(100_000); continue }
                guard slots.wait(timeout: .now()) == .success else { Darwin.close(client); continue }
                Thread.detachNewThread {
                    defer { slots.signal() }
                    let conn = Connection(fd: client)
                    if let data = conn.readLine(),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        onMessage(json, conn)
                        conn.waitForClose()
                    }
                    conn.close()
                    onClose(conn)
                }
            }
        }
        return true
    }
}
