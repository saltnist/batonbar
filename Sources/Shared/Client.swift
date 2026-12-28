// Phần gửi tin tới app BatonBar, dùng chung cho batonbar-hook và batonbar-ctl.
import Foundation

func path(of pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
}

func parent(of pid: pid_t) -> pid_t {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
}

/// Các tiến trình cha, để app biết phiên này đang nằm trong ứng dụng nào.
func ancestorPids() -> [pid_t] {
    var list: [pid_t] = [], pid = getppid()
    while pid > 1 && list.count < 20 { list.append(pid); pid = parent(of: pid) }
    return list
}

/// Gửi một dòng JSON. Trả socket còn mở để đọc trả lời, hoặc nil nếu app không chạy.
func send(_ message: [String: Any]) -> Int32? {
    guard var line = try? JSONSerialization.data(withJSONObject: message) else { return nil }
    line.append(10)
    let socketPath = ProcessInfo.processInfo.environment["BATONBAR_SOCKET"]
        ?? NSHomeDirectory() + "/Library/Application Support/BatonBar/hook.sock"
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    guard socketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(socketPath.utf8)) }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { close(fd); return nil }
    var limit = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    let sent = line.withUnsafeBytes { raw -> Bool in
        var offset = 0
        while offset < raw.count {
            let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
    if !sent { close(fd); return nil }
    return fd
}
