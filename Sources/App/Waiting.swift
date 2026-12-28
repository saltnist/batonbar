import Foundation

/// Phiếu chờ Antigravity hoặc Claude làm xong việc hiện tại rồi mới gửi. Chỉ nằm trong bộ nhớ, nên BatonBar tắt thì phiếu trở lại như chưa gửi.
struct Waiting: Equatable {
    let ticket: Ticket, chat: DirectChat, until: Date
    var ending = false   // lượt đã xong, đang đợi thêm một chút trước khi gửi
}

/// Dùng tín hiệu có sẵn từ hook, không hỏi trạng thái liên tục.
extension Model {
    static var waitLimit: TimeInterval = 900

    func notSent(_ why: String) { show(Toast(symbol: "exclamationmark.triangle.fill", good: false, title: "Chưa gửi", text: why)) }

    func hold(_ t: Ticket, for chat: DirectChat) {
        // Chưa từng nhận tín hiệu từ phiên này (hook chưa nối) thì sẽ không biết lúc nào xong.
        guard sessions.contains(where: { $0.id == chat.session }) else { notSent("\(chat.app) đang bận, chờ xong rồi bấm lại"); return }
        guard aimed(t, chat) else { notSent("Ô nhận của phiếu vừa đổi, bấm gửi lại"); return }
        guard !tickets.waiting.values.contains(where: { $0.chat.session == chat.session }) else { notSent("Phiên này đã có một phiếu đang chờ"); return }
        let until = Date().addingTimeInterval(Self.waitLimit)
        tickets.waiting[t.id] = Waiting(ticket: t, chat: chat, until: until)
        show(Toast(symbol: "hourglass", good: true, title: "Chờ \(chat.app) xong rồi gửi", text: chat.name))
        // Lượt có thể xong đúng lúc vừa bấm, trước khi kịp ghi phiếu chờ; tín hiệu đó đã qua mất.
        Task {
            try? await Task.sleep(for: .seconds(2))
            let idle = await Self.look(chat, nil).idle
            if let w = tickets.waiting[t.id], w.until == until, !w.ending, idle { release(w, "\(chat.app) vừa rảnh, bấm Gửi luôn lại") }
        }
    }

    /// Phiếu vẫn nhắm đúng ô đã chọn lúc bấm: ô của dự án chưa đổi, và phiếu không nhóm vẫn chưa thuộc nhóm nào.
    func aimed(_ t: Ticket, _ chat: DirectChat) -> Bool { projects.chat(for: t)?.session == (chat.fixed ? chat.session : nil) }

    func release(_ w: Waiting, _ why: String) {
        guard tickets.waiting.removeValue(forKey: w.ticket.id) != nil else { return }
        if toast?.ticket == w.ticket { toast = nil }
        notSent(why)
    }
    /// Người dùng tự hủy: phiếu vẫn còn trong Tổng quan.
    func cancelWait(_ t: Ticket) {
        tickets.waiting[t.id] = nil
        if toast?.ticket == t { toast = nil }
    }

    /// Gọi sau mỗi tín hiệu của phiên `id`. Chỉ lượt xong trọn vẹn mới dẫn tới việc gửi.
    func waitingEvent(_ id: String, _ event: String, _ m: [String: Any]) {
        guard let w = tickets.waiting.values.first(where: { $0.chat.session == id }) else { return }
        switch event {
        case "UserPromptSubmit" where m["turn"] as? Bool == true: release(w, "Phiên vừa có lượt mới, bấm gửi lại khi xong")
        case "Interrupt": release(w, "Lượt đang chờ đã bị dừng")
        case "StopFailure": release(w, "Lượt đang chờ bị lỗi")
        case "Stop" where m["background"] as? Bool == true: break   // còn việc nền, chờ tiếp
        case "Stop": w.chat.app == "Claude" || m["normal"] as? Bool == true ? finishWait(w) : release(w, "Lượt đang chờ kết thúc bất thường")
        default: break
        }
    }

    /// Đợi khoảng 2 giây để người dùng kịp gõ câu mới hoặc bấm Hủy, rồi xem lại phiên có thật sự rảnh không.
    private func finishWait(_ w: Waiting) {
        guard !w.ending else { return }
        tickets.waiting[w.ticket.id]?.ending = true
        show(Toast(symbol: "hourglass", good: true, title: "Sắp gửi phiếu cho \(w.chat.app)", text: w.chat.name, ticket: w.ticket))
        let from = w.chat.app == "Claude" ? nil : AntigravityQueue.logSize(w.chat.id)   // Claude báo câu mới ngay qua hook, không cần xem nhật ký
        func alive() -> Bool { tickets.waiting[w.ticket.id]?.until == w.until }
        Task {
            try? await Task.sleep(for: .seconds(2))
            for _ in 0..<4 {
                let now = await Self.look(w.chat, from)
                guard alive() else { return }
                if now.spoke { release(w, "Bạn vừa gửi câu mới, bấm gửi lại khi xong"); return }
                if now.idle {
                    guard tickets.list.contains(w.ticket) else { release(w, "Phiếu đã đổi hoặc bị xóa"); return }
                    guard aimed(w.ticket, w.chat) else { release(w, "Ô nhận của phiếu vừa đổi, bấm gửi lại"); return }
                    tickets.waiting[w.ticket.id] = nil
                    if tickets.begin(w.ticket) { deliver(w.ticket, to: w.chat, waited: true) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if alive() { release(w, "\(w.chat.app) vẫn bận, bấm gửi lại khi xong") }
        }
    }
    private static func look(_ chat: DirectChat, _ from: UInt64?) async -> (idle: Bool, spoke: Bool) {
        await Task.detached(priority: .userInitiated) {
            (Direct.idle(chat), from.map { AntigravityQueue.spoke(chat.id, since: $0) } ?? false)
        }.value
    }

    /// Mỗi giây, và chỉ khi có phiếu chờ.
    func checkWaiting() {
        for w in tickets.waiting.values where !w.ending {
            if Date() > w.until { release(w, "Đã chờ quá \(Int(Self.waitLimit / 60)) phút") }
            else if !Direct.running(w.chat.app) { release(w, "\(w.chat.app) đã tắt") }
        }
    }
}
