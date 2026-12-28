import AppKit
import SwiftUI

/// Link web trong một đoạn chữ, nếu cả đoạn chỉ là một link.
func webLink(_ s: String) -> URL? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.contains(where: \.isWhitespace), let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return nil }
    return u
}

struct TrayItem: Identifiable, Equatable {
    let url: URL
    let icon: NSImage
    var size: Int64?
    var id: URL { url }
    var isLink: Bool { !url.isFileURL }
    var media: MediaState?   // chỉ có ở link
    var name: String {
        if case let .ready(m)? = media { return m.title }
        return isLink ? url.absoluteString : url.lastPathComponent
    }
}

enum Pick { case copy, move }

/// Việc dừng giữa chừng, kèm lời giải thích chính xác phần nào đã xong.
struct JobStopped: Error { let text: String, cancelled: Bool; var vanish = false }

private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

extension Model {
    static let diskQueue = serial("disk"), toolQueue = serial("tool"), netQueue = serial("net")
    static let cloudQueue = DispatchQueue(label: "batonbar.cloud", qos: .utility, attributes: .concurrent)   // chỉ chờ, không chặn việc chép tiếp theo
    static let readQueue = serial("read")
    private static func serial(_ name: String) -> DispatchQueue { DispatchQueue(label: "batonbar." + name, qos: .userInitiated) }

    func addToTray(_ urls: [URL]) {
        for url in urls where !tray.contains(where: { $0.url == url }) {
            guard url.isFileURL ? FileManager.default.fileExists(atPath: url.path) : ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            let icon = url.isFileURL ? NSWorkspace.shared.icon(forFile: url.path) : NSImage(systemSymbolName: "link", accessibilityDescription: nil)!
            tray.append(TrayItem(url: url, icon: icon))
            guard url.isFileURL else { probe(url); continue }
            Task.detached {   // thư mục lớn có thể đếm lâu
                let size = try? Transfer.size(url)
                await MainActor.run { if let i = self.tray.firstIndex(where: { $0.url == url }) { self.tray[i].size = size } }
            }
        }
    }

    var recentFolders: [URL] {
        (UserDefaults.standard.stringArray(forKey: "folders") ?? []).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func chooseFolder(_ pick: Pick) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = pick == .move ? "Chuyển vào đây" : "Chép vào đây"
        panel.directoryURL = tray.first { !$0.isLink }?.url.deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] r in
            MainActor.assumeIsolated { if r == .OK, let u = panel.url { self?.send(pick, to: u) } }
        }
    }

    func send(_ pick: Pick, to folder: URL) {
        picking = nil
        let files = tray.filter { !$0.isLink }.map(\.url)
        guard !files.isEmpty else { return }
        let kept = recentFolders.map(\.path).filter { $0 != folder.path }
        UserDefaults.standard.set(Array(([folder.path] + kept).prefix(4)), forKey: "folders")
        let what = files.count == 1 ? files[0].lastPathComponent : "\(files.count) mục"
        job("\(pick == .move ? "Chuyển" : "Chép") \(what)", "folder.fill", Self.diskQueue) { cancel, report in
            let ok = Finished()
            // Dời file trong cùng một đám mây thì không phải tải lên lại.
            let alreadyUp = pick == .move && files.allSatisfy { Transfer.sameCloud($0, folder) }
            let made: [URL]
            do { made = try Transfer.run(files, to: folder, move: pick == .move, cancel: cancel, completed: { ok.add($0) }) { report($0, $1) } }
            catch {
                // Mục đã xong thì bỏ khỏi khay; mục chưa xong ở lại để thử tiếp.
                let gone = ok.all, stopped = error is CancellationError, verb = pick == .move ? "chuyển" : "chép"
                DispatchQueue.main.async { MainActor.assumeIsolated { self.tray.removeAll { gone.contains($0.url) } } }
                if gone.isEmpty { throw stopped ? JobStopped(text: "Đã hủy, chưa \(verb) mục nào", cancelled: true) : error }
                throw JobStopped(text: "Đã \(verb) \(gone.count)/\(files.count) mục, còn lại vẫn ở chỗ cũ" + (stopped ? "" : ". \(error.localizedDescription)"), cancelled: stopped)
            }
            // Chép vào thư mục đám mây chỉ là bước đầu; app đám mây còn tự tải lên sau đó.
            let uploads = Transfer.isCloud(folder) && !alreadyUp
            if uploads { DispatchQueue.main.async { MainActor.assumeIsolated { self.watchUpload(made, what, CloudUpload.name(folder)) } } }
            return ("Đã \(pick == .move ? "chuyển" : "chép") tới \(folder.lastPathComponent)" + (uploads ? ", đang chờ tải lên mạng" : ""), made)
        } done: { [weak self] in self?.tray.removeAll { files.contains($0.url) } }
    }

    private func watchUpload(_ made: [URL], _ what: String, _ cloud: String) {
        job("Tải lên \(what)", "icloud.and.arrow.up.fill", Self.cloudQueue, cancelLabel: "Thôi theo dõi", awake: false) { cancel, report in
            (try CloudUpload.wait(made, name: cloud, cancel: cancel, report: report), made)
        }
    }

    func airDropTray() {
        let files = tray.filter { !$0.isLink }.map(\.url)
        closePanels()   // khung nằm trên mọi cửa sổ, sẽ che bảng chọn thiết bị
        if !AirDrop.shared.send(files) { show(Toast(symbol: "exclamationmark.triangle.fill", good: false, title: "AirDrop", text: "Không gửi được, hãy bật Wi-Fi và Bluetooth")) }
    }

    func readTray() {
        let images = tray.map(\.url).filter { $0.isFileURL && Tools.isImage($0) }
        read(images.count == 1 ? images[0].lastPathComponent : "\(images.count) ảnh") { try images.map { try Tools.image($0) } }
    }

    /// Ảnh vừa chụp bằng Control + Shift + Command + 4. Trả false khi clipboard không có ảnh.
    func readClipboardImage() -> Bool {
        guard let image = clipboard.image() else { return false }
        read("ảnh vừa chụp") { [image] }
        return true
    }

    private func read(_ what: String, _ images: @escaping @Sendable () throws -> [CGImage]) {
        let before = Clipboard.board.changeCount
        tab = .home   // để thấy tiến độ
        job("Lấy chữ từ \(what)", "text.viewfinder", Self.readQueue) { cancel, report in
            report("Đang đọc, lần đầu có thể mất khoảng 1 phút", nil)
            let text = try images().map { try Tools.text(in: $0, cancel) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if cancel.isSet { throw CancellationError() }
            guard !text.isEmpty else { throw TransferError("Không thấy chữ trong ảnh") }
            // Hỏi lại ngay trên luồng chính: người dùng có thể vừa bấm hủy.
            let kept = DispatchQueue.main.sync { MainActor.assumeIsolated { cancel.isSet ? nil : self.clipboard.deliver(text, before) } }
            guard let kept else { throw CancellationError() }
            return (kept ? "Đã chép, dán bằng Command + V" : "Bạn vừa chép thứ khác, chữ nằm trong tab Clipboard", [])
        }
    }

    func compressTray() {
        for u in tray.map(\.url) where u.isFileURL && (Tools.isVideo(u) || Tools.isImage(u)) {
            job("Nén \(u.lastPathComponent)", "arrow.down.right.and.arrow.up.left", Self.toolQueue) { cancel, report in
                let made = try Tools.compress(u, cancel: cancel, report: report)
                let f = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                return ("\(f(try Transfer.size(u))) → \(f(try Transfer.size(made)))", [made])
            }
        }
    }

    func cutoutTray() {
        for u in tray.map(\.url) where u.isFileURL && Tools.isImage(u) {
            job("Tách nền \(u.lastPathComponent)", "person.crop.rectangle", Self.toolQueue) { cancel, report in
                ("Đã lưu cạnh ảnh gốc", [try Tools.cutout(u, cancel: cancel, report: report)])
            }
        }
    }

    /// Chạy một việc nền và hiện nó như một mục tiến độ có nút hủy. Bấm vào mục đã xong để mở Finder.
    func job(_ title: String, _ symbol: String, _ queue: DispatchQueue, cancelLabel: String = "Hủy", awake keepAwake: Bool = true,
                     _ work: @escaping @Sendable (CancelFlag, @escaping (String, Double?) -> Void) throws -> (String, [URL]),
                     done: @escaping @MainActor @Sendable () -> Void = {}, failed: @escaping @MainActor @Sendable () -> Void = {}) {
        let id = "job-" + UUID().uuidString, cancel = CancelFlag()
        var a = Activity(id: id)
        a.title = title; a.text = "Đang chờ"; a.symbol = symbol; a.cancel = cancel; a.cancelLabel = cancelLabel; a.queued = true
        activities.append(a)
        @Sendable func update(_ change: @escaping @MainActor @Sendable (inout Activity) -> Void) {
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let i = self.activities.firstIndex(where: { $0.id == id }) else { return }
                self.activities[i].changed = Date()
                self.activities[i].queued = false
                change(&self.activities[i])
            } }
        }
        @Sendable func finish(_ state: SessionState, _ text: String, _ made: [URL] = [], quiet: Bool = false) {
            update { a in
                a.state = state; a.text = text; a.reveal = made; a.cancel = nil
                if !quiet { self.show(Toast(symbol: state == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                            good: state == .done, title: title, text: text)) }
                if state == .done { done() } else if !quiet { failed() }
            }
        }
        queue.async {
            defer { cancel.finished = true }
            // Không cho máy ngủ giữa lúc chép file lớn.
            let awake = ProcessInfo.processInfo.beginActivity(options: keepAwake ? [.userInitiated, .idleSystemSleepDisabled] : .background, reason: title)
            defer { ProcessInfo.processInfo.endActivity(awake) }
            var last = Date.distantPast, lastText = ""
            do {
                if cancel.isSet { throw CancellationError() }
                let (text, made) = try work(cancel) { text, part in
                    guard text != lastText || Date().timeIntervalSince(last) > 0.2 else { return }
                    last = Date(); lastText = text
                    update { $0.text = text; $0.percent = part.flatMap { $0.isFinite ? Int(min(max($0, 0), 1) * 100) : nil } }
                }
                finish(.done, text, made)
            } catch let e as JobStopped where e.vanish {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.activities.removeAll { $0.id == id } } }
            } catch let e as JobStopped { finish(.failed, e.text, quiet: e.cancelled) }
            catch is CancellationError { finish(.failed, "Đã hủy", quiet: true) }
            catch { finish(.failed, error.localizedDescription) }
        }
    }
}

/// Kéo file từ khay ra ngoài. Đối tượng này sống suốt app, vì khung có thể đổi trong lúc đang kéo.
@MainActor
final class DragOut: NSObject, NSDraggingSource {
    static let shared = DragOut()
    private(set) var active = false
    var ended: () -> Void = {}
    func begin(_ items: [TrayItem], from view: NSView, event: NSEvent) {
        guard !items.isEmpty else { return }
        active = true
        let p = view.convert(event.locationInWindow, from: nil)
        view.beginDraggingSession(with: items.enumerated().map { i, item in
            let d = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            d.setDraggingFrame(NSRect(x: p.x - 16 + CGFloat(min(i, 4)) * 4, y: p.y - 16, width: 32, height: 32), contents: item.icon)
            return d
        }, event: event, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .outsideApplication ? [.copy, .move, .link, .generic] : []
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { active = false; ended() }
}

struct DragArea: NSViewRepresentable {
    let items: [TrayItem]
    final class Handle: NSView {
        var items: [TrayItem] = []
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {
            if !DragOut.shared.active { DragOut.shared.begin(items, from: self, event: event) }
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ v: Handle, context: Context) { v.items = items }
}

struct DropView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 22))
            Text("Thả vào khay").font(.system(size: 13, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.25, dash: [6, 4])))
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 14)
    }
}

struct TrayModule: NotchModule {
    let model: Model
    let id = "tray", priority = 30
    var isActive: Bool { !model.tray.isEmpty }
    private var files: [TrayItem] { model.tray.filter { !$0.isLink } }
    private var hasActions: Bool { !files.isEmpty || model.tray.count > shown.count }
    private var hasMedia: Bool { files.contains { Tools.isVideo($0.url) || Tools.isImage($0.url) } }
    private var chosen: TrayItem? { model.tray.first { $0.isLink && $0.url == model.choosing } }
    private var shown: ArraySlice<TrayItem> { model.tray.prefix(4) }

    var expandedHeight: CGFloat {
        if model.tray.isEmpty { return 44 }
        if let item = chosen { return ChooserView.height(item) }
        if let pick = model.picking { return 30 + CGFloat(model.recentFolders.count + 1) * 32 + (pick == .move ? 20 : 0) }
        return 30 + CGFloat(shown.count) * 32 + (hasActions ? 38 : 0) + (hasMedia ? 34 : 0)
    }
    var compactView: AnyView {
        AnyView(HStack(spacing: 4) {
            Image(systemName: "tray.full.fill")
            Text("\(model.tray.count)").monospacedDigit()
        }.font(.system(size: 12, weight: .semibold)))
    }
    var expandedView: AnyView {
        if model.tray.isEmpty {
            return AnyView(HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down").foregroundStyle(.secondary)
                Text("Kéo file, link video hoặc nhạc lên tai thỏ").foregroundStyle(.secondary)
                Spacer()
                paste
            }.padding(.horizontal, 10).frame(height: 44)
                .overlay(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous).strokeBorder(.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [5, 4])).allowsHitTesting(false)))
        }
        return AnyView(VStack(spacing: 0) { if let item = chosen { ChooserView(model: model, item: item) } else if let pick = model.picking { folders(pick) } else { list } })
    }

    /// Nút dán của hệ thống: người dùng tự bấm nên macOS không hỏi quyền clipboard.
    private var paste: some View {
        PasteButton(payloadType: String.self) { texts in
            let urls = texts.compactMap(webLink)
            DispatchQueue.main.async { MainActor.assumeIsolated { model.addToTray(urls); if urls.count == 1 { model.choosing = urls[0] } } }
        }.controlSize(.small).labelStyle(.titleAndIcon).buttonBorderShape(.capsule)
    }

    @ViewBuilder private var list: some View {
        HStack {
            Text("Khay").font(Theme.heading)
            if files.count > 1 {
                Label("Kéo cả \(files.count) mục", systemImage: "hand.draw").font(Theme.note).foregroundStyle(.secondary)
                    .overlay(DragArea(items: files))
            }
            Spacer()
            if !files.isEmpty { Pill(model.pathsCopied ? "Đã chép ✓" : "Chép đường dẫn", kind: .plain, height: 22) { model.copyTrayPaths() } }
            paste
            Pill("Dọn khay", kind: .plain, height: 22) { model.tray = [] }
        }.padding(.leading, 8).frame(height: 30)
        ForEach(shown) { item in
            HoverRow(height: 32) { _ in
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(nsImage: item.icon).resizable().frame(width: 18, height: 18)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let s = item.size { Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)).font(Theme.note).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
                        if item.media == .loading { Text("Đang đọc…").font(Theme.note).foregroundStyle(.secondary).fixedSize() }
                    }.overlay(DragArea(items: [item]))
                    if item.isLink { Pill("Tải…", symbol: "arrow.down", height: 22) { model.choosing = item.url } }
                    IconButton("xmark", "Bỏ khỏi khay, không xóa file", size: 20) { model.tray.removeAll { $0.id == item.id } }
                }
            }
        }
        if hasActions { HStack(spacing: 6) {
            if !files.isEmpty {
                Pill("Chép tới…", symbol: "doc.on.doc") { model.picking = .copy }
                Pill("Chuyển tới…", symbol: "folder") { model.picking = .move }
                Pill("AirDrop", symbol: "dot.radiowaves.left.and.right") { model.airDropTray() }
            }
            Spacer(minLength: 0)
            if model.tray.count > shown.count { Text("+\(model.tray.count - shown.count)").font(Theme.note).foregroundStyle(.secondary) }
        }.padding(.horizontal, 6).frame(height: 38) }
        if hasMedia { HStack(spacing: 6) {
            Pill("Nén", symbol: "arrow.down.right.and.arrow.up.left") { model.compressTray() }
            if files.contains(where: { Tools.isImage($0.url) }) {
                Pill("Tách nền", symbol: "person.crop.rectangle") { model.cutoutTray() }
                Pill("Lấy chữ", symbol: "text.viewfinder") { model.readTray() }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 6).frame(height: 34, alignment: .top) }
    }

    @ViewBuilder private func folders(_ pick: Pick) -> some View {
        HStack {
            Text("\(pick == .move ? "Chuyển" : "Chép") \(files.count) mục tới").font(Theme.heading)
            Spacer()
            Pill("Quay lại", kind: .plain, height: 22) { model.picking = nil }
        }.padding(.leading, 8).frame(height: 30)
        if pick == .move {
            Text("Project Resolve đang dùng file này sẽ báo mất media, cần Relink.").font(.system(size: 10.5))
                .foregroundStyle(.orange).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 20)
        }
        ForEach(model.recentFolders, id: \.self) { f in
            row("folder.fill", f.lastPathComponent, (f.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) { model.send(pick, to: f) }
        }
        row("folder.badge.plus", "Chọn thư mục khác…", "") { model.chooseFolder(pick) }
    }

    private func row(_ symbol: String, _ name: String, _ detail: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HoverRow(height: 32) { _ in
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                    Text(name).lineLimit(1)
                    Text(detail).font(Theme.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
            }
        }.buttonStyle(.plain)
    }
}
