import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    var world: (String) -> Void = { _ in }
    #endif
    let model = Model()
    var windows: [NotchWindow] = []
    var watcher: RenderWatcher!
    var cancellables = Set<AnyCancellable>()
    var monitors: [Any] = []
    private var term: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        chmod(Paths.support, 0o700)
        let model = self.model
        guard Server.start(path: Paths.socket,
            onMessage: { json, conn in
                nonisolated(unsafe) let json = json
                DispatchQueue.main.async { MainActor.assumeIsolated { model.receive(json, conn) } }
            },
            onClose: { conn in DispatchQueue.main.async { MainActor.assumeIsolated { model.closed(conn) } } })
        else { NSLog("BatonBar: đã có bản khác đang chạy hoặc không mở được socket"); exit(1) }

        model.awake.restore()
        Leftovers.clean()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { _ in Leftovers.clean() }

        // Hook và batonbar-ctl nằm ở đường dẫn cố định, để di chuyển app không làm hỏng cấu hình Claude.
        for target in [Paths.hook, Paths.ctl] {
            let fresh = target + ".new"
            try? fm.removeItem(atPath: fresh)
            if (try? fm.copyItem(atPath: Paths.resource((target as NSString).lastPathComponent), toPath: fresh)) != nil { rename(fresh, target) }
        }

        // Module con đổi thì tính lại kích thước khung.
        let sw = model.switcher
        Publishers.MergeMany(sw.$windows.map { "n\($0.count)" }.removeDuplicates().eraseToAnyPublisher(),
                             sw.$style.map { "s\($0.rawValue)" }.removeDuplicates().eraseToAnyPublisher(),
                             sw.$trusted.map { "t\($0)" }.removeDuplicates().eraseToAnyPublisher())
            .receive(on: DispatchQueue.main).sink { _ in model.objectWillChange.send() }.store(in: &cancellables)
        model.switcher.collapse = { [weak self] in
            guard let self else { return }
            self.model.editing = false
            self.windows.forEach { $0.endSwitching() }
            self.updateMouse()
        }
        model.hud.changed = { [weak self] in
            guard let self else { return }
            let on = self.model.hud.visible, target = self.windows.first { NSMouseInRect(NotchWindow.mouse(), $0.screen.frame, false) } ?? self.windows.first
            self.windows.forEach { $0.state.hud = on && $0 === target }
        }
        model.switcher.changed = { [weak self] in self?.showSwitcher() }
        model.awake.changed = { model.objectWillChange.send() }
        model.awake.notify = { model.show($0) }
        model.xdr.changed = { model.objectWillChange.send() }
        model.xdr.notify = { model.show($0) }
        model.xdr.battery = { model.awake.device.battery }
        model.tickets.changed = { model.objectWillChange.send() }
        model.projects.changed = { model.projectsChanged() }
        model.tickets.arrived = { model.ticketArrived($0) }
        // Bị tắt bằng lệnh kill thì vẫn thoát tử tế. Dùng hàm rỗng thay vì SIG_IGN, vì tiến trình con sẽ thừa hưởng SIG_IGN.
        signal(SIGTERM) { _ in }
        term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term?.setEventHandler { NSApp.terminate(nil) }
        term?.resume()
        model.closePanels = { [weak self] in self?.closePanels() }
        buildWindows()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.screens != Self.layout() { self.buildWindows() } }
        }

        pollMouse()
        monitors = [
            // Bấm ra ngoài thì đóng khung mở bằng phím tắt.
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.editing = false; self?.windows.forEach { $0.state.pinned = false } }
            },
        ].compactMap { $0 }
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateMouse() }.store(in: &cancellables)
        if !HotKey.register({ [weak self] in self?.togglePinned() }) { model.problem = "Option + N đang được app khác dùng" }

        // File đã bị chuyển đi bằng cách kéo thì không còn trong khay.
        DragOut.shared.ended = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { model.tray.removeAll { !$0.isLink && !FileManager.default.fileExists(atPath: $0.url.path) } }
            }
        }

        watcher = RenderWatcher { model.receiveRender($0) }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windows.forEach { $0.checkFullScreen() }
                self.model.tick(); self.watcher.tick(); self.model.hud.tick(); self.model.awake.tick(); self.model.xdr.tick()
                if self.windows.contains(where: \.showsWindowList) { self.model.switcher.refresh() }
            }
        }
        #if DEBUG
        startDebugConsole(self)
        #endif
    }

    /// Mở app lần nữa khi nó đang chạy: bung khung ra, vì app không có biểu tượng ở Dock để người dùng nhận biết.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !windows.contains(where: { $0.state.pinned }) { togglePinned() }
        return false
    }

    /// Đang chép dở mà thoát thì hủy trước, để dọn file tạm.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.activities.compactMap(\.cancel)
        guard !running.isEmpty else { return .terminateNow }
        running.forEach { $0.set() }
        let deadline = Date().addingTimeInterval(5)
        // Trong lúc chờ thoát, AppKit chạy vòng lặp riêng: hẹn giờ thường không chạy, nên phải gắn vào mọi chế độ.
        let check = Timer(timeInterval: 0.1, repeats: true) { t in
            if running.allSatisfy(\.finished) || Date() > deadline {
                t.invalidate()
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        RunLoop.main.add(check, forMode: .common)
        RunLoop.main.add(check, forMode: .modalPanel)
        return .terminateLater
    }

    func applicationWillTerminate(_ n: Notification) { model.notes.save(); model.xdr.stop(); model.awake.stop(wait: true); watcher?.stop(); unlink(Paths.socket) }

    /// macOS báo "đổi màn hình" cả khi chỉ có vùng sáng HDR thay đổi. Lúc đó không dựng lại khung, kẻo đang dùng thì bị đóng.
    private var screens: [String] = []
    private static func layout() -> [String] {
        NSScreen.screens.map { "\($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] ?? 0) \($0.frame) \($0.visibleFrame) \($0.safeAreaInsets.top) \($0.backingScaleFactor)" }
    }

    func buildWindows() {
        screens = Self.layout()
        windows.forEach { $0.close() }
        windows = NSScreen.screens.map { NotchWindow(screen: $0, model: model) }
    }

    /// Hỏi vị trí chuột thay vì nghe mọi sự kiện di chuột, vì cách kia tốn khoảng 7% CPU khi rê chuột.
    /// Khi chuột ở gần khung đang mở thì hỏi dày hơn, để cú bấm không lọt xuống cửa sổ bên dưới.
    func pollMouse() {
        updateMouse()
        let near = windows.contains { $0.needsFastPolling }
        let t = Timer.scheduledTimer(withTimeInterval: near ? 0.02 : 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollMouse() }
        }
        t.tolerance = near ? 0 : 0.02
    }

    func updateMouse() {
        windows.forEach { $0.update() }
        let busy = windows.contains { ![.hidden, .compact, .toast, .hud].contains($0.mode) }
        if model.hud.keys.busy != busy { model.hud.keys.busy = busy }
    }

    /// Bung danh sách cửa sổ ở màn hình đang có chuột.
    func showSwitcher() {
        let on = model.switcher.visible
        let target = windows.first { NSMouseInRect(NotchWindow.mouse(), $0.screen.frame, false) } ?? windows.first
        if on { target?.state.switching = true } else { windows.filter { $0.state.switching }.forEach { $0.endSwitching() } }
        updateMouse()
    }

    func closePanels() {
        model.editing = false
        windows.forEach { $0.dismiss() }
        updateMouse()
    }

    func togglePinned() {
        if windows.contains(where: { $0.state.pinned }) {
            closePanels()
        } else {
            model.checkConnections()
            model.select(model.tab)   // mở lại đúng tab trước; ở Ghi chú thì gõ được ngay
            (windows.first { NSMouseInRect(NotchWindow.mouse(), $0.screen.frame, false) } ?? windows.first)?.state.pinned = true
        }
        updateMouse()
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
