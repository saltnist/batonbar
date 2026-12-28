import AppKit

/// "Gửi luôn": gửi phiếu thẳng vào phiên đang mở của Codex, Antigravity hoặc Claude.
enum Direct {
    static let apps = ["Codex", "Antigravity", "Claude"]
    /// `key` là tên file phiếu; thấy nó trong lịch sử phiên (sau vị trí `offset`) thì phiên đó đã nhận.
    struct Receipt: Sendable { let chat: String, key: String, log: String, offset: UInt64; var said: UInt64 = 0 }   // `said`: vị trí cuối sổ kết quả của sidecar lúc gửi
    /// `busy`: phiên đang làm việc và tin sẽ chen ngang, nên chưa gửi.
    enum Start { case sent(Receipt), failed(String), busy }
    /// `refused` là chắc chắn chưa gửi nên được bấm lại; `unclear` là đã gọi lệnh gửi nhưng nó báo lỗi.
    enum Status { case waiting, taken, gone, unclear, refused(String) }

    static func ready(_ chat: DirectChat) -> Bool {
        switch chat.app { case "Codex": CodexQueue.tool != nil; case "Claude": ClaudeQueue.ready(chat.id); default: AntigravityQueue.ready }
    }
    static func idle(_ chat: DirectChat) -> Bool { chat.app == "Claude" ? ClaudeQueue.live(chat.id)?.idle == true : AntigravityQueue.idle(chat.id) == true }
    static func running(_ app: String) -> Bool { app == "Antigravity" ? AntigravityQueue.running : !NSRunningApplication.runningApplications(withBundleIdentifier: Courier.bundle(app)).isEmpty }
    static func send(_ text: String, file: String, to chat: DirectChat) -> Start {
        switch chat.app {
        case "Codex": CodexQueue.send(text, key: file, to: chat.id)
        case "Claude": ClaudeQueue.send(text, key: file, to: chat.id)
        default: AntigravityQueue.send(file: file, to: chat.id)
        }
    }
    static func check(_ r: Receipt, _ app: String) -> Status { app == "Codex" ? CodexQueue.check(r) : app == "Claude" ? (found(r) ? .taken : .gone) : AntigravityQueue.check(r) }

    static func found(_ r: Receipt) -> Bool {
        guard let f = FileHandle(forReadingAtPath: r.log) else { return false }
        defer { try? f.close() }
        guard (try? f.seek(toOffset: r.offset)) != nil, let d = try? f.readToEnd() else { return false }
        return d.range(of: Data(r.key.utf8)) != nil
    }
}

/// Phiên sẽ nhận phiếu, để người dùng thấy phiếu đi đâu trước khi bấm.
struct DirectChat: Equatable, Sendable {
    let app: String, id: String, name: String
    let fixed: Bool   // ô chat của dự án: gửi vào đó dù người dùng đang mở ô khác
    private static func prefix(_ app: String) -> String { ["Codex": "cx:", "Claude": ""][app] ?? "ag:" }
    var session: String { Self.prefix(app) + id }   // mã phiên như trong `Model.sessions`
    init?(_ app: String, _ current: String?, fallback: String = "phiên đang mở", fixed: Bool = false) {
        let prefix = Self.prefix(app)
        guard let current, current.hasPrefix(prefix), UUID(uuidString: String(current.dropFirst(prefix.count))) != nil else { return nil }
        self.app = app; self.fixed = fixed; id = String(current.dropFirst(prefix.count))
        name = Titles.find(session: current, agentPid: app == "Claude" ? ClaudeQueue.live(current)?.pid ?? 0 : 0) ?? fallback
    }
}

extension Model {
    /// Một lần bấm gửi đúng một phiếu. Ghi sổ trước khi gửi, nên dù BatonBar tắt giữa chừng cũng không gửi lần hai.
    func sendNow(_ t: Ticket) {
        guard let chat = tickets.chats[t.id] else { return }
        // Hai phiếu sát nhau vào một ô: phiên chưa kịp báo bận, nên phiếu sau sẽ chen ngang hoặc bị mất. Codex tự xếp hàng.
        guard !tickets.receiving.contains(chat.session) else { notSent("Ô này đang nhận phiếu khác, chờ vài giây rồi bấm lại"); return }
        guard tickets.begin(t) else { return }
        deliver(t, to: chat, waited: false)
    }
    /// `waited`: phiếu đã chờ phiên này xong. Khi đó phiên có thể đang ở nền, và nếu lại bận thì trả phiếu về chứ không chờ tiếp.
    func deliver(_ t: Ticket, to chat: DirectChat, waited: Bool) {
        let file = (t.path as NSString).lastPathComponent
        guard Ticket.validFileName(file) else {
            tickets.end(t, sent: false)
            notSent("Tên file phiếu không hợp lệ")
            return
        }
        toast = nil   // thông báo phiếu mới còn hiện thì sẽ che các lời báo sau
        show(Toast(symbol: "paperplane.fill", good: true, title: "Đang gửi cho \(chat.app)", text: chat.name))
        let text = "Xem phiếu này của \(t.from): \"\(t.path)\""
        if chat.app != "Codex" { tickets.receiving.insert(chat.session) }
        Task.detached(priority: .userInitiated) { [reader] in
            defer { Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))   // thêm một nhịp cho phiên kịp báo bận
                self.tickets.receiving.remove(chat.session)
            } }
            // Người dùng có thể vừa đổi ô chat; chỉ gửi vào đúng phiên có tên đã hiện trên nút.
            let now = chat.fixed ? chat : DirectChat(chat.app, reader.read([chat.app]).current[chat.app])
            let start = waited || now?.id == chat.id ? Direct.send(text, file: file, to: chat)
                : .failed(now == nil ? "Không thấy ô chat nào đang mở trong \(chat.app)" : "Ô chat \(chat.app) vừa đổi, xem lại tên phiên rồi bấm lại")
            if case .busy = start {
                await MainActor.run { self.tickets.end(t, sent: false); waited ? self.notSent("\(chat.app) vừa bận lại, bấm gửi lại khi xong") : self.hold(t, for: chat) }
                return
            }
            if case let .failed(why) = start {
                await MainActor.run {
                    if !chat.fixed { self.tickets.chats[t.id] = now }
                    self.tickets.end(t, sent: false)
                    self.notSent(why)
                }
                return
            }
            guard case let .sent(receipt) = start else { return }
            var gone = 0
            while gone < 10 {   // Codex bận có thể để câu chờ rất lâu, nên chỉ đếm khi nó đã rời hàng đợi
                try? await Task.sleep(for: .seconds(1))
                switch Direct.check(receipt, chat.app) {
                case .waiting: gone = 0
                case .gone: gone += 1
                case .unclear: gone = 10
                case let .refused(why):
                    await MainActor.run {
                        self.tickets.end(t, sent: false)
                        self.notSent(why)
                    }
                    return
                case .taken:
                    await MainActor.run {
                        self.tickets.end(t, sent: true)
                        self.show(Toast(symbol: "checkmark.circle.fill", good: true, title: "\(chat.app) đã nhận phiếu", text: chat.name))
                    }
                    return
                }
            }
            await MainActor.run {
                self.tickets.lost(t)
                self.show(Toast(symbol: "exclamationmark.triangle.fill", good: false, title: "Chưa rõ \(chat.app) đã nhận chưa", text: "Xem trong \(chat.app) trước khi dán lại"))
            }
        }
    }
}
