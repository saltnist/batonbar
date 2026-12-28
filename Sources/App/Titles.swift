import Foundation
import SQLite3

/// Tên cuộc trò chuyện như hiện trong Claude, Antigravity và Codex. Chỉ đọc tên, không đọc nội dung.
/// Đây là dữ liệu nội bộ của hai app nên có thể đổi cách lưu; không đọc được thì dùng tên thư mục.
enum Titles {
    static func find(session: String, agentPid: Int) -> String? {
        let raw = session.hasPrefix("ag:") ? antigravity(String(session.dropFirst(3))) : session.hasPrefix("cx:") ? codex(String(session.dropFirst(3))) : claude(session, agentPid)
        let title = raw?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? nil : String(title.prefix(120))
    }

    private static func claude(_ session: String, _ pid: Int) -> String? {
        guard pid > 0, let d = FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude/sessions/\(pid).json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], j["sessionId"] as? String == session else { return nil }
        return j["name"] as? String
    }

    /// File này ghi nối thêm, dòng cuối cùng của phiên là tên mới nhất.
    private static func codex(_ id: String) -> String? {
        guard let d = FileManager.default.contents(atPath: NSHomeDirectory() + "/.codex/session_index.jsonl") else { return nil }
        for line in d.split(separator: 10).reversed() {
            if let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], j["id"] as? String == id { return j["thread_name"] as? String }
        }
        return nil
    }

    private static func antigravity(_ id: String) -> String? {
        for folder in ["antigravity", "antigravity-ide"] {
            let path = NSHomeDirectory() + "/.gemini/\(folder)/conversation_summaries.db"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let uri = URL(fileURLWithPath: path).absoluteString
            // Khi Antigravity đóng, chế độ chỉ đọc thường không mở được file kiểu WAL, nên thử thêm "immutable".
            for mode in ["?mode=ro", "?immutable=1"] {
                if let t = title(uri + mode, id) { return t }
            }
        }
        return nil
    }

    private static func title(_ uri: String, _ id: String) -> String? {
        var db: OpaquePointer?, q: OpaquePointer?
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 20)
        guard sqlite3_prepare_v2(db, "SELECT title FROM conversation_summaries WHERE conversation_id = ?", -1, &q, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(q, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(q) == SQLITE_ROW, let t = sqlite3_column_text(q, 0) else { return nil }
        return String(cString: t)
    }
}
