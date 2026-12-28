import AppKit

enum SessionState { case running, waiting, done, failed }

struct Session: Identifiable {
    let id: String
    var name = "", detail = "", source = "", folder = ""
    var hosted = true    // chạy trong app của chính AI đó; false là chạy trong Terminal, luôn coi như đang mở
    var titled = false   // name là tên cuộc trò chuyện, không phải tên thư mục
    var state = SessionState.running
    var changed = Date()
    var agentPid = 0
    var pids: [Int] = []
    var artifactDir = ""    // thư mục kết quả của Antigravity
    var artifact: URL?      // file kết quả mới nhất trong đó
    var background: Date?   // đã trả lời nhưng còn tác vụ nền; là lúc có tin gần nhất
}

struct Approval: Identifiable {
    let id = UUID()
    let session: String, source: String, name: String, tool: String, body: String
    let truncated: Bool
    let connection: Connection
}

/// Một việc có tiến độ: do batonbar-ctl gửi lên hoặc do app tự chạy.
struct Activity: Identifiable {
    let id: String
    var title = "", text = ""
    var percent: Int?
    var state = SessionState.running
    let started = Date()
    var changed = Date()
    var ownerPid = 0
    var pids: [Int] = []
    // Chỉ dùng cho việc do chính app chạy (chép, nén, tải).
    var symbol = "terminal.fill"
    var cancel: CancelFlag?
    var cancelLabel = "Hủy"
    var queued = false
    var reveal: [URL] = []
}

struct Render { var name: String; var percent: Int; var etaMs: Int? }
struct Toast: Equatable { var symbol: String; var good: Bool; var title: String; var text: String; var tab: Tab?; var ticket: Ticket? }

@MainActor
final class Model: ObservableObject {
    @Published var sessions: [Session] = []
    @Published private var chats = OpenChats()
    let reader = OpenChatReader()
    private var reading = false, fresh: [String: Int] = [:]
    @Published var approvals: [Approval] = []
    @Published var activities: [Activity] = []
    @Published var tray: [TrayItem] = []
    @Published var pathsCopied = false
    @Published var atLogin = false
    static var backgroundLimit: TimeInterval = 600
    @Published var disks: [DiskWarning] = []
    @Published var tab = Tab.windows
    @Published var editing = false   // con trỏ đang ở ô ghi chú
    let notes = Notes(), clipboard = Clipboard(), switcher = Switcher(), hud = LevelHUD(), awake = Awake(), xdr = Xdr(), rewind = Rewind(), tickets = Tickets(), projects = Projects()
    var openingProject = false, projectWindow: ProjectWindow?   // cửa sổ ghép đang mở
    @Published var menu = false   // menu của nút bánh răng
    var closePanels: () -> Void = {}
    private var ticks = 0
    @Published var choosing: URL?   // link đang chọn định dạng tải
    @Published var picking: Pick?   // đang chọn thư mục đích
    @Published var armed: UUID?   // yêu cầu đã hiện đủ lâu để bấm được
    @Published var render: Render?
    @Published var toast: Toast?
    @Published var connected = Hooks.connected
    @Published var codexTrusted = Hooks.codexTrusted
    @Published var problem: String?
    private var toastEnds = Date.distantPast

    func receive(_ m: [String: Any], _ conn: Connection) {
        if let event = m["event"] as? String, ["Activity", "Notify"].contains(event) {
            event == "Activity" ? receiveActivity(m)
                : show(Toast(symbol: "bell.fill", good: true, title: text(m["title"]) ?? "", text: text(m["text"]) ?? ""))
            conn.reply("ok")
            return
        }
        guard let event = m["event"] as? String, let id = m["session"] as? String else { return }
        if event == "SessionEnd" { finishTurn(sessions.first { $0.id == id } ?? Session(id: id)); sessions.removeAll { $0.id == id }; return }

        var s = sessions.first { $0.id == id } ?? Session(id: id)
        let cwd = m["cwd"] as? String ?? ""
        s.source = m["source"] as? String ?? "Claude"
        s.folder = cwd
        s.agentPid = pid(m["agentPid"])
        if !s.titled { findTitles([(id, s.agentPid)]) }
        if s.name.isEmpty { s.name = cwd.isEmpty ? s.source : (cwd as NSString).lastPathComponent }
        s.pids = pids(m)
        s.hosted = s.source == "Antigravity" || host(s.pids)?.bundleIdentifier == Courier.bundle(s.source)
        let tool = m["tool_name"] as? String ?? ""
        let asksUser = ["AskUserQuestion", "ExitPlanMode", "ask_question", "request_user_input"].contains(tool)

        func set(_ state: SessionState, _ detail: String) {
            if s.state != state { s.changed = Date() }
            s.state = state; s.detail = detail
        }
        // Agent con còn làm việc thì phiên chính vẫn đang chờ tác vụ nền.
        s.background = s.background != nil && m["child"] as? Bool == true ? Date() : nil
        if let dir = m["artifactDir"] as? String, !dir.isEmpty { s.artifactDir = (dir as NSString).expandingTildeInPath }
        if !s.artifactDir.isEmpty, ["UserPromptSubmit", "PostToolUse", "Stop"].contains(event) { findArtifact(id, s.artifactDir) }
        switch event {
        case "UserPromptSubmit":
            set(.running, "Đang suy nghĩ")
            fresh[s.source] = 5   // lượt mới có thể nằm ở ô chat vừa mở
            if m["turn"] as? Bool == true {
                if let seen = m["seenTickets"] as? [String], !seen.isEmpty {
                    let names = Set(seen)
                    for t in tickets.list where t.to == s.source && !tickets.sending.contains(t.id) && names.contains((t.path as NSString).lastPathComponent) {
                        tickets.finish(t)
                        if toast?.ticket == t { toast = nil }
                    }
                }
                beginTurn(s, sent: m["sent"] as? Double, mentions: m["mentions"] as? Bool == true, conn)
            }
        case "PreToolUse": asksUser ? set(.waiting, "Đang hỏi bạn") : set(.running, tool)
        case "PostToolUse", "PostToolUseFailure":
            // Công cụ chạy song song xong không có nghĩa là yêu cầu đang chờ đã được duyệt.
            if !approvals.contains(where: { $0.session == id }) { set(.running, "Đang suy nghĩ") }
        case "PermissionRequest" where s.source == "Codex" && !asksUser && chats.codexReviewer[id] != "user":
            // Codex để máy tự duyệt thì không chen vào, nếu không nó sẽ đứng chờ người dùng vô ích. Không rõ thì để Codex tự hỏi.
            conn.reply("pass")
            chats.codexReviewer[id] == nil ? set(.waiting, "Chờ duyệt trong Codex") : set(.running, "Codex tự duyệt: \(tool)")
        case "PermissionRequest":
            set(.waiting, asksUser ? "Đang hỏi bạn" : "Chờ duyệt: \(tool)")
            if asksUser {
                conn.reply("pass")   // câu hỏi cần trả lời trong Claude, không phải Có/Không
            } else {
                let d = describe(tool: tool, input: m["tool_input"] as? [String: Any] ?? [:])
                approvals.append(Approval(session: id, source: s.source, name: s.name, tool: tool,
                    body: d.body, truncated: d.truncated, connection: conn))
            }
        case "Notification":
            let type = m["notification_type"] as? String ?? ""
            if ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"].contains(type) {
                set(.waiting, "Đang chờ bạn")
            }
        case "Stop":
            let summary = m["summary"] as? String ?? ""
            if m["background"] as? Bool == true {
                s.background = Date()
                set(.running, "Đã trả lời, còn việc nền")
            } else { set(.done, summary.isEmpty ? "Đã xong" : summary) }
            s.changed = Date()
            let t = Toast(symbol: "checkmark.circle.fill", good: true, title: s.name, text: s.detail)
            if !isFrontmost(s) { show(t) }
            finishTurn(s, final: s.background == nil, t)
        case "StopFailure":
            set(.failed, "Lỗi: \(m["error"] as? String ?? "không rõ")")
            let t = Toast(symbol: "exclamationmark.triangle.fill", good: false, title: s.name, text: s.detail)
            show(t); finishTurn(s, t)
        case "Interrupt":
            set(.done, "Đã dừng")
            finishTurn(s, Toast(symbol: "stop.circle.fill", good: true, title: s.name, text: s.detail))
        default: return
        }
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i] = s } else { sessions.append(s) }
        if event == "Stop", s.source == "Claude" { fresh["Claude"] = 5 }   // vừa có tiến trình chờ mới, nên "Gửi luôn" có thể dùng được
        if !tickets.waiting.isEmpty { waitingEvent(id, event, m) }
    }

    /// Giữ hook lại cho tới khi chụp xong, vì AI chỉ bắt đầu sau khi hook thoát. Hook tự đi tiếp sau 1 giây, nên chụp trễ hơn thì mốc không còn đáng tin.
    private func beginTurn(_ s: Session, sent: Double?, mentions: Bool, _ conn: Connection) {
        let deadline = (sent.map { Date(timeIntervalSince1970: $0) } ?? Date()).addingTimeInterval(0.9)
        // Tin nhắn có chữ "phiếu" thì kèm quy ước viết phiếu, để không phải sửa cấu hình của AI nào.
        let guide = mentions ? try? JSONSerialization.data(withJSONObject: ["context": Ticket.guide(project: projects.of(session: s.id)?.name)]) : nil
        let line = guide.map { String(decoding: $0, as: UTF8.self) } ?? "ok"
        let answer: @Sendable () -> Void = { conn.reply(line) }
        guard !rewind.folders.isEmpty else { DispatchQueue.global(qos: .userInitiated).async(execute: answer); return }
        rewind.store.begin(session: s.id, source: s.source, name: s.name, folders: rewind.folders, deadline: deadline) { errors in
            answer()
            guard let first = errors.first else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.show(Toast(symbol: "clock.badge.exclamationmark", good: false, title: "Lượt này chưa được lưu mốc", text: first))
            } }
        }
    }

    /// Báo số file đã đổi, kể cả khi đang mở app AI, vì đó là điều app kia không nói rõ.
    private func finishTurn(_ s: Session, final: Bool = true, _ base: Toast? = nil) {
        rewind.store.finish(session: s.id, name: s.name, final: final) { turns in
            guard var t = base, !turns.isEmpty else { return }
            t.text = turns.map(\.summary).joined(separator: "; ") + (t.text.isEmpty ? "" : " · " + t.text)
            if turns.contains(where: \.overlap) { t.text = "Có lượt khác chạy cùng lúc · " + t.text }
            t.tab = .rewind
            let toast = t
            DispatchQueue.main.async { MainActor.assumeIsolated { self.show(toast) } }
        }
    }

    /// Số lạ (quá lớn, âm) coi như không có, vì đổi sang pid_t sẽ làm app thoát.
    private func pid(_ v: Any?) -> Int { (v as? Int).flatMap { Int32(exactly: $0) }.map { max(Int($0), 0) } ?? 0 }
    private func pids(_ m: [String: Any]) -> [Int] { (m["pids"] as? [Any] ?? []).map(pid).filter { $0 > 0 } }

    private func text(_ value: Any?) -> String? {
        (value as? String).map { String($0.replacingOccurrences(of: "\n", with: " ").prefix(200)) }
    }

    private func receiveActivity(_ m: [String: Any]) {
        guard let id = m["id"] as? String, !id.hasPrefix("job-") else { return }
        let state: SessionState = ["done": .done, "failed": .failed][m["state"] as? String ?? ""] ?? .running
        let old = activities.first { $0.id == id }
        // Dùng lại id của việc đã kết thúc nghĩa là một việc mới.
        var a = old.flatMap { $0.state == .running || state != .running ? $0 : nil } ?? Activity(id: id)
        a.title = text(m["title"]) ?? (a.title.isEmpty ? id : a.title)
        a.text = text(m["text"]) ?? (state == .running ? a.text : "")
        a.percent = m["percent"] as? Int ?? a.percent
        a.state = state
        a.changed = Date()
        if m["ownerPid"] != nil { a.ownerPid = pid(m["ownerPid"]) }
        if a.pids.isEmpty || m["ownerPid"] != nil { a.pids = pids(m) }
        if let i = activities.firstIndex(where: { $0.id == id }) { activities[i] = a } else { activities.append(a) }

        if state != .running && m["quiet"] == nil && !(host(a.pids)?.isActive ?? false) {
            show(Toast(symbol: state == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", good: state == .done,
                       title: a.title, text: a.text.isEmpty ? (state == .done ? "Đã xong" : "Bị lỗi") : a.text))
        }
    }

    func closed(_ conn: Connection) { approvals.removeAll { $0.connection === conn } }

    func decide(_ a: Approval, _ word: String) {
        if a.truncated, word == "allow" { return }   // nội dung đã bị cắt ở 20.000 ký tự: không cho duyệt ngay trên tai thỏ
        let delivered = a.connection.reply(word)
        approvals.removeAll { $0.id == a.id }
        guard let i = sessions.firstIndex(where: { $0.id == a.session }) else { return }
        if word == "pass" { sessions[i].detail = "Chờ duyệt trong \(a.source)" }
        else if delivered { sessions[i].state = .running; sessions[i].detail = word == "allow" ? a.tool : "Đã từ chối" }
    }

    func receiveRender(_ m: [String: Any]) {
        let name = m["name"] as? String ?? "Resolve"
        if let percent = m["percent"] as? Int {
            render = Render(name: name, percent: min(max(percent, 0), 100), etaMs: m["eta"] as? Int)
        } else if let result = m["finished"] as? String {
            render = nil
            let ok = result.hasSuffix("Complete")
            let text = ok ? "Render xong" : result.contains("Cancel") ? "Render đã bị hủy" : "Render lỗi: \(m["error"] as? String ?? result)"
            show(Toast(symbol: ok ? "film.fill" : "exclamationmark.triangle.fill", good: ok, title: name, text: text))
        } else { render = nil }
    }

    /// Thông báo có phiếu cần bấm nên ở lâu hơn, và không bị tin "đã xong" của chính lượt viết phiếu đè lên.
    func show(_ t: Toast) {
        if toast?.ticket != nil, t.ticket == nil, t.good { return }
        toast = t; toastEnds = Date().addingTimeInterval(t.ticket == nil ? 5 : 15)
    }
    /// Có phiếu mới: đọc lại ngay ô chat đang mở của bên nhận, để tên phiên trên thông báo là tên hiện tại.
    func ticketArrived(_ t: Ticket) {
        if Direct.apps.contains(t.to) { fresh[t.to] = 5; DispatchQueue.main.async { MainActor.assumeIsolated { self.findOpenChats() } } }
        show(Toast(symbol: "envelope.fill", good: true, title: "\(t.from) gửi phiếu cho \(t.to)", text: t.title, tab: .home, ticket: t))
    }
    /// Nhóm vừa đổi: bỏ ô nhận đã tính, rồi tính lại ngay.
    func projectsChanged() {
        objectWillChange.send()
        tickets.chats = [:]
        for w in tickets.waiting.values where !aimed(w.ticket, w.chat) { release(w, "Ô nhận của phiếu vừa đổi, bấm gửi lại") }
        for app in Direct.apps { fresh[app] = 5 }
        findOpenChats()
    }
    func holdToast() { toastEnds = max(toastEnds, Date().addingTimeInterval(2)) }

    /// Đọc cấu hình ở luồng nền để không làm khựng lúc mở khung.
    func checkConnections() {
        Task.detached(priority: .userInitiated) {
            let now = Hooks.connected, login = LoginItem.on, trusted = Hooks.codexTrusted
            await MainActor.run {
                if self.connected != now { self.connected = now }
                if self.atLogin != login { self.atLogin = login }
                if self.codexTrusted != trusted { self.codexTrusted = trusted }
            }
        }
    }

    func select(_ t: Tab) {
        tab = t
        if t == .windows { switcher.refresh() }
        if t == .rewind { rewind.refresh() }
        if t == .notes { notes.reload(); notes.wantsFocus = true }
    }

    /// Đọc tên phiên ở luồng nền, vì file của Claude hoặc Antigravity có thể đang bị khóa.
    private func findTitles(_ ask: [(String, Int)]) {
        guard !ask.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            let found = ask.compactMap { id, pid in Titles.find(session: id, agentPid: pid).map { (id, $0) } }
            await MainActor.run {
                for (id, t) in found {
                    guard let i = self.sessions.firstIndex(where: { $0.id == id }), self.sessions[i].name != t || !self.sessions[i].titled else { continue }
                    self.sessions[i].name = t; self.sessions[i].titled = true
                }
            }
        }
    }

    private func findArtifact(_ id: String, _ dir: String) {
        Task.detached(priority: .utility) {
            let found = Artifacts.newest(in: dir)
            await MainActor.run {
                guard let i = self.sessions.firstIndex(where: { $0.id == id }), self.sessions[i].artifact != found else { return }
                self.sessions[i].artifact = found
            }
        }
    }

    /// Tìm lại lúc bấm, vì file có thể vừa được sửa hoặc xóa.
    func revealArtifact(_ s: Session) {
        Task.detached(priority: .userInitiated) {
            let found = Artifacts.newest(in: s.artifactDir) ?? URL(fileURLWithPath: s.artifactDir)
            await MainActor.run { Artifacts.reveal([found]) }
        }
    }

    /// Mỗi đường dẫn một dòng, để dán vào ô chat của Claude hay Antigravity.
    func copyTrayPaths() {
        clipboard.copy(tray.filter { !$0.isLink }.map(\.url.path).joined(separator: "\n"))
        pathsCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in MainActor.assumeIsolated { self?.pathsCopied = false } }
    }

    /// Các phiên hiện trên tai thỏ: mỗi app chỉ ô chat đang mở, cộng các phiên chạy trong Terminal.
    var shown: [Session] {
        let latest = Dictionary(grouping: sessions.filter(\.hosted), by: \.source).compactMapValues { $0.max { $0.changed < $1.changed }?.id }
        return sessions.filter { !$0.hosted || $0.id == (chats.current[$0.source] ?? latest[$0.source]) }
    }
    private func findOpenChats() {
        guard !reading else { return }
        // Ô chat chỉ đổi khi người dùng ở trong app đó, nên app khác đang ở trước mặt thì thôi đọc (thêm vài giây cho app kịp ghi).
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let mail = Set(tickets.list.map(\.to)).intersection(Direct.apps)
        let want = Set(sessions.filter(\.hosted).map(\.source) + mail).filter {
            fresh[$0] = Courier.bundle($0) == front ? 5 : max((fresh[$0] ?? 5) - 1, 0)
            return fresh[$0]! > 0 || ticks % 30 == 0
        }
        guard !want.isEmpty else { return }
        reading = true
        let letters = tickets.list.filter { want.contains($0.to) }.map { ($0, projects.chat(for: $0)) }
        Task.detached(priority: .utility) { [reader] in
            let found = reader.read(want)
            var targets: [String: DirectChat] = [:], able: [String: Bool] = [:]
            var made: [String: DirectChat?] = [:]   // nhiều phiếu cùng một ô thì chỉ đọc sổ phiên một lần
            for (t, own) in letters {
                // Dự án đã ghép ô chat thì chỉ gửi vào ô đó, không bao giờ chuyển sang ô đang mở.
                let key = own.map { "*" + $0.session } ?? t.to
                let one = made[key] ?? (own.map { DirectChat(t.to, $0.session, fallback: $0.name, fixed: true) } ?? DirectChat(t.to, found.current[t.to]))
                made[key] = .some(one)
                guard let chat = one else { continue }
                let ok = able[chat.session] ?? Direct.ready(chat); able[chat.session] = ok
                if ok { targets[t.id] = chat }
            }
            await MainActor.run { [targets] in
                self.reading = false
                var new = self.chats
                for s in want { new.current[s] = found.current[s] }
                if want.contains("Codex") { new.codexReviewer = found.codexReviewer }
                if self.chats != new { self.chats = new }
                // Phiếu của app không đọc lần này thì giữ nguyên; nhóm vừa đổi trong lúc đọc thì để lần sau.
                var chats = self.tickets.chats.filter { c in self.tickets.list.contains { $0.id == c.key && !want.contains($0.to) } }
                for (t, own) in letters where self.projects.chat(for: t)?.session == own?.session { chats[t.id] = targets[t.id] }
                if self.tickets.chats != chats { self.tickets.chats = chats }
            }
        }
    }

    func tick() {
        findOpenChats()
        if ticks % 30 == 0 { checkDisks() }
        ticks += 1
        // Tên thường chỉ có sau câu đầu tiên, và có thể được đổi về sau.
        if ticks % 5 == 0 {
            findTitles(sessions.map { ($0.id, $0.agentPid) })
        }
        if ticks % 300 == 10 { projects.rename() }
        clipboard.tick()
        if ticks % 3 == 0 { tickets.tick() }
        if !tickets.waiting.isEmpty { checkWaiting() }
        switcher.tick()
        if toast != nil && Date() > toastEnds { toast = nil }
        // Phiên bị tắt đột ngột không gửi SessionEnd.
        let dead: (Session) -> Bool = { $0.agentPid > 0 && kill(pid_t($0.agentPid), 0) != 0 && errno == ESRCH }
        if sessions.contains(where: dead) { sessions.filter(dead).forEach { finishTurn($0) }; sessions.removeAll(where: dead) }
        // Antigravity có thể không báo khi tác vụ nền xong (hoặc nó là máy chủ thử, không bao giờ xong), nên chỉ chờ 10 phút.
        for i in sessions.indices where sessions[i].state != .waiting { if let t = sessions[i].background, Date().timeIntervalSince(t) > Self.backgroundLimit {
            sessions[i].background = nil; sessions[i].state = .done; sessions[i].detail = "Đã trả lời"; sessions[i].changed = Date()
            finishTurn(sessions[i])
        } }
        let expired: (Activity) -> Bool = {
            // batonbar-ctl run bị tắt đột ngột; việc đã xong tự ẩn sau 6 giây (đã có thông báo), việc lỗi để lại 5 phút cho kịp xem; việc quên báo xong tự hết hạn sau 1 giờ.
            if $0.state == .running && $0.ownerPid > 0 { return kill(pid_t($0.ownerPid), 0) != 0 && errno == ESRCH }
            if $0.cancel != nil { return false }
            return Date().timeIntervalSince($0.changed) > ($0.state == .running ? 3600 : $0.state == .done ? 6 : 300)
        }
        if activities.contains(where: expired) { activities.removeAll(where: expired) }
        // Chỉ vẽ lại mỗi giây khi có đồng hồ đang chạy hoặc có mục sắp tự ẩn.
        let live = !activities.isEmpty || sessions.contains { $0.state != .running && $0.state != .waiting && Date().timeIntervalSince($0.changed) < 32 }
        if live { objectWillChange.send() }
    }

    private func host(_ pids: [Int]) -> NSRunningApplication? {
        pids.lazy.compactMap { NSRunningApplication(processIdentifier: pid_t($0)) }
            .first { $0.activationPolicy == .regular }
    }
    private func isFrontmost(_ s: Session) -> Bool { host(s.pids)?.isActive ?? false }
    func openApp(_ pids: [Int]) {
        #if DEBUG
        print("openApp")
        #else
        host(pids)?.activate(options: [.activateAllWindows])
        #endif
    }

    func toggleLogin() {
        let want = !atLogin
        Task.detached(priority: .userInitiated) {
            let error = LoginItem.set(want), now = LoginItem.on
            await MainActor.run { self.atLogin = now; self.problem = error }
        }
    }

    func toggle(_ target: Hooks.Target) {
        let action = connected.contains(target) ? "uninstall" : "install"
        Task.detached(priority: .userInitiated) {
            let error = Hooks.run(action, target), now = Hooks.connected
            await MainActor.run { self.problem = error; self.connected = now }
        }
    }
}

/// Hiện nguyên văn những gì Claude định làm. Mọi trường đều được hiện, không giấu trường lạ.
func describe(tool: String, input: [String: Any]) -> (body: String, truncated: Bool) {
    var rest = input, parts: [String] = []
    func take(_ key: String) -> String? {
        guard let v = rest[key] as? String else { return nil }   // không phải chữ thì để lại, sẽ hiện ở phần dưới
        rest[key] = nil
        return v
    }
    switch tool {
    case "Bash", "apply_patch": if let c = take("command") { parts.append(c) }
    case "Edit":
        if let p = take("file_path") { parts.append(p) }
        if let o = take("old_string") { parts.append(o.components(separatedBy: "\n").map { "- " + $0 }.joined(separator: "\n")) }
        if let n = take("new_string") { parts.append(n.components(separatedBy: "\n").map { "+ " + $0 }.joined(separator: "\n")) }
    case "Write":
        if let p = take("file_path") { parts.append(p) }
        if let c = take("content") { parts.append(c) }
    default: break
    }
    if !rest.isEmpty, let d = try? JSONSerialization.data(withJSONObject: rest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        parts.append(String(decoding: d, as: UTF8.self))
    }
    // Ký tự tàng hình có thể làm lệnh trông khác với thứ thật sự chạy.
    var text = ""
    for u in parts.joined(separator: "\n\n").unicodeScalars {
        let c = u.properties.generalCategory
        if (c == .control && u != "\n" && u != "\t") || c == .format || c == .lineSeparator || c == .paragraphSeparator {
            text += "⟨U+" + String(u.value, radix: 16, uppercase: true) + "⟩"
        } else { text.unicodeScalars.append(u) }
    }
    let limit = 20_000
    if text.count > limit {
        return ("⚠︎ Quá dài, chỉ hiện \(limit) ký tự đầu. Hãy xem và duyệt trong app AI.\n\n" + text.prefix(limit), true)
    }
    return (text, false)
}
