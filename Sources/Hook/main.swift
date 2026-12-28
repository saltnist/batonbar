// Claude Code, Antigravity (tham số "antigravity") và Codex (tham số "codex") gọi chương trình này ở mỗi hook. Nó chuyển sự kiện cho app BatonBar
// qua Unix socket. Mọi lỗi đều thoát 0 và không in gì, để Claude chạy như bình thường.
import Foundation

signal(SIGPIPE, SIG_IGN)
/// Antigravity đòi JSON hợp lệ; {} nghĩa là không can thiệp, mọi kiểm tra quyền của nó giữ nguyên.
nonisolated(unsafe) var answer = CommandLine.arguments.dropFirst().first == "antigravity" ? "{}" : ""
func quit() -> Never { if !answer.isEmpty { print(answer); fflush(stdout) }; exit(0) }

let antigravity = CommandLine.arguments.dropFirst().first == "antigravity"
let codex = CommandLine.arguments.dropFirst().first == "codex"   // hook của Codex cùng dạng với Claude Code

let input = FileHandle.standardInput.readDataToEndOfFile()
guard var json = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else { quit() }
let prompt = json[antigravity ? "lastUserInput" : "prompt"] as? String ?? ""   // chỉ xem ngay tại đây có chữ "phiếu" hay không
if antigravity { json = fromAntigravity(json) ?? [:] }
if codex {
    // Agent con dùng chung mã phiên với phiên chính; nó xong chưa phải là cả việc đã xong.
    if json["agent_id"] is String { if json["hook_event_name"] as? String == "Stop" { quit() }; json["child"] = true }
    json["session_id"] = (json["session_id"] as? String).map { "cx:" + $0 }
}
guard
      let event = json["hook_event_name"] as? String,
      let session = json["session_id"] as? String else { quit() }

/// Đổi sự kiện Antigravity sang dạng của Claude Code. nil nghĩa là bỏ qua.
func fromAntigravity(_ j: [String: Any]) -> [String: Any]? {
    guard let event = j["hookEventName"] as? String, let id = j["conversationId"] as? String else { return nil }
    let root = (j["rootConversationId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
    var out: [String: Any] = ["session_id": "ag:" + root,
                              "cwd": (j["workspacePaths"] as? [String])?.first ?? j["cwd"] as? String ?? ""]
    out["tool_name"] = (j["toolCall"] as? [String: Any])?["name"]
    // Agent con có thư mục kết quả riêng, không được đè lên thư mục của phiên chính.
    if root == id { out["artifactDir"] = j["artifactDirectoryPath"] } else { out["child"] = true }
    switch event {
    case "PreInvocation":
        out["hook_event_name"] = "UserPromptSubmit"
        // Hook này chạy trước mỗi lần gọi model; chỉ lần số 0 của phiên chính mới là đầu lượt.
        if root == id, (j["invocationNum"] as? Int ?? 0) == 0 { out["turn"] = true }
    case "PreToolUse", "PostToolUse": out["hook_event_name"] = event
    case "Stop":
        if root != id { return nil }   // agent con xong chưa phải là cả việc đã xong
        let reason = j["terminationReason"] as? String ?? ""
        switch reason.uppercased() {
        case "ERROR":
            out["hook_event_name"] = "StopFailure"
            out["error"] = String((j["error"] as? String ?? "không rõ").prefix(200))
        case "MAX_TOKEN_BUDGET_EXCEEDED":
            out["hook_event_name"] = "StopFailure"; out["error"] = "chạm giới hạn token, thử /compact"
        case "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS":
            out["hook_event_name"] = "StopFailure"; out["error"] = "hết số lượt gọi cho phép"
        case "USER_CANCELED": out["hook_event_name"] = "Interrupt"
        default:
            out["hook_event_name"] = "Stop"
            if j["fullyIdle"] as? Bool == false { out["background"] = true }
            else if reason.uppercased() == "NO_TOOL_CALL" { out["normal"] = true }   // xong trọn vẹn: phiếu đang chờ mới được gửi
        }
    default: return nil
    }
    return out
}

let ancestors = ancestorPids()
let agentPid = ancestors.first {
    let name = (path(of: $0) as NSString).lastPathComponent
    return antigravity ? name.hasPrefix("language_server") : name == (codex ? "codex" : "claude")
} ?? 0

if CommandLine.arguments.dropFirst().first == "cho" { waitForTicket(session, agentPid) }

// Chỉ gửi những gì giao diện cần, không gửi nội dung prompt hay kết quả công cụ.
var message: [String: Any] = [
    "event": event, "session": session, "cwd": json["cwd"] as? String ?? "",
    "pids": ancestors.map(Int.init), "agentPid": Int(agentPid), "source": antigravity ? "Antigravity" : codex ? "Codex" : "Claude",
]
for key in ["tool_name", "notification_type", "error", "artifactDir", "background", "normal", "child"] { message[key] = json[key] }
let turn = event == "UserPromptSubmit" && (!antigravity || json["turn"] as? Bool == true)
/// Chỉ trích tên file `.md` khi câu là mẫu giao phiếu rõ ràng trỏ đúng thư mục `~/Claude/trao-doi/`. Không gửi đường dẫn hay nội dung prompt.
func extractSeenTickets(_ prompt: String) -> [String] {
    var homes = Set([NSHomeDirectory()])
    if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty { homes.insert(envHome) }
    for h in Array(homes) { homes.insert(URL(fileURLWithPath: h).resolvingSymlinksInPath().path) }
    let prefixes = homes.map { $0 + "/Claude/trao-doi/" } + ["~/Claude/trao-doi/"]
    let validHeads: Set<String> = {
        var set: Set<String> = []
        for v in ["xem phieu", "doc phieu"] {
            for base in [v, v + " nay"] {
                set.insert(base)
                for sender in ["claude", "codex", "antigravity"] { set.insert(base + " cua " + sender) }
            }
        }
        return set
    }()
    let lines = prompt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    var seen: [String] = []
    for rawLine in lines {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard let colon = line.firstIndex(of: ":") else { continue }
        let head = String(line[..<colon])
            .replacingOccurrences(of: "Đ", with: "d")
            .replacingOccurrences(of: "đ", with: "d")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard validHeads.contains(head) else { continue }
        let tail = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !tail.isEmpty else { continue }
        let candidate: String
        if tail.hasPrefix("\"") || tail.hasPrefix("'") {
            let q = tail.first!
            let inner = tail.dropFirst()
            guard let end = inner.firstIndex(of: q) else { continue }
            let rest = inner[inner.index(after: end)...]
            guard rest.allSatisfy({ $0.isWhitespace || [".", ",", ";", "!", "?"].contains($0) }) else { continue }
            candidate = String(inner[..<end])
        } else {
            // Không có ngoặc: bỏ dấu câu kết thúc câu ở cuối dòng, nhưng không cắt ngang khoảng trắng để tránh khớp một phần tên.
            var s = tail
            while let last = s.last, [".", ",", ";", "!", "?"].contains(last) { s.removeLast() }
            if s.contains(where: { $0.isWhitespace }) { continue }
            candidate = s
        }
        guard let matchedPrefix = prefixes.first(where: { candidate.hasPrefix($0) }) else { continue }
        let name = String(candidate.dropFirst(matchedPrefix.count))
        guard validTicketFileName(name), !seen.contains(name) else { continue }
        seen.append(name)
    }
    return seen
}
func validTicketFileName(_ name: String) -> Bool {
    guard name.hasSuffix(".md"), name.count > 3, name.utf8.count <= 200 else { return false }
    let scalars = name.unicodeScalars
    guard let first = scalars.first, first != ".", first != " ", first.properties.generalCategory != .nonspacingMark else { return false }
    return scalars.allSatisfy { s in
        if s == "." || s == "_" || s == "-" || s == " " { return true }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .decimalNumber:
            return true
        default:
            return false
        }
    }
}

// Nhận cả khi gõ "phieu" không dấu.
if turn {
    message["turn"] = true; message["sent"] = Date().timeIntervalSince1970
    message["mentions"] = prompt.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains("phieu")
    let seen = extractSeenTickets(prompt)
    if !seen.isEmpty { message["seenTickets"] = seen }
}
if event == "PermissionRequest" { message["tool_input"] = json["tool_input"] }
if event == "Stop" {
    let text = json["last_assistant_message"] as? String ?? ""
    message["summary"] = String(text.split(separator: "\n").first?.prefix(200) ?? "")
}
guard let fd = send(message) else { quit() }
if turn {
    // Chờ BatonBar lưu mốc xong mới thoát, vì AI chỉ bắt đầu làm sau đó. Tổng cộng tối đa 1 giây, không bao giờ giữ AI lại lâu hơn.
    let end = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
    var data = Data(), chunk = [UInt8](repeating: 0, count: 16384)
    while data.count < 200_000, data.last != 10 {
        let clock = DispatchTime.now().uptimeNanoseconds
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard clock < end, poll(&p, 1, Int32((end - clock) / 1_000_000) + 1) > 0 else { break }
        let n = read(fd, &chunk, chunk.count)
        if n <= 0 { break }
        data.append(contentsOf: chunk[0..<n])
    }
    close(fd)
    // Tin nhắn có nhắc tới phiếu thì BatonBar trả về quy ước viết phiếu. Thiếu đoạn cuối thì JSON hỏng và bị bỏ qua.
    if data.last == 10, let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["context"] as? String {
        let out: [String: Any] = antigravity ? ["injectSteps": [["systemMessage": ["systemMessage": text]]]]
            : ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": text]]
        if let d = try? JSONSerialization.data(withJSONObject: out) { answer = String(decoding: d, as: UTF8.self) }
    }
    quit()
}
guard event == "PermissionRequest" else { quit() }

// Chờ người dùng bấm. App tắt hoặc trả "pass" thì để Claude tự hỏi như thường.
var reply = [UInt8](repeating: 0, count: 16)
let n = read(fd, &reply, reply.count)
guard n > 0 else { quit() }
let decision: [String: Any]
switch String(decoding: reply[0..<n], as: UTF8.self) {
case "allow\n": decision = ["behavior": "allow"]
case "deny\n": decision = ["behavior": "deny", "message": "Người dùng đã từ chối thao tác này."]
default: quit()
}
let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
if let data = try? JSONSerialization.data(withJSONObject: output) { FileHandle.standardOutput.write(data) }
