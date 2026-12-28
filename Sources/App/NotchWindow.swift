import AppKit
import SwiftUI

final class NotchPanel: NSPanel {
    // Mặc định macOS đẩy cửa sổ xuống dưới menu bar.
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    override var canBecomeKey: Bool { true }
}

final class HostView: NSHostingView<RootView> {
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var onDrop: ([URL]) -> Void = { _ in }
    override func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { DragOut.shared.active ? [] : .copy }
    override func draggingUpdated(_ s: any NSDraggingInfo) -> NSDragOperation { DragOut.shared.active ? [] : .copy }
    override func prepareForDragOperation(_ s: any NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ s: any NSDraggingInfo) -> Bool {
        var urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        if urls.isEmpty, let link = s.draggingPasteboard.string(forType: .string).flatMap(webLink) { urls = [link] }
        onDrop(urls.map { $0.isFileURL ? $0.standardizedFileURL : $0 })   // đổi file reference URL thành đường dẫn
        return !urls.isEmpty
    }
}

/// Nhận biết người dùng có đang kéo file/link hay không, dựa vào bảng tạm riêng của thao tác kéo.
@MainActor
enum DragWatch {
    static var override: Bool?   // cho bản thử
    private static var baseline = NSPasteboard(name: .drag).changeCount
    static var active: Bool {
        if let override { return override }
        let board = NSPasteboard(name: .drag)
        if NSEvent.pressedMouseButtons & 1 == 0 { baseline = board.changeCount; return false }
        return board.changeCount != baseline && !DragOut.shared.active && useful(board)
    }
    private static var checked = (count: -1, useful: false)
    /// Kéo chữ thường thì không mở khay, trừ khi cả đoạn chữ là một link.
    private static func useful(_ board: NSPasteboard) -> Bool {
        if checked.count != board.changeCount {
            checked = (board.changeCount, board.availableType(from: [.fileURL, .URL]) != nil || board.string(forType: .string).flatMap(webLink) != nil)
        }
        return checked.useful
    }
}

/// Tai thỏ của một màn hình. Cửa sổ trong suốt có kích thước cố định, SwiftUI lo animation bên trong;
/// cửa sổ chỉ nhận chuột khi con trỏ nằm trên phần màu đen, nên không chặn thứ gì ở dưới.
@MainActor
final class NotchWindow {
    static var mouse: () -> NSPoint = { NSEvent.mouseLocation }   // bản thử thay bằng vị trí giả
    let screen: NSScreen, model: Model, state: ScreenState, panel: NotchPanel
    private var hoverDelay: Timer?, leaveCheck: Timer?
    private var waitForLeave = false   // vừa chuyển cửa sổ: chuột phải rời tai thỏ rồi mới mở lại được

    init(screen: NSScreen, model: Model, forceFloating: Bool = false) {
        self.screen = screen
        self.model = model
        if !forceFloating, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, screen.safeAreaInsets.top > 0 {
            state = ScreenState(notch: CGSize(width: r.minX - l.maxX, height: screen.safeAreaInsets.top), floating: false)
        } else {
            state = ScreenState(notch: CGSize(width: 180, height: 28), floating: true)
        }
        let f = screen.frame, w = Layout.window
        panel = NotchPanel(contentRect: NSRect(x: f.midX - w.width / 2, y: f.maxY - w.height, width: w.width, height: w.height),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true   // bấm nút không cướp bàn phím của app đang dùng
        panel.ignoresMouseEvents = true
        let host = HostView(rootView: RootView(model: model, state: state))
        host.sizingOptions = []
        host.registerForDraggedTypes([.fileURL, .URL, .string])
        host.onDrop = { [weak self] in self?.dropped($0) }
        panel.contentView = host
        #if DEBUG
        panel.alphaValue = 0   // bản thử không được che tai thỏ thật
        #endif
        panel.orderFrontRegardless()
    }

    func close() { hoverDelay?.invalidate(); leaveCheck?.invalidate(); panel.close() }

    private var layout: Layout { Layout(model: model, state: state) }

    /// Vùng màu đen, theo tọa độ màn hình. Nới lên trên vì con trỏ ở mép có y = maxY.
    private func island(_ size: CGSize) -> NSRect {
        let f = screen.frame, h = size.height + layout.gap
        return NSRect(x: f.midX - size.width / 2, y: f.maxY - h, width: size.width, height: h + 2)
    }

    var mode: Mode { layout.mode }
    var showsWindowList: Bool { layout.mode == .panel && model.tab == .windows }
    var needsFastPolling: Bool { panel.frame.contains(NotchWindow.mouse()) && ![.hidden, .compact, .hud].contains(layout.mode) }

    /// Gọi định kỳ và khi nội dung đổi.
    func update() {
        let mouse = NotchWindow.mouse(), f = screen.frame
        let zone = NSRect(x: f.midX - 220, y: f.maxY - 100, width: 440, height: 102)
        let near = zone.contains(mouse) || state.dropping && island(layout.size).insetBy(dx: -20, dy: -20).contains(mouse)
        let dropping = near && DragWatch.active
        if state.dropping != dropping { state.dropping = dropping }
        let mode = layout.mode, inside = island(layout.size).contains(mouse)
        let ignore = mode == .hidden || mode == .hud || !inside
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        // Khung đóng mà vẫn giữ bàn phím thì chữ gõ sẽ mất hút; ẩn rồi hiện lại để trả bàn phím cho app cũ.
        if mode != .panel, panel.firstResponder !== panel { panel.makeFirstResponder(nil) }
        if panel.isKeyWindow && mode != .panel { panel.orderOut(nil); panel.orderFrontRegardless() }
        // Lúc ẩn trên màn hình ngoài, chạm vào giữa mép trên để mở.
        let hot = mode == .hidden && state.floating
            ? NSRect(x: screen.frame.midX - 90, y: screen.frame.maxY - 3, width: 180, height: 5).contains(mouse) : inside
        // Thông báo có phiếu phải đứng yên để bấm, nên rê chuột vào thì giữ nó lại thay vì mở khung.
        if mode == .toast, hot, model.toast?.ticket != nil { model.holdToast(); hoverDelay?.invalidate(); hoverDelay = nil; return }
        if !hot { waitForLeave = false; hoverDelay?.invalidate(); hoverDelay = nil; return }
        guard !state.switching, !state.hud, !waitForLeave, !state.hovering, hoverDelay == nil, !dropping, NSEvent.pressedMouseButtons == 0 else { return }
        // Cộng với nhịp hỏi vị trí chuột thì khoảng 0,15 giây.
        hoverDelay = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.open() }
        }
    }

    /// Đóng theo lệnh: chuột đang nằm ở tai thỏ cũng không làm khung tự mở lại, ví dụ đè lên bảng AirDrop.
    func dismiss() {
        hoverDelay?.invalidate(); hoverDelay = nil
        waitForLeave = true
        state.pinned = false; state.hovering = false
    }

    /// Thu hẳn lại ngay lập tức, kể cả khi chuột đang nằm trên khung. Không dùng hiệu ứng: lúc chuyển sang
    /// Space khác, macOS giữ nguyên hình của khung tới khi trượt xong, nên hình đó phải nhỏ sẵn từ trước.
    func endSwitching() {
        hoverDelay?.invalidate(); hoverDelay = nil
        leaveCheck?.invalidate(); leaveCheck = nil
        waitForLeave = true
        state.instant = true
        state.switching = false; state.hovering = false; state.pinned = false
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()   // đưa hình đã thu lên màn hình luôn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [state] in MainActor.assumeIsolated { state.instant = false } }
    }

    func dropped(_ urls: [URL]) {
        state.dropping = false
        model.tab = .home
        model.picking = nil
        model.addToTray(urls)
        // Thả đúng một link thì mở luôn bảng chọn định dạng.
        model.choosing = urls.count == 1 && !urls[0].isFileURL ? urls[0] : nil
        if !state.hovering { open() }
    }

    private func open() {
        hoverDelay = nil
        model.checkConnections()
        model.notes.reload()
        model.switcher.refresh()
        // Đang báo có file đổi mà người dùng đưa chuột vào xem, thì mở thẳng danh sách đó.
        if let t = model.toast?.tab { if t == .rewind { model.rewind.show(.turns) }; model.select(t); model.toast = nil }
        state.hovering = true
        update()
        leaveCheck?.invalidate()
        leaveCheck = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !DragOut.shared.active, !(self.model.editing && self.panel.isKeyWindow), !self.island(self.layout.size).insetBy(dx: -6, dy: -6).contains(NotchWindow.mouse()) else { return }
                self.leaveCheck?.invalidate(); self.leaveCheck = nil
                self.state.hovering = false
                self.update()
            }
        }
    }

    /// Màn hình ngoài không có dải đen quanh camera, nên ẩn viên thuốc khi có app toàn màn hình.
    func checkFullScreen() {
        guard state.floating, let primary = NSScreen.screens.first?.frame.height else { return }
        let f = screen.frame
        let bounds = CGRect(x: f.minX, y: primary - f.maxY, width: f.width, height: f.height)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let covered = list.contains {
            guard $0[kCGWindowLayer as String] as? Int == 0, let b = $0[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: b) == bounds
        }
        if state.fullScreen != covered { state.fullScreen = covered }
    }
}
