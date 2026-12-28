// batonbar-ctl: báo tiến độ của lệnh terminal lên tai thỏ.
import Foundation

let help = """
batonbar-ctl - báo tiến độ lên tai thỏ

  batonbar-ctl run [-t tên] <lệnh...>             chạy lệnh, báo khi xong hoặc lỗi
  batonbar-ctl set [id] [-t tên] [-m chữ] [-p %]  tạo hoặc cập nhật một mục
  batonbar-ctl done [id] [-m chữ]                 đánh dấu đã xong
  batonbar-ctl fail [id] [-m chữ]                 đánh dấu lỗi
  batonbar-ctl notify <tiêu đề> [nội dung]        hiện một thông báo

Trong lệnh chạy bằng "run", có thể bỏ id: batonbar-ctl set -p 40
"""

signal(SIGPIPE, SIG_IGN)
func fail(_ text: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data(("batonbar-ctl: " + text + "\n").utf8))
    exit(code)
}

/// Chờ app xác nhận, để hai lệnh liên tiếp không bị xử lý sai thứ tự.
@discardableResult
func deliver(_ message: [String: Any]) -> Bool {
    guard let fd = send(message) else { return false }
    var limit = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    var reply = [UInt8](repeating: 0, count: 8)
    let ok = read(fd, &reply, reply.count) > 0
    close(fd)
    return ok
}

func deliverOrWarn(_ message: [String: Any]) -> Never {
    // Chỉ cảnh báo, để script dùng "set -e" không hỏng vì tai thỏ đang tắt.
    if !deliver(message) { fail("app BatonBar chưa chạy, bỏ qua", 0) }
    exit(0)
}

nonisolated(unsafe) var child: pid_t = 0   // toàn cục để bộ xử lý tín hiệu dùng được
var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, !["-h", "--help", "help"].contains(command) else { print(help); exit(0) }
args.removeFirst()

/// Đọc các cờ ở đầu (run) hoặc ở bất cứ đâu (set/done/fail).
func parse(_ allowed: [String: String], stopAtFirstWord: Bool) -> (options: [String: String], words: [String]) {
    var options: [String: String] = [:], words: [String] = [], i = 0
    while i < args.count {
        let a = args[i]
        if a == "--" { words += args[(i + 1)...]; break }
        if let key = allowed[a] {
            guard i + 1 < args.count else { fail("thiếu giá trị sau \(a)", 64) }
            options[key] = args[i + 1]; i += 2; continue
        }
        if a.hasPrefix("-") && a.count > 1 { fail("không hiểu \(a). Xem: batonbar-ctl help", 64) }
        if stopAtFirstWord { words += args[i...]; break }
        words.append(a); i += 1
    }
    return (options, words)
}

let environment = ProcessInfo.processInfo.environment
let pids = ancestorPids().map(Int.init)

switch command {
case "notify":
    let (_, words) = parse([:], stopAtFirstWord: false)
    guard let title = words.first else { fail("cần có tiêu đề", 64) }
    deliverOrWarn(["event": "Notify", "title": title, "text": words.dropFirst().joined(separator: " ")])

case "set", "done", "fail":
    var flags = ["-m": "text", "--text": "text"]
    if command == "set" { flags.merge(["-t": "title", "--title": "title", "-p": "percent", "--percent": "percent"]) { $1 } }
    let (options, words) = parse(flags, stopAtFirstWord: false)
    guard words.count <= 1 else { fail("chỉ nhận một id; chữ có dấu cách hãy đặt trong ngoặc kép", 64) }
    guard let id = words.first ?? environment["NOTCH_ID"] else { fail("cần có id", 64) }
    var message: [String: Any] = ["event": "Activity", "id": id, "pids": pids,
                                  "state": ["set": "running", "done": "done", "fail": "failed"][command]!]
    for key in ["title", "text"] { message[key] = options[key] }
    if let p = options["percent"] {
        guard let v = Double(p.replacingOccurrences(of: "%", with: "")), v.isFinite else { fail("phần trăm không hợp lệ: \(p)", 64) }
        message["percent"] = Int(min(max(v, 0), 100))
    }
    deliverOrWarn(message)

case "run":
    let (options, words) = parse(["-t": "title", "--title": "title"], stopAtFirstWord: true)
    guard let program = words.first else { fail("cần có lệnh để chạy", 64) }
    let id = "run-\(getpid())"
    // Tên mặc định chỉ lấy 3 từ đầu, vì tham số phía sau có thể chứa mật khẩu hay token.
    let title = options["title"] ?? ([(program as NSString).lastPathComponent] + words.dropFirst().prefix(2)).joined(separator: " ")
    func report(_ state: String, _ extra: [String: Any] = [:]) {
        deliver(["event": "Activity", "id": id, "title": title, "state": state, "pids": pids, "ownerPid": Int(getpid())]
            .merging(extra) { $1 })
    }

    // Ctrl-C đến thẳng lệnh con; batonbar-ctl ở lại để báo kết quả.
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for s in [SIGINT, SIGQUIT, SIGPIPE] { sigaddset(&defaults, s) }
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))
    signal(SIGINT, SIG_IGN)
    signal(SIGQUIT, SIG_IGN)
    setenv("NOTCH_ID", id, 1)

    report("running")
    var argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
    let error = posix_spawnp(&child, program, nil, &attr, &argv, environ)
    if error != 0 {
        report("failed", ["text": "Không chạy được lệnh"])
        fail("\(program): \(String(cString: strerror(error)))", error == ENOENT ? 127 : 126)
    }
    for s in [SIGTERM, SIGHUP] { signal(s) { kill(child, $0) } }

    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0 && errno == EINTR {}
    let killedBy = status & 0x7f
    let code = killedBy == 0 ? (status >> 8) & 0xff : 128 + killedBy
    if code == 0 { report("done") }
    else if code == 128 + SIGINT { report("failed", ["text": "Đã dừng", "quiet": true]) }
    else { report("failed", ["text": killedBy == 0 ? "Lỗi, mã thoát \(code)" : "Bị tắt bởi tín hiệu \(killedBy)"]) }
    exit(code)

default:
    fail("không có lệnh \"\(command)\". Xem: batonbar-ctl help", 64)
}
