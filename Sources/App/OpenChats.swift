import Foundation
import SQLite3

/// Ô chat nào đang mở trong mỗi app, và ai duyệt quyền ở từng phiên Codex.
/// Chỉ đọc mã phiên và giờ xem mà chính các app đó ghi ra, không đọc nội dung. Đây là dữ liệu nội bộ nên có thể đổi cách lưu:
/// không đọc được thì để trống, BatonBar dùng phiên có tin gần nhất của app đó.
struct OpenChats: Equatable, Sendable {
    var current: [String: String] = [:]     // nguồn → mã phiên
    var codexReviewer: [String: String] = [:]   // mã phiên → "user", "auto_review"…
}

/// Chỉ đọc lại file vừa đổi, nên mỗi giây chủ yếu là xem giờ sửa file. Luôn chạy ngoài luồng chính, mỗi lúc một lần.
final class OpenChatReader: @unchecked Sendable {
    private let lock = NSLock(), home = NSHomeDirectory()
    private var seen: [String: (stamp: Double, id: String, viewed: Double)] = [:]
    private var lists: [String: (stamp: Double, paths: [String])] = [:]
    private var codexStamp = "", codex: (String?, [String: String]) = (nil, [:])

    func read(_ sources: Set<String>) -> OpenChats {
        lock.lock(); defer { lock.unlock() }
        var out = OpenChats()
        if sources.contains("Claude") { out.current["Claude"] = newest(claudeFiles(), claude) }
        if sources.contains("Antigravity") {
            out.current["Antigravity"] = newest(files(home + "/.gemini/antigravity/annotations", ".pbtxt"), antigravity).map { "ag:" + $0 }
        }
        if sources.contains("Codex") {
            readCodex()
            out.current["Codex"] = codex.0.map { "cx:" + $0 }
            for (k, v) in codex.1 { out.codexReviewer["cx:" + k] = v }
        }
        return out
    }

    /// Thêm hay bớt file thì giờ sửa của thư mục đổi, nên chỉ liệt kê lại lúc đó.
    private func files(_ dir: String, _ suffix: String) -> [String] {
        let t = stamp(dir)
        if let l = lists[dir], l.stamp == t { return l.paths }
        let paths = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(suffix) }.map { dir + "/" + $0 }
        lists[dir] = (t, paths)
        return paths
    }
    private func claudeFiles() -> [String] {
        let root = home + "/Library/Application Support/Claude/claude-code-sessions"
        return files(root, "").flatMap { files($0, "") }.flatMap { files($0, ".json") }
    }
    private func stamp(_ path: String) -> Double {
        var s = stat()
        return stat(path, &s) == 0 ? Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9 : 0
    }

    /// Phiên có giờ xem mới nhất.
    private func newest(_ paths: [String], _ parse: (String, Data) -> (String, Double)?) -> String? {
        var best: (String, Double)?
        for p in paths {
            let t = stamp(p)
            if seen[p]?.stamp != t {
                // Đọc trúng lúc đang ghi dở thì giữ giá trị cũ và lần sau đọc lại.
                if let d = FileManager.default.contents(atPath: p), let (id, viewed) = parse(p, d) { seen[p] = (t, id, viewed) }
            }
            if let s = seen[p], s.viewed > best?.1 ?? 0 { best = (s.id, s.viewed) }
        }
        return best?.0
    }

    private func claude(_ path: String, _ d: Data) -> (String, Double)? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        // Ô hỏi nhanh nằm cạnh cuộc trò chuyện chính, nên không tính là đã chuyển phiên.
        let skip = j["isArchived"] as? Bool == true || j["btwLoweredFrom"] != nil
        return (j["cliSessionId"] as? String ?? "", skip ? 0 : (j["lastFocusedAt"] as? NSNumber)?.doubleValue ?? 0)
    }

    private func antigravity(_ path: String, _ d: Data) -> (String, Double)? {
        let text = String(decoding: d, as: UTF8.self), id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let r = text.range(of: #"last_user_view_time:\s*\{\s*seconds:\s*\d+(\s+nanos:\s*\d+)?"#, options: .regularExpression) else { return (id, 0) }
        let n = text[r].split { !$0.isNumber }.compactMap { Double($0) }
        return (id, n[0] + (n.count > 1 ? n[1] / 1e9 : 0))
    }

    private func readCodex() {
        let path = home + "/.codex/.codex-global-state.sqlite"
        let now = "\(stamp(path)) \(stamp(path + "-wal"))"
        guard now != codexStamp, FileManager.default.fileExists(atPath: path) else { return }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(URL(fileURLWithPath: path).absoluteString + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 20)
        func value(_ scope: String, _ key: String) -> Any? {
            var q: OpaquePointer?
            defer { sqlite3_finalize(q) }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_prepare_v2(db, "SELECT value FROM settings WHERE scope = ? AND key = ?", -1, &q, nil) == SQLITE_OK else { return nil }
            sqlite3_bind_text(q, 1, scope, -1, copy); sqlite3_bind_text(q, 2, key, -1, copy)
            guard sqlite3_step(q) == SQLITE_ROW, let c = sqlite3_column_text(q, 0) else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(String(cString: c).utf8), options: .fragmentsAllowed)
        }
        // Mỗi tài khoản ChatGPT có một nhóm cài đặt riêng.
        guard let owner = value("global", "electron-renderer-content-owner") as? String else { return }
        let scope = "electron-owner-atoms:" + owner
        // Ở trang chủ hay trang cài đặt thì không có phiên nào đang mở, khác với không đọc được.
        // ChatGPT ghi lúc thì {"route": …}, lúc thì chỉ một chuỗi.
        let last = value(scope, "desktop-last-route-v1")
        guard let route = last as? String ?? (last as? [String: Any])?["route"] as? String else { return }
        let id = route.hasPrefix("/local/") ? String(route.dropFirst(7).prefix { $0 != "/" && $0 != "?" }) : ""
        let rights = value(scope, "heartbeat-thread-permissions-by-id") as? [String: Any] ?? [:]
        codex = (id, rights.compactMapValues { ($0 as? [String: Any])?["approvalsReviewer"] as? String })
        codexStamp = now
    }
}
