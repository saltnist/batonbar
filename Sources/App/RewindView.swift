import AppKit
import SwiftUI

/// Phần giao diện của cỗ máy thời gian: thư mục được bảo vệ, danh sách lượt, và trang chi tiết để trả lại từng file.
@MainActor
final class Rewind: ObservableObject {
    enum Page: Equatable { case turns, folders, turn(String) }
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var folders = UserDefaults.standard.stringArray(forKey: "rewindFolders") ?? []
    @Published private(set) var status: [String: FileStatus] = [:]
    @Published private(set) var confirming: String?   // file cần bấm lần hai, hoặc "xoa" cho nút xóa mốc
    @Published var page = Page.turns
    @Published var problem: String?
    let store = RewindStore(root: Paths.support + "/Moc")

    init() {
        store.changed = { list in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.update(list) } } }
        store.load()
    }

    private func update(_ list: [Turn]) {
        turns = list
        if case let .turn(id) = page { list.contains { $0.id == id } ? check(id) : show(.turns) }
    }

    func show(_ p: Page) {
        page = p; problem = nil; confirming = nil; status = [:]
        if case let .turn(id) = p { check(id) }
    }

    /// File có thể vừa được sửa ở app khác, nên hỏi lại mỗi khi mở trang.
    func refresh() { if case let .turn(id) = page { check(id) } }
    private func check(_ id: String) {
        store.status(id) { s in DispatchQueue.main.async { MainActor.assumeIsolated { if self.page == .turn(id) { self.status = s } } } }
    }

    // MARK: Thư mục

    /// Lý do không nhận thư mục này, hoặc nil nếu được.
    static func refuse(_ path: String, _ existing: [String]) -> String? {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        guard path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library/") else { return "Chỉ nhận thư mục trong thư mục nhà, trên ổ máy" }
        guard path.dropFirst(home.count + 1).contains("/") else { return "Thư mục này quá rộng, hãy chọn thư mục dự án bên trong" }
        if existing.contains(path) { return "Thư mục này đã được bảo vệ" }
        if existing.contains(where: { path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }) { return "Trùng với một thư mục đã được bảo vệ" }
        var a = stat(), b = stat()
        guard stat(path, &a) == 0, stat(Paths.support, &b) == 0, a.st_mode & S_IFMT == S_IFDIR else { return "Không đọc được thư mục này" }
        return a.st_dev == b.st_dev ? nil : "Chỉ nhận thư mục trên ổ máy"
    }

    func add(_ url: URL) {
        let path = url.resolvingSymlinksInPath().path
        problem = Self.refuse(path, folders)
        guard problem == nil else { return }
        // Chụp thử trước, để không nhận một thư mục mà lượt nào cũng chụp hụt.
        store.trial(folders + [path]) { error in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let error { self.problem = "Không bảo vệ được: \(error)" }
                else if Self.refuse(path, self.folders) == nil { self.set(self.folders + [path]) }
            } }
        }
    }
    func drop(_ path: String) { set(folders.filter { $0 != path }) }
    private func set(_ f: [String]) { folders = f; UserDefaults.standard.set(f, forKey: "rewindFolders") }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.prompt = "Bảo vệ thư mục này"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] r in MainActor.assumeIsolated { if r == .OK, let u = panel.url { self?.add(u) } } }
    }

    // MARK: Hành động

    func clear() {
        guard confirming == "xoa" else { confirm("xoa"); return }
        confirming = nil; store.clear()
    }

    func restore(_ t: Turn, _ c: FileChange) {
        let force = confirming == c.path
        if status[c.path] == .changedLater && !force { confirm(c.path); return }
        confirming = nil; problem = nil
        store.restore(t.id, c.path, force: force) { error in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.problem = error; self.refresh() } }
        }
    }

    static let whole = "\0cả lượt"   // khóa xác nhận, không trùng được với tên file nào

    func restoreAll(_ t: Turn) {
        guard confirming == Self.whole else { confirm(Self.whole); return }
        confirming = nil; problem = nil
        store.restoreAll(t.id) { r in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.problem = Self.report(r); self.refresh() } }
        }
    }

    /// Nil khi mọi file đều xong.
    nonisolated static func report(_ r: Result<RewindStore.Batch, RewindError>) -> String? {
        switch r {
        case .failure(let e): return e.text
        case .success(let b):
            var parts: [String] = []
            if !b.later.isEmpty { parts.append("\(b.later.count) file đã đổi thêm nên chưa đụng tới") }
            if let f = b.failed.first { parts.append("\(b.failed.count) file không được (\((f.path as NSString).lastPathComponent): \(f.why))") }
            return parts.isEmpty ? nil : "Xong \(b.done) file, " + parts.joined(separator: ", ")
        }
    }

    /// `opened` chạy ngay trước khi cửa sổ hiện, để đóng khung tai thỏ đang che phía trên.
    func diff(_ t: Turn, _ c: FileChange, opened: @escaping @MainActor () -> Void) {
        problem = nil
        store.pair(t.id, c.path) { r in
            DispatchQueue.global(qos: .userInitiated).async {
                let made = Result { () throws -> (String, [Diff.Line]) in
                    let p = try r.get(), lines = try Diff.lines(p.old, p.new)
                    return (Self.explain(t, c, p, empty: lines.isEmpty), lines)
                }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    switch made {
                    case .success(let (note, lines)): opened(); DiffWindow.show(c.path, note, lines)
                    case .failure(let e): self.problem = (e as? RewindError)?.text ?? e.localizedDescription
                    }
                } }
            }
        }
    }

    nonisolated static func explain(_ t: Turn, _ c: FileChange, _ p: RewindStore.Pair, empty: Bool) -> String {
        if empty { return p.old == nil && p.new == nil ? "File này không còn nữa." : p.old == nil || p.new == nil ? "File rỗng." : "Nội dung hiện tại giống hệt trước lượt." }
        var s = "Đỏ (−): trước lượt. Xanh (+): hiện tại. Trả lại sẽ bỏ phần xanh và đưa phần đỏ về."
        if p.later { s += "\nFile đã đổi thêm sau lượt này, nên có lẫn thay đổi không phải của lượt." }
        if t.overlap { s += "\nCó lượt khác chạy cùng lúc, nên một số thay đổi có thể không phải của lượt này." }
        return s
    }

    private func confirm(_ key: String) {
        confirming = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in MainActor.assumeIsolated { if self?.confirming == key { self?.confirming = nil } } }
    }
}

extension Turn {
    /// "Sửa 4 file, thêm 1, xóa 1"
    var summary: String {
        let n = Dictionary(grouping: changes, by: \.kind).mapValues(\.count)
        let parts = [(FileChange.Kind.edited, "sửa"), (.added, "thêm"), (.deleted, "xóa")].compactMap { k, w in n[k].map { "\(w) \($0)" } }
        guard let first = parts.first else { return end == nil ? "Đang chạy" : "Chưa so sánh được" }
        return first.prefix(1).uppercased() + first.dropFirst() + " file" + parts.dropFirst().map { ", " + $0 }.joined()
    }
    var folderName: String { (folder as NSString).lastPathComponent }
}

struct RewindModule: NotchModule {
    let model: Model
    let id = "rewind", priority = 0, tab = Tab.rewind
    var isActive: Bool { false }
    var expandedHeight: CGFloat { 280 }
    var compactView: AnyView { AnyView(EmptyView()) }
    var expandedView: AnyView { AnyView(RewindView(rewind: model.rewind, close: model.closePanels)) }
}

struct RewindView: View {
    @ObservedObject var rewind: Rewind
    var close: @MainActor () -> Void = {}
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm dd/MM"; return f }()
    private func time(_ d: Date) -> String { (Calendar.current.isDateInToday(d) ? Self.clock : Self.day).string(from: d) }

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 24).padding(.bottom, 8)
            Group {
                switch rewind.page {
                case .turns: turns
                case .folders: folders
                case let .turn(id): if let t = rewind.turns.first(where: { $0.id == id }) { detail(t) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(Theme.cardPad).card()
        }
    }

    private func note(_ s: String) -> some View {
        Text(rewind.problem ?? s).font(Theme.note).foregroundStyle(rewind.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).lineLimit(1).help(rewind.problem ?? s)
    }

    @ViewBuilder private var header: some View {
        HStack(spacing: 4) {
            switch rewind.page {
            case .turns:
                note(rewind.folders.isEmpty ? "Chưa bảo vệ thư mục nào" : "Lưu mốc trước mỗi lượt AI, giữ 7 ngày").padding(.leading, 8)
                Spacer()
                if !rewind.folders.isEmpty { Pill("Thư mục (\(rewind.folders.count))", symbol: "folder", height: 22) { rewind.show(.folders) } }
            case .folders:
                IconButton("chevron.left", "Quay lại") { rewind.show(.turns) }
                note("Bỏ qua .git, node_modules, build và file trên 50 MB")
                Spacer()
                Pill("Thêm", symbol: "plus", height: 22) { rewind.choose() }
            case let .turn(id):
                IconButton("chevron.left", "Quay lại") { rewind.show(.turns) }
                if let t = rewind.turns.first(where: { $0.id == id }) {
                    note("\(title(t)), \(time(t.start)), \(t.folderName)")
                    Spacer()
                    if t.overlap { Image(systemName: "person.2.fill").foregroundStyle(.orange).font(Theme.note).help("Có lượt khác chạy cùng lúc, nên một số thay đổi có thể không phải của lượt này").padding(.trailing, 6) }
                    let ready = rewind.status.values.filter { $0 == .ready }.count
                    if t.changes.count > 1 && ready > 0 {
                        let sure = rewind.confirming == Rewind.whole
                        Pill(sure ? "Trả lại \(ready) file?" : "Trả lại cả lượt", kind: sure ? .danger : .glass, height: 22) { rewind.restoreAll(t) }
                            .help("Lưu một mốc rồi đưa mọi file về như trước lượt. File mới thêm vào Thùng rác, file đã đổi thêm thì bỏ qua.")
                    }
                }
            }
        }
    }

    private func title(_ t: Turn) -> String { t.isUndo ? "Bạn trả lại \(t.name)" : "Trong lượt của \(t.source)" }

    private func empty(_ s: String, _ button: String? = nil) -> some View {
        VStack(spacing: 12) {
            Text(s).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
            if let button { Pill(button, symbol: "folder.badge.plus", kind: .primary) { rewind.choose() } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var turns: some View {
        if rewind.turns.isEmpty {
            if rewind.folders.isEmpty { empty("Chọn thư mục dự án để BatonBar lưu mốc trước mỗi lượt của Claude, Antigravity và Codex. AI sửa hỏng thì bạn trả lại được từng file.", "Chọn thư mục") }
            else { empty("Lượt nào làm đổi file sẽ hiện ở đây") }
        } else {
            ScrollView { LazyVStack(spacing: 0) { ForEach(rewind.turns) { t in
                Button { rewind.show(.turn(t.id)) } label: {
                    HoverRow(height: 40) { _ in
                        HStack(spacing: 8) {
                            Text(time(t.start)).font(Theme.note).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.summary).font(Theme.title).lineLimit(1)
                                Text(t.isUndo ? "\(t.name) · \(t.folderName)" : t.name == t.folderName ? t.name : "\(t.folderName) · \(t.name)").font(Theme.note).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if t.overlap { Image(systemName: "person.2.fill").font(Theme.note).foregroundStyle(.orange).help("Có lượt khác chạy cùng lúc") }
                            Text(t.source).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.source(t.source)).padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.source(t.source).opacity(0.14), in: Capsule()).fixedSize()
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }.buttonStyle(.plain).disabled(t.changes.isEmpty)
            } } }.scrollIndicators(.hidden)
        }
    }

    @ViewBuilder private var folders: some View {
        if rewind.folders.isEmpty { empty("Chưa bảo vệ thư mục nào", "Chọn thư mục") } else {
            ScrollView { VStack(spacing: 0) {
                ForEach(rewind.folders, id: \.self) { f in
                    HoverRow(height: 40) { _ in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((f as NSString).lastPathComponent).font(Theme.title).lineLimit(1)
                                Text((f as NSString).abbreviatingWithTildeInPath).font(Theme.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            IconButton("xmark", "Thôi bảo vệ. Mốc cũ vẫn giữ tới khi hết hạn") { rewind.drop(f) }
                        }
                    }
                }
                if rewind.turns.contains(where: { $0.end != nil }) {
                    HStack { Spacer(); Pill(rewind.confirming == "xoa" ? "Bấm lần nữa để xóa hẳn" : "Xóa mọi mốc", kind: rewind.confirming == "xoa" ? .danger : .plain, height: 22) { rewind.clear() } }.padding(.top, 8)
                }
            } }.scrollIndicators(.hidden)
        }
    }

    private func detail(_ t: Turn) -> some View {
        ScrollView { LazyVStack(spacing: 0) {
            ForEach(t.changes) { c in
                HoverRow(height: 34) { _ in
                    HStack(spacing: 8) {
                        let (symbol, color, word): (String, Color, String) = c.kind == .edited ? ("pencil", .yellow, "Đã sửa") : c.kind == .added ? ("plus", .green, "Mới thêm") : ("trash", .red, "Đã xóa")
                        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color).frame(width: 16).help(word).accessibilityLabel(word)
                        Text(c.path).lineLimit(1).truncationMode(.middle).help(c.path)
                        Spacer(minLength: 8)
                        IconButton("doc.text.magnifyingglass", "Xem thay đổi") { rewind.diff(t, c, opened: close) }
                        action(t, c)
                    }
                }
            }
        } }.scrollIndicators(.hidden)
    }

    @ViewBuilder private func action(_ t: Turn, _ c: FileChange) -> some View {
        switch rewind.status[c.path] {
        case .ready?: Pill(c.kind == .edited ? "Trả lại" : c.kind == .added ? "Vào Thùng rác" : "Lấy lại", height: 22) { rewind.restore(t, c) }
        case .changedLater?:
            if rewind.confirming == c.path { Pill("Vẫn trả lại?", kind: .danger, height: 22) { rewind.restore(t, c) } }
            else {
                Text("đã đổi thêm").font(Theme.note).foregroundStyle(.orange).fixedSize()
                Pill("Trả lại", height: 22) { rewind.restore(t, c) }.help("File này đã đổi sau khi lượt kết thúc. Trả lại sẽ bỏ cả phần đổi thêm đó.")
            }
        case .restored?: Text("Như trước lượt ✓").font(Theme.note).foregroundStyle(.green).fixedSize()
        case let .blocked(why)?: Text(why).font(Theme.note).foregroundStyle(.secondary).lineLimit(1).help(why)
        case nil: EmptyView()
        }
    }
}
