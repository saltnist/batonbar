import AppKit
import ApplicationServices

/// Một cửa sổ thật của một app. Chỉ dùng Accessibility API, không chụp hình.
struct WindowInfo: Identifiable, @unchecked Sendable {
    let element: AXUIElement?   // nil chỉ có trong bản thử
    let pid: pid_t, app: String, title: String, icon: NSImage, minimized: Bool
    let id: String
}

/// Biểu tượng app gốc rất lớn; vẽ sẵn bản 80 px một lần để không phải thu nhỏ lại ở từng khung hình.
final class IconCache: @unchecked Sendable {
    static let shared = IconCache()
    private let lock = NSLock()
    private var icons: [String: NSImage] = [:]
    func icon(_ key: String, _ make: () -> NSImage?) -> NSImage {
        lock.lock(); defer { lock.unlock() }
        if let i = icons[key] { return i }
        let source = make() ?? NSImage(named: NSImage.applicationIconName)!
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 80, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 40, height: 40)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: 40, height: 40))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: rep.size); small.addRepresentation(rep)
        icons[key] = small
        return small
    }
}

enum WindowList {
    private static func value(_ e: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    private static func frame(_ w: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v = value(w, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = value(w, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }

    private typealias Entry = (info: WindowInfo, frame: CGRect)

    /// Kết quả gần nhất của từng app, để app trả lời chậm không bắt mọi thứ phải đợi.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [pid_t: [Entry]] = [:], busy = Set<pid_t>()
        func begin(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return busy.insert(pid).inserted }
        func finish(_ pid: pid_t, _ e: [Entry]?) { lock.lock(); busy.remove(pid); if let e { entries[pid] = e }; lock.unlock() }
        func take(_ pids: [pid_t]) -> [[Entry]] {
            lock.lock(); defer { lock.unlock() }
            let keep = Set(pids)
            entries = entries.filter { keep.contains($0.key) }
            return pids.map { entries[$0] ?? [] }
        }
    }
    private static let cache = Cache()

    /// Cửa sổ đang mở, cái dùng gần nhất đứng đầu. Gọi ở luồng nền.
    /// Chờ tối đa 0,15 giây; app nào chưa trả lời kịp thì dùng danh sách cũ của app đó.
    static func load(_ apps: [NSRunningApplication]) -> [WindowInfo] {
        // Thứ tự trước sau trên màn hình. Danh sách này không có tiêu đề và không cần quyền Screen Recording.
        let screen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { w -> (pid_t, CGRect)? in
                guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                      let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
                return (pid, r)
            }
        let group = DispatchGroup()
        for app in apps where cache.begin(app.processIdentifier) {
            DispatchQueue.global(qos: .userInteractive).async(group: group) { cache.finish(app.processIdentifier, read(app)) }
        }
        _ = group.wait(timeout: .now() + 0.15)
        var found: [(rank: Int, info: WindowInfo)] = [], used = Set<Int>()
        for (i, list) in cache.take(apps.map(\.processIdentifier)).enumerated() {
            for (n, e) in list.enumerated() {
                let rank = screen.indices.first { !used.contains($0) && screen[$0].0 == e.info.pid && near(screen[$0].1, e.frame) }
                if let rank { used.insert(rank) }
                found.append((rank ?? (e.info.minimized ? 20_000 : 10_000) + i * 100 + n, e.info))
            }
        }
        return found.sorted { $0.rank < $1.rank }.map(\.info)
    }

    /// Cửa sổ thật của một app; nil nếu app không trả lời.
    private static func read(_ app: NSRunningApplication) -> [Entry]? {
        let pid = app.processIdentifier, root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.5)
        guard let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return windows.enumerated().compactMap { n, w in
            AXUIElementSetMessagingTimeout(w, 0.5)
            guard value(w, kAXRoleAttribute) as? String == kAXWindowRole else { return nil }
            let sub = value(w, kAXSubroleAttribute) as? String ?? "", title = value(w, kAXTitleAttribute) as? String ?? ""
            let r = frame(w), minimized = value(w, kAXMinimizedAttribute) as? Bool ?? false
            // Bỏ bảng nổi, cửa sổ rỗng và cửa sổ phụ trợ vô hình.
            let real = [kAXStandardWindowSubrole, kAXDialogSubrole].contains(sub) || (!title.isEmpty && sub != kAXFloatingWindowSubrole && sub != kAXSystemDialogSubrole)
            guard real, minimized || (r.width >= 60 && r.height >= 60) else { return nil }
            let name = app.localizedName ?? "App"
            return (WindowInfo(element: w, pid: pid, app: name, title: title.isEmpty ? name : title,
                               icon: IconCache.shared.icon(app.bundleURL?.path ?? name) { app.icon }, minimized: minimized, id: "\(pid)-\(CFHash(w))-\(n)"), r)
        }
    }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    static func front(_ pid: pid_t) -> FrontWindow {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.1)
        let v = value(root, kAXFocusedWindowAttribute)
        return FrontWindow(pid: pid, element: v.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }, id: "")
    }

    static func focus(_ w: WindowInfo) {
        guard let e = w.element else { return }
        let root = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(root, 1)
        if w.minimized { AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(e, kAXRaiseAction as CFString)
        // Từ macOS 14, activate() gọi từ app nền có thể bị bỏ qua, nên đặt thêm "frontmost" qua Trợ năng.
        AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: w.pid)?.activate()
    }

    /// Bấm nút đóng của chính cửa sổ, nên app vẫn hỏi lưu nếu cần.
    static func close(_ w: WindowInfo) {
        guard let e = w.element, let b = value(e, kAXCloseButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() else { return }
        AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
    }
}

/// Cửa sổ đang được dùng của app ở trước.
struct FrontWindow: @unchecked Sendable { let pid: pid_t, element: AXUIElement?, id: String }

enum SwitcherStyle: String { case icons, titles }

@MainActor
final class Switcher: ObservableObject {
    @Published private(set) var windows: [WindowInfo] = []
    @Published private(set) var selected = 0
    @Published private(set) var visible = false          // đang giữ Command
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var altTabRunning = false
    @Published var style = SwitcherStyle(rawValue: UserDefaults.standard.string(forKey: "switcher") ?? "") ?? .icons {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: "switcher") }
    }
    var changed: () -> Void = {}
    var collapse: () -> Void = {}   // thu mọi khung lại ngay trước khi chuyển cửa sổ
    var load: @Sendable ([NSRunningApplication]) -> [WindowInfo] = { WindowList.load($0) }      // bản thử thay bằng danh sách giả
    var focus: @Sendable (WindowInfo) -> Void = { WindowList.focus($0) }

    private let queue = DispatchQueue(label: "batonbar.windows", qos: .userInteractive)
    private let actions = DispatchQueue(label: "batonbar.focus", qos: .userInteractive)   // không phải xếp hàng sau việc liệt kê
    var front: @Sendable (pid_t) -> FrontWindow = { WindowList.front($0) }
    private let keys = CommandTab()
    private var recent: [FrontWindow] = []       // cửa sổ vừa dùng, mới nhất đứng đầu
    private var settling = Date.distantPast      // vừa chuyển xong: macOS có thể vẫn báo cửa sổ cũ
    private var watch: NSObjectProtocol?
    private var session = 0, holding = false, ready = false, waited = false, steps = 0

    init() {
        watch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordFront() }
        }
        keys.handler = { [weak self] k in DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(k) } } }
    }

    #if DEBUG
    static var fakeTrust = false
    #endif

    /// Gọi mỗi giây: nhận hay trả phím tùy quyền và AltTab.
    func tick() {
        #if DEBUG
        let t = Self.fakeTrust || AXIsProcessTrusted()
        #else
        let t = AXIsProcessTrusted()
        #endif
        let alt = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.lwouis.alt-tab-macos").isEmpty
        if t != trusted { trusted = t; if t { refresh() } }
        if alt != altTabRunning { altTabRunning = alt }
        recordFront()   // bắt cả lúc đổi cửa sổ trong cùng một app
        keys.set(enabled: t && !alt)
        if holding, !t || alt { handle(.cancel) }   // mất quyền hoặc AltTab vừa mở giữa lúc đang chọn
        // Lỡ mất sự kiện thả phím thì không để khung treo mãi.
        if holding, keys.isOn, !NSEvent.modifierFlags.contains(.command) { handle(.cancel) }
    }

    /// Đưa BatonBar vào danh sách rồi mở trang Trợ năng; người dùng tự bật quyền ở đó.
    func askPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        // Hộp hỏi của macOS không phải lần nào cũng hiện, nên luôn mở thẳng trang cài đặt.
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static func same(_ a: AXUIElement?, _ aid: String, _ b: AXUIElement?, _ bid: String) -> Bool {
        if let a, let b { return CFEqual(a, b) }
        return a == nil && b == nil && !aid.isEmpty && aid == bid
    }
    private func note(_ f: FrontWindow) {
        guard f.element != nil || !f.id.isEmpty else { return }
        recent.removeAll { Self.same($0.element, $0.id, f.element, f.id) }
        recent.insert(f, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }
    private var frontPid: pid_t? {
        NSWorkspace.shared.frontmostApplication.flatMap { $0.activationPolicy == .regular ? $0.processIdentifier : nil }
    }
    private func recordFront() {
        guard trusted, !holding, Date() > settling, let pid = frontPid else { return }
        let front = self.front
        queue.async { [weak self] in
            let f = front(pid)
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, !self.holding, Date() > self.settling { self.note(f) } } }
        }
    }
    /// Xếp theo lần dùng gần nhất như Alt + Tab trên Windows; chưa dùng thì giữ thứ tự sẵn có, thu nhỏ đứng cuối.
    private func ordered(_ list: [WindowInfo]) -> [WindowInfo] {
        list.enumerated().map { i, w in
            (w, (w.minimized ? 100_000 : 0) + (recent.firstIndex { Self.same($0.element, $0.id, w.element, w.id) } ?? 1_000 + i))
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }
    /// Trả danh sách đã xếp, và vị trí cửa sổ đang dùng (-1 nếu app ở trước không có cửa sổ nào).
    private func arrange(_ list: [WindowInfo], _ f: FrontWindow?) -> ([WindowInfo], Int) {
        guard let f, Date() > settling else { return (ordered(list), 0) }
        if let w = list.first(where: { Self.same($0.element, $0.id, f.element, f.id) }) ?? ordered(list).first(where: { $0.pid == f.pid }) {
            note(FrontWindow(pid: w.pid, element: w.element, id: w.id))
            return (ordered(list), 0)
        }
        return (ordered(list), -1)
    }

    private func fetch(_ done: @escaping @MainActor @Sendable ([WindowInfo], FrontWindow?) -> Void) {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }, load = self.load, front = self.front, pid = frontPid
        queue.async { let f = pid.map(front), list = load(apps); DispatchQueue.main.async { MainActor.assumeIsolated { done(list, f) } } }
    }

    func refresh() {
        guard trusted, !holding else { return }
        fetch { [weak self] raw, f in
            guard let self, !self.holding else { return }
            let list = self.arrange(raw, f).0
            if self.windows.map({ "\($0.id)\($0.title)\($0.minimized)" }) != list.map({ "\($0.id)\($0.title)\($0.minimized)" }) { self.windows = list }
            self.selected = min(self.selected, max(list.count - 1, 0))
        }
    }

    enum Key { case next, previous, commit, cancel, close }

    func handle(_ k: Key) {
        switch k {
        case .next, .previous:
            let d = k == .next ? 1 : -1
            if holding { ready ? move(d) : (steps += d); return }
            session += 1; holding = true; ready = false; waited = false; steps = d
            let mine = session
            fetch { [weak self] raw, f in
                guard let self, self.session == mine else { return }
                let (list, now) = self.arrange(raw, f)
                self.windows = list; self.selected = self.steps > 0 ? now : 0; self.ready = true
                self.move(self.steps)
                self.holding ? self.show() : self.choose()   // có thể đã thả Command trước khi có danh sách
            }
            // Bấm nhanh rồi thả thì chuyển luôn, không cần bung khung.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
                MainActor.assumeIsolated { if let self, self.session == mine { self.waited = true; self.show() } }
            }
        case .commit:
            guard holding else { return }
            holding = false
            hide()   // thả phím là khung đóng ngay, không đợi danh sách hay app kia
            if ready { choose() }
        case .cancel: end()
        case .close: if ready, windows.indices.contains(selected) { close(windows[selected]) }
        }
    }

    private func move(_ d: Int) {
        guard !windows.isEmpty else { return }
        selected = ((selected + d) % windows.count + windows.count) % windows.count
    }
    private func choose() {
        let target = windows.indices.contains(selected) ? windows[selected] : nil
        end()
        if let target { activate(target) }
    }
    private func end() {
        session += 1; holding = false; ready = false; keys.endSession()
        hide()
    }
    private func show() { if holding, ready, waited, !visible { visible = true; changed() } }
    private func hide() { if visible { visible = false; changed() } }

    func activate(_ w: WindowInfo) {
        if holding { end() }
        note(FrontWindow(pid: w.pid, element: w.element, id: w.id))
        settling = Date().addingTimeInterval(0.9)
        collapse()
        let focus = self.focus
        // Chờ vài khung hình để bản đã thu nhỏ kịp lên màn hình rồi mới chuyển.
        actions.asyncAfter(deadline: .now() + 0.04) { focus(w) }
    }
    func close(_ w: WindowInfo) {
        actions.async { WindowList.close(w) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.holding {
                    let mine = self.session
                    self.fetch { [weak self] raw, _ in
                        guard let self, self.session == mine else { return }
                        let list = self.ordered(raw)
                        self.windows = list; self.selected = min(self.selected, max(list.count - 1, 0))
                    }
                } else { self.refresh() }
            }
        }
    }
    func highlight(_ i: Int) { if selected != i { selected = i } }
}

/// Chặn Command + Tab trước khi macOS xử lý. Chạy ở luồng riêng để app bận cũng không làm chậm bàn phím.
/// Chỉ so mã phím, không ghi lại hay gửi đi phím nào.
final class CommandTab: @unchecked Sendable {
    var handler: @Sendable (Switcher.Key) -> Void = { _ in }
    private let lock = NSLock()
    private var active = false, wanted = false
    private var tap: CFMachPort?, loop: CFRunLoop?

    @MainActor var isOn: Bool { wanted }
    func endSession() { lock.lock(); active = false; lock.unlock() }

    @MainActor func set(enabled: Bool) {
        if enabled, wanted {
            // macOS có thể ngắt bộ nhận phím mà không báo.
            lock.lock(); let t = tap; lock.unlock()
            guard let t, !CGEvent.tapIsEnabled(tap: t) else { return }
            CGEvent.tapEnable(tap: t, enable: true)
            if CGEvent.tapIsEnabled(tap: t) { return }
            set(enabled: false)   // không bật lại được thì dựng cái mới
        }
        guard enabled != wanted else { return }
        if !enabled {
            wanted = false; endSession()
            lock.lock(); let oldTap = tap, oldLoop = loop; tap = nil; loop = nil; lock.unlock()
            if let oldTap { CGEvent.tapEnable(tap: oldTap, enable: false); CFMachPortInvalidate(oldTap) }
            if let oldLoop { CFRunLoopStop(oldLoop) }
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.flagsChanged.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, me in
            Unmanaged<CommandTab>.fromOpaque(me!).takeUnretainedValue().receive(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }   // chưa có quyền; tick sau thử lại
        wanted = true
        lock.lock(); tap = t; lock.unlock()
        nonisolated(unsafe) let source = CFMachPortCreateRunLoopSource(nil, t, 0)
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let mine = CFRunLoopGetCurrent()
            lock.lock(); loop = mine; lock.unlock()
            CFRunLoopAddSource(mine, source, .commonModes)
            started.signal()
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start(); started.wait()
    }

    /// Trả true nếu nuốt phím này.
    func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); let current = tap, wasActive = active; active = false; lock.unlock()
            if let current { CGEvent.tapEnable(tap: current, enable: true) }
            if wasActive { handler(.cancel) }   // có thể đã lỡ mất lúc thả Command
            return false
        }
        let flags = event.flags
        lock.lock(); defer { lock.unlock() }
        if type == .flagsChanged {
            if active && !flags.contains(.maskCommand) { active = false; handler(.commit) }
            return false
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == 48, flags.contains(.maskCommand), flags.isDisjoint(with: [.maskControl, .maskAlternate]) {
            active = true
            handler(flags.contains(.maskShift) ? .previous : .next)
            return true
        }
        guard active else { return false }
        switch code {
        case 53: active = false; handler(.cancel)           // Esc
        case 123, 126: handler(.previous)                   // mũi tên trái, lên
        case 124, 125: handler(.next)                       // mũi tên phải, xuống
        case 13: if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { handler(.close) }   // W
        default: break
        }
        return true
    }
}
