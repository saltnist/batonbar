#if DEBUG
import AppKit

/// Chỉ có trong bản thử: đọc lệnh từ stdin. "snap <file>", "click <x> <y>" (tính từ góc trên trái), "key" giả phím tắt, "mouse <x> <y>" giả vị trí chuột trên màn hình, "pill" thêm khung kiểu màn hình ngoài.
@MainActor
func startDebugConsole(_ d: AppDelegate) {
    Thread.detachNewThread {
        while let line = readLine() {
            let a = line.split(separator: " ").map { $0.removingPercentEncoding ?? String($0) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let w = d.windows.last!, v = w.panel.contentView!
                switch a[0] {
                case "snap":
                    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[1]))
                    print("snap", Layout(model: d.model, state: w.state).mode, Layout(model: d.model, state: w.state).size, "nhận chuột", !w.panel.ignoresMouseEvents, d.model.sessions.map { "\($0.name):\($0.state)" }, "khay", d.model.tray.count, d.model.activities.map { "\($0.title):\($0.state):\($0.percent ?? -1):\($0.text)" })
                case "click":
                    let p = NSPoint(x: Double(a[1])!, y: v.bounds.height - Double(a[2])!)
                    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        w.panel.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: w.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                    }
                case "key": d.togglePinned()
                case "mouse": let p = NSPoint(x: Double(a[1])!, y: Double(a[2])!); NotchWindow.mouse = { p }; d.updateMouse()
                case "pill": d.windows.append(NotchWindow(screen: w.screen, model: d.model, forceFloating: true))
                case "drag": DragWatch.override = a[1] == "1"; d.updateMouse()
                case "drop": w.dropped(a[1...].map { $0.hasPrefix("http") ? URL(string: $0)! : URL(fileURLWithPath: $0) })
                case "send": d.model.send(a[1] == "move" ? .move : .copy, to: URL(fileURLWithPath: a[2]))
                case "do": ["nen": d.model.compressTray, "tach": d.model.cutoutTray][a[1]]!()
                case "cancel": d.model.activities.compactMap(\.cancel).forEach { $0.set() }
                case "get":
                    // "tên lựa chọn" cho link đầu tiên, "tên:all" cho mọi link
                    let part = a[1].split(separator: ":").map(String.init)
                    for item in d.model.tray.filter(\.isLink).prefix(part.count > 1 ? 99 : 1) {
                        if case let .ready(m)? = item.media, let o = (m.videos + m.audios).first(where: { $0.id == part[0] }) { d.model.download(item, o) }
                        else { print("KHÔNG CÓ", a[1], item.media as Any) }
                    }
                case "media": for i in d.model.tray { if case let .ready(m)? = i.media { print("media", m.title, m.duration, m.videos.map { "\($0.id)=\($0.bytes ?? 0)\($0.converts ? "↻" : "")" }, m.audios.map(\.id), m.firstOfList) } else { print("media", i.name, i.media as Any) } }
                case "sw":
                    let sw = d.model.switcher
                    switch a[1] {
                    case "fake":
                        Switcher.fakeTrust = true; sw.tick()
                        let n = Int(a[2])!, apps = ["Safari", "Finder", "Notes", "TextEdit", "Google Chrome"]
                        sw.load = { _ in (0..<n).map { i in
                            let app = apps[(i / 2) % 5], path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ["com.apple.Safari", "com.apple.finder", "com.apple.Notes", "com.apple.TextEdit", "com.google.Chrome"][(i / 2) % 5])?.path ?? "/"
                            return WindowInfo(element: nil, pid: 1, app: app, title: "\(app) cửa sổ \(i + 1)", icon: IconCache.shared.icon(path) { NSWorkspace.shared.icon(forFile: path) }, minimized: i % 5 == 4, id: "\(i)") } }
                        sw.focus = { print("CHUYỂN TỚI", $0.title); fflush(stdout) }
                    case "world":   // giả lập máy thật: chuyển xong thì 0,5 giây sau macOS mới báo cửa sổ mới
                        final class World: @unchecked Sendable { var front = "0" }
                        let world = World()
                        d.world = { world.front = $0 }
                        sw.front = { FrontWindow(pid: $0, element: nil, id: world.front) }
                        sw.focus = { w in
                            print("TỚI", Int(w.id)! + 1); fflush(stdout)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { world.front = w.id }
                        }
                    case "use": d.world(a[2])   // người dùng tự bấm chuột sang cửa sổ khác
                    case "height":   // chiều cao mảng đen thật sự đang vẽ, đúng lúc chuyển cửa sổ
                        let w = d.windows[0], name = a[2]
                        sw.focus = { _ in DispatchQueue.main.sync { MainActor.assumeIsolated {
                            let v = w.panel.contentView!, rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                            v.cacheDisplay(in: v.bounds, to: rep)
                            let x = rep.pixelsWide / 2, k = Double(rep.pixelsHigh) / v.bounds.height
                            var y = 0; while y < rep.pixelsHigh, (rep.colorAt(x: x + 170, y: y)?.alphaComponent ?? 0) > 0.5 || (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { y += 1 }
                            print("CAO", name, Int(Double(y) / k), "pt"); fflush(stdout)
                        } } }
                    case "slow":
                        let old = sw.load, wait = Double(a[2])!
                        sw.load = { x in Thread.sleep(forTimeInterval: wait); return old(x) }
                    case "time":   // thả phím rồi đo tới lúc khung đóng hẳn
                        let w = d.windows[0], t0 = CACurrentMediaTime(), name = a[2]
                        sw.focus = { _ in print("CHUYỂN", name, Int((CACurrentMediaTime() - t0) * 1000), "ms"); fflush(stdout) }
                        sw.handle(.commit)
                        Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { t in MainActor.assumeIsolated {
                            let m = Layout(model: d.model, state: w.state).mode, ms = Int((CACurrentMediaTime() - t0) * 1000)
                            if m == .hidden || m == .compact || ms > 3000 { t.invalidate(); print("ĐÓNG", name, ms > 3000 ? "KHÔNG đóng sau 3000" : "\(ms)", "ms"); fflush(stdout) }
                        } }
                    case "next": sw.handle(.next)
                    case "prev": sw.handle(.previous)
                    case "go": sw.handle(.commit)
                    case "esc": sw.handle(.cancel)
                    default: sw.style = SwitcherStyle(rawValue: a[1])!
                    }
                case "meter": a[1] == "start" ? FrameMeter.shared.start(v) : FrameMeter.shared.stop(a[1])
                case "hover": d.model.switcher.highlight(Int(a[1])!)
                case "settab": d.model.tab = Tab(rawValue: a[1])!   // đổi tab mà không giành bàn phím
                case "force": Hover.forced = a[1] == "1"; d.model.objectWillChange.send()
                case "menu": d.model.menu.toggle()
                case "hud": d.model.hud.show(.init(kind: a[1] == "sang" ? .brightness : .volume, value: Float(a[2])!, muted: a.count > 3, top: Float(a[2])! > 1 ? 2 : 1))
                case "tab": d.model.select(Tab(rawValue: a[1])!)
                case "disk": d.model.updateDisks([DiskWarning(id: "/", name: "Macintosh HD", free: Int64(a[1])!, critical: a[2] == "1")])
                case "type":
                    for ch in a[1] { w.panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.panel.windowNumber,
                        context: nil, characters: String(ch), charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: ch == "\u{1b}" ? 53 : 0)!) }
                case "cmd": _ = w.panel.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                        windowNumber: w.panel.windowNumber, context: nil, characters: a[1], charactersIgnoringModifiers: a[1], isARepeat: false, keyCode: 0)!)
                case "state": print("state", Layout(model: d.model, state: w.state).mode, "phím:", w.panel.isKeyWindow, "gõ:", d.model.editing, "ghi chú:", d.model.notes.text.debugDescription,
                        "clip:", d.model.clipboard.clips.map { "\($0.kind)|\($0.text.prefix(20))" }, "khay:", d.model.tray.count)
                case "clip":
                    let b = Clipboard.board; b.clearContents(); b.setString(a[2], forType: .string)
                    if a[1] == "secret" { b.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
                case "clipon": Clipboard.board = NSPasteboard.withUniqueName(); d.model.clipboard.toggle()
                case "names": print("names", d.model.sessions.map { "\($0.source)|\($0.name)|\($0.titled)|\($0.folder)" })
                case "clear": d.model.tray = []
                case "awake":
                    let f = d.model.awake.device as! FakePower
                    switch a[1] {
                    case "toggle": d.model.awake.toggle()
                    case "next": d.model.awake.nextDisplay()
                    case "bat": f.battery = Int(a[2])!  < 0 ? nil : Int(a[2])!
                    case "idle": f.idle = Double(a[2])!
                    case "film": f.displayWanted = a[2] == "1"
                    case "ngu": f.sleptByLid = a[2] == "1"; d.model.awake.woke()
                    case "cham": f.slow = a[2] == "1"
                    case "xong": f.flush()
                    case "rule": f.rule = a[2] == "1"
                    case "ngoai": f.sleepForbidden = a[2] == "1"
                    case "khoa": f.locked = a[2] == "1"
                    case "tick": for _ in 0..<Int(a[2])! { d.model.awake.tick() }
                    default: break
                    }
                    print("awake", a[1...].joined(separator: " "), "→ bật", d.model.awake.on, "| màn", d.model.awake.displayLabel, "|", f.state, "| cờ", UserDefaults.standard.bool(forKey: "awakeHeld"), "nợ", UserDefaults.standard.bool(forKey: "awakeForbid"), "|", d.model.toast?.title ?? "-")
                case "login": if a.count > 1 { d.model.toggleLogin() }; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { print("login", LoginItem.on, d.model.atLogin, d.model.problem ?? "-") }
                case "airdrop": d.model.airDropTray()
                case "ocr": if a.count > 1 { print("ocr clipboard", d.model.readClipboardImage()) } else { d.model.readTray() }
                case "img": let b = Clipboard.board; b.clearContents(); b.setData(try! Data(contentsOf: URL(fileURLWithPath: a[1])), forType: .png)
                case "board": print("board", Clipboard.board.string(forType: .string).debugDescription, "lịch sử", d.model.clipboard.clips.count)
                case "limit": Model.backgroundLimit = Double(a[1])!
                case "paths": d.model.copyTrayPaths(); print("paths", Clipboard.board.string(forType: .string).debugDescription, d.model.pathsCopied, "lịch sử", d.model.clipboard.clips.count)
                case "shown": print("shown", a.count > 1 ? a[1] : "", d.model.shown.map { "\($0.source)|\($0.id)|\($0.state)" }.sorted(), Layout(model: d.model, state: w.state).mode, "duyệt", d.model.approvals.map(\.source))
                case "duyet":
                    if a.count > 1, let x = d.model.approvals.first { d.model.decide(x, a[1]) }
                    print("duyet", d.model.approvals.map { "\($0.source):\($0.truncated)" })
                case "ss": for s in d.model.sessions { print("ss", s.id, s.state, "|\(s.detail)|", s.artifact?.lastPathComponent ?? "-", s.background != nil) }
                case "xdr":
                    let x = d.model.xdr, p = x.panel as! FakePanel
                    switch a[1] {
                    case "toggle": x.toggle()
                    case "key": _ = LevelHUDTest.keys.handle(code: a[2] == "up" ? 2 : 3, down: true, flags: []); _ = LevelHUDTest.keys.handle(code: a[2] == "up" ? 2 : 3, down: false, flags: [])
                    case "limit": p.limit = Float(a[2])!
                    case "reset": p.current = 1; p.isOpen = false   // như màn hình vừa ngủ dậy
                    case "taken": p.taken = a[2] == "1"
                    case "bat": (d.model.awake.device as! FakePower).battery = Int(a[2])! < 0 ? nil : Int(a[2])!
                    default: break
                    }
                    print("xdr", a[1...].joined(separator: " "), "→ bật", x.on, "| mức", ExtraLight.shared.value, "| hệ số", x.factor, "màn", p.current, "| mở", p.isOpen, "| nền", p.brightness ?? -1, "|", d.model.toast?.title ?? "-", d.model.toast?.text ?? "")
                case "pj":   // pj ghep <tên> <app>=<mã>…, pj xoa, pj mo <thư mục ảnh>
                    let ps = d.model.projects
                    switch a[1] {
                    case "ghep":
                        var p = ps.list.first { $0.named(a[2]) } ?? Project(name: Project.clean(a[2]))
                        for x in a[3...] { let k = x.components(separatedBy: "="); p.chats[k[0]] = .init(session: k[1], name: k.count > 2 ? k[2] : "ô " + k[0]) }
                        ps.save(p)
                    case "ten": d.model.projectWindow?.form.field.stringValue = a[2]
                    case "luu": d.model.projectWindow?.save(); print("cửa sổ", d.model.projectWindow == nil ? "đóng" : "mở")
                    case "huy": d.model.projectWindow?.cancel(); print("cửa sổ", d.model.projectWindow == nil ? "đóng" : "mở")
                    case "hien": d.model.projectWindow?.window.alphaValue = 0; d.model.projectWindow?.window.ignoresMouseEvents = true; d.model.projectWindow?.window.orderFront(nil)   // trong suốt, để không hiện lên màn hình người dùng
                       ; print("modal", NSApp.modalWindow != nil)
                    case "xoa": if let p = ps.list.first { ps.remove(p.id) }
                    case "mo", "sua":
                        ProjectForm.shown = { f in
                            let v = d.model.projectWindow!.window.contentView!; d.model.projectWindow!.window.appearance = NSAppearance(named: .aqua); v.layoutSubtreeIfNeeded()
                            let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: r)
                            try? r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
                            let (p, why) = f.result(ps.list); print("form", p.map { "\($0.name) \($0.chats.map { "\($0.key)=\($0.value.name)" }.sorted())" } ?? "lỗi: " + why); fflush(stdout)
                        }
                        d.model.editProject(a[1] == "sua" ? ps.list.first : nil)
                    default: break
                    }
                    print("pj", a[1], ps.list.map { "\($0.name): \($0.chats.map { "\($0.key)=\($0.value.name)" }.sorted())" })
                case "guide": print("guide", Ticket.guide(project: d.model.projects.of(session: a[1])?.name).contains("du-an: "))
                case "han": Model.waitLimit = Double(a[1])!
                case "tk":
                    if let t = d.model.tickets.list.first(where: { a.count < 3 || $0.title == a[2] }) { if a[1] == "huy" { d.model.cancelWait(t) } else if a[1] == "now" { d.model.sendNow(t) } else if a[1] == "hand" { d.model.hand(t) } else if a[1] == "drop" { d.model.tickets.finish(t) } }
                    print("tk", a[1], d.model.tickets.list.map(\.title), "vào:", d.model.tickets.list.compactMap { t in d.model.tickets.chats[t.id].map { "\(t.title)>\($0.app)=\($0.name)\($0.fixed ? "*" : "")" } }.sorted(), "chờ", d.model.tickets.sending.count, "giữ", d.model.tickets.waiting.values.map { "\($0.ticket.title)\($0.ending ? "!" : "")" }, "sổ", d.model.tickets.sent.count, Layout(model: d.model, state: w.state).mode, "| báo:", d.model.toast.map { "\($0.title): \($0.text) [\($0.ticket != nil)]" } ?? "-", "| bảng:", Clipboard.board.string(forType: .string) ?? "-")
                case "rw":
                    let r = d.model.rewind
                    switch a[1] {
                    case "add": r.add(URL(fileURLWithPath: a[2]))
                    case "page": r.show(a[2] == "turns" ? .turns : a[2] == "folders" ? .folders : .turn(r.turns[Int(a[2])!].id))
                    case "put": if case let .turn(id) = r.page, let t = r.turns.first(where: { $0.id == id }) { r.restore(t, t.changes[Int(a[2])!]) }
                    case "clear": r.clear()
                    case "all": if case let .turn(id) = r.page, let t = r.turns.first(where: { $0.id == id }) { r.restoreAll(t) }
                    case "diff": if case let .turn(id) = r.page, let t = r.turns.first(where: { $0.id == id }) { r.diff(t, t.changes[Int(a[2])!]) { print("đóng khung"); d.model.closePanels() } }
                    case "shot":
                        guard let v = NSApp.windows.first(where: { $0 is DiffWindow && $0.isVisible })?.contentView else { print("KHÔNG CÓ CỬA SỔ"); break }
                        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
                    default: break
                    }
                    print("rw", r.folders.map { ($0 as NSString).lastPathComponent }, r.problem ?? "-", r.turns.map { "\($0.source)|\($0.summary)|\($0.end != nil)|\($0.overlap)" }, r.status.map { "\($0.key)=\($0.value)" }.sorted(), "| báo:", d.model.toast.map { "\($0.title): \($0.text)" } ?? "-")
                case "quit": NSApp.terminate(nil)
                default: break
                }
                fflush(stdout)
            } }
        }
    }
}
#endif
#if DEBUG
/// Bản thử không được giữ máy thật thức hay tắt màn hình thật.
@MainActor
final class FakePower: PowerDevice {
    var s = false, d = false, l = false, offs = 0
    func hold(system on: Bool) { s = on }
    func hold(display on: Bool) { d = on }
    var sleptByLid = false, locked = false, lids = 0
    func hold(lid on: Bool) { l = on; lids += 1 }
    func displayOff() { offs += 1 }
    var sleepForbidden = false, rule = true   // rule: máy có quy tắc sudo
    var slow = false, queued: [Bool] = []   // slow: lệnh sudo chạy chậm, chỉ xong khi có lệnh "xong" hoặc khi phải chờ
    var settled: Bool { queued.isEmpty }
    func flush() { for on in queued where rule { sleepForbidden = on }; queued = [] }
    func forbidSleep(_ on: Bool, wait: Bool) { queued.append(on); if wait || !slow { flush() } }
    var displayWanted = false, idle: TimeInterval = 0, battery: Int?
    var state: String { "thức \(s) nắp \(l) giữ màn \(d) tắt màn \(offs) lần, đặt nắp \(lids) lần, cấm ngủ \(sleepForbidden)" }
}
#endif

#if DEBUG
/// Đo khoảng cách giữa các khung hình trên luồng chính.
@MainActor final class FrameMeter: NSObject {
    static let shared = FrameMeter()
    private var link: CADisplayLink?, last = 0.0, gaps: [Double] = []
    func start(_ v: NSView) { gaps = []; last = 0; link = v.displayLink(target: self, selector: #selector(step)); link?.add(to: .main, forMode: .common) }
    @objc func step(_ l: CADisplayLink) { let n = CACurrentMediaTime(); if last > 0 { gaps.append((n - last) * 1000) }; last = n }
    func stop(_ name: String) {
        link?.invalidate(); let s = gaps.sorted(); guard s.count > 5 else { print("ĐO", name, "thiếu khung", s.count); return }
        let base = s[s.count / 2]
        print("ĐO", name, "| khung", s.count, "| thường \(String(format: "%.1f", base))ms | p95 \(String(format: "%.1f", s[s.count * 95 / 100])) | tệ nhất \(String(format: "%.1f", s.last!)) | trễ:", s.filter { $0 > base * 1.6 }.count)
    }
}
#endif

#if DEBUG
/// Phím độ sáng giả, đi qua đúng phần tính nấc của bản thật.
struct FakeLevels: LevelDevice {
    static let box = Box(); final class Box: @unchecked Sendable { var base: Float = 1 }
    func top(_ k: LevelHUD.Kind) -> Float { ExtraLight.shared.top }
    func read(_ k: LevelHUD.Kind) -> (value: Float, muted: Bool)? { let e = ExtraLight.shared.value; return (e > 0 ? 1 + e : Self.box.base, false) }
    func write(_ k: LevelHUD.Kind, _ v: Float, muted: Bool) { Self.box.base = min(v, 1); ExtraLight.shared.set(v - 1) }
}
enum LevelHUDTest { static let keys: MediaKeys = { let k = MediaKeys(device: FakeLevels()); k.changed = { print("HUD", $0.value, "/", $0.top) }; return k }() }
#endif
