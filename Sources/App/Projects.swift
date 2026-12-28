import AppKit
import SwiftUI

/// Một nhóm ô chat cùng làm một dự án, mỗi app nhiều nhất một ô. Phiếu ghi `du-an: <tên>` thì tới đúng ô của nhóm.
struct Project: Codable, Equatable, Identifiable {
    struct Chat: Codable, Equatable { var session: String, name: String }   // session: mã phiên như trong `Model.sessions`
    var id = UUID()
    var name: String
    var chats: [String: Chat] = [:]   // tên app → ô chat

    /// Tên nằm trên một dòng ở đầu phiếu, nên bỏ xuống dòng, ký tự tàng hình và dấu nháy bao ngoài. Không cắt ngắn, vì tên bị cắt có thể trùng nhóm khác.
    static let longest = 40
    static func clean(_ s: String) -> String {
        let flat = String(s.unicodeScalars.map { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : Character($0) })
        return flat.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'<>")).precomposedStringWithCanonicalMapping
    }
    func named(_ s: String) -> Bool { name.compare(Self.clean(s), options: .caseInsensitive) == .orderedSame }
}

@MainActor
final class Projects: ObservableObject {
    @Published private(set) var list: [Project] = {
        UserDefaults.standard.data(forKey: "projects").flatMap { try? JSONDecoder().decode([Project].self, from: $0) } ?? []
    }()
    var changed: () -> Void = {}

    func of(session: String) -> Project? { list.first { $0.chats.values.contains { $0.session == session } } }
    /// Ô chat của nhóm sẽ nhận phiếu này. nil: phiếu không ghi dự án, hoặc dự án chưa ghép ô nào ở app nhận.
    func chat(for t: Ticket) -> Project.Chat? { t.project.flatMap { p in list.first { $0.named(p) } }?.chats[t.to] }

    /// Một ô chat chỉ thuộc một nhóm, nên nhóm khác đang giữ ô đó sẽ mất ô đó.
    func save(_ p: Project) {
        var all = list
        for i in all.indices where all[i].id != p.id { all[i].chats = all[i].chats.filter { c in !p.chats.values.contains { $0.session == c.value.session } } }
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        set(all.filter { !$0.chats.isEmpty })
    }
    func remove(_ id: UUID) { set(list.filter { $0.id != id }) }
    private func set(_ new: [Project]) {
        guard new != list else { return }
        list = new
        if let d = try? JSONEncoder().encode(new) { UserDefaults.standard.set(d, forKey: "projects") }
        changed()
    }

    /// Tên ô chat thường chỉ có sau câu đầu tiên và có thể đổi về sau.
    func rename() {
        let all = list
        guard !all.isEmpty else { return }
        Task.detached(priority: .utility) {
            var names: [String: String] = [:]
            for p in all { for (app, c) in p.chats { names[c.session] = DirectChat(app, c.session, fallback: c.name)?.name } }
            await MainActor.run { [names] in
                self.set(self.list.map { p in var p = p; for (app, c) in p.chats { p.chats[app]?.name = names[c.session] ?? c.name }; return p })
            }
        }
    }
}

/// Hộp thoại ghép: tên dự án và một ô chat cho mỗi app. Dùng cho cả tạo mới, đổi ô chat và xóa nhóm.
@MainActor
final class ProjectForm {
    struct Choice { let session: String, name: String, open: Bool }
    let field = NSTextField(frame: .zero), view: NSStackView
    private var menus: [(app: String, menu: NSPopUpButton, choices: [Choice])] = []
    private var project: Project

    init(_ project: Project, _ choices: [String: [Choice]], owner: (String) -> Project?) {
        self.project = project
        field.stringValue = project.name; field.placeholderString = "Tên dự án"
        var rows: [[NSView]] = [[NSTextField(labelWithString: "Dự án"), field]]
        for app in Ticket.names {
            let menu = NSPopUpButton(frame: .zero, pullsDown: false), list = choices[app] ?? []
            // Thêm thẳng vào menu, vì `addItem(withTitle:)` xóa mục cũ khi hai ô chat trùng tên.
            func add(_ s: String) { menu.menu?.addItem(NSMenuItem(title: s, action: nil, keyEquivalent: "")) }
            add("Không dùng")
            for c in list {
                let other = owner(c.session).flatMap { $0.id == project.id ? nil : $0.name }
                add(String(c.name.prefix(60)) + (c.open ? "  (đang mở)" : "") + (other.map { "  (đang ở “\($0)”)" } ?? ""))
            }
            // Nhóm có sẵn thì giữ ô đã chọn; nhóm mới thì lấy ô đang mở, trừ khi ô đó đã thuộc nhóm khác.
            let pick = project.chats.isEmpty ? list.firstIndex { $0.open && owner($0.session) == nil } : list.firstIndex { $0.session == project.chats[app]?.session }
            menu.selectItem(at: pick.map { $0 + 1 } ?? 0)
            menus.append((app, menu, list)); rows.append([NSTextField(labelWithString: app), menu])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8; grid.columnSpacing = 10; grid.column(at: 0).xPlacement = .trailing; grid.rowAlignment = .firstBaseline
        for r in rows { r[1].widthAnchor.constraint(equalToConstant: 300).isActive = true }
        view = NSStackView(views: [grid]); view.setFrameSize(view.fittingSize)
    }

    /// Trả lời nhắc nếu chưa hợp lệ.
    func result(_ all: [Project]) -> (Project?, String) {
        var p = project
        p.name = Project.clean(field.stringValue)
        p.chats = [:]
        for m in menus where m.menu.indexOfSelectedItem > 0 { let c = m.choices[m.menu.indexOfSelectedItem - 1]; p.chats[m.app] = .init(session: c.session, name: c.name) }
        if p.name.isEmpty { return (nil, "Hãy đặt tên dự án.") }
        if p.name.count > Project.longest { return (nil, "Tên dự án dài quá, tối đa \(Project.longest) ký tự.") }
        if all.contains(where: { $0.id != p.id && $0.named(p.name) }) { return (nil, "Đã có dự án tên “\(p.name)”.") }
        if p.chats.count < 2 { return (nil, "Hãy chọn ô chat ở ít nhất hai app.") }
        return (p, "")
    }
}

extension Model {
    /// `project` nil là ghép nhóm mới từ các ô chat đang mở.
    func editProject(_ project: Project?) {
        closePanels()
        if let w = projectWindow { w.front(); return }
        guard !openingProject else { return }
        openingProject = true
        let known = sessions.filter(\.hosted).sorted { $0.changed > $1.changed }.map { ($0.source, $0.id, $0.name) }
        Task.detached(priority: .userInitiated) { [reader] in
            let open = reader.read(Set(Ticket.names)).current
            var choices: [String: [ProjectForm.Choice]] = [:]
            for app in Ticket.names {
                var list: [ProjectForm.Choice] = []
                func add(_ session: String?, _ name: String) {
                    guard let session, !list.contains(where: { $0.session == session }), let c = DirectChat(app, session, fallback: name) else { return }
                    list.append(.init(session: session, name: c.name, open: session == open[app]))
                }
                add(open[app], "phiên đang mở")
                if let c = project?.chats[app] { add(c.session, c.name) }
                for k in known where k.0 == app { add(k.1, k.2) }
                choices[app] = list
            }
            await MainActor.run { [choices] in self.openingProject = false; self.askProject(project, choices) }
        }
    }

    private func askProject(_ old: Project?, _ choices: [String: [ProjectForm.Choice]]) {
        // Tên gợi ý lấy từ ô chat đang mở đầu tiên có tên.
        let guess = Ticket.names.lazy.compactMap { choices[$0]?.first { $0.open && $0.name != "phiên đang mở" }?.name }.first ?? ""
        let form = ProjectForm(old ?? Project(name: String(Project.clean(guess).prefix(Project.longest)).trimmingCharacters(in: .whitespaces)), choices) { self.projects.of(session: $0) }
        projectWindow = ProjectWindow(form, old: old, projects) { [weak self] in self?.projectWindow = nil }
        #if DEBUG
        ProjectForm.shown?(form)
        #endif
    }
}

/// Cửa sổ thường, không khóa phần còn lại của app: trong lúc ghép, khung duyệt quyền và phiếu đang chờ vẫn chạy như cũ.
@MainActor
final class ProjectWindow: NSObject, NSWindowDelegate {
    let form: ProjectForm, window: Panel
    private let old: Project?, projects: Projects, closed: () -> Void
    private let note = NSTextField(wrappingLabelWithString: "Phiếu của dự án này sẽ tới đúng các ô chat dưới đây. Mỗi ô chat chỉ thuộc một dự án.")

    /// BatonBar không có menu Sửa, nên các phím ⌘ quen thuộc phải tự gửi tới ô đang gõ.
    final class Panel: NSWindow {
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            let keys = ["c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)), "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:))]
            guard e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, let k = e.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: e) }
            if k == "w" { close(); return true }
            guard let s = keys[k] else { return super.performKeyEquivalent(with: e) }
            return NSApp.sendAction(s, to: nil, from: self)
        }
    }

    init(_ form: ProjectForm, old: Project?, _ projects: Projects, closed: @escaping () -> Void) {
        self.form = form; self.old = old; self.projects = projects; self.closed = closed
        window = Panel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        func button(_ title: String, _ key: String, _ run: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: run); b.keyEquivalent = key; return b }
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        var buttons: [NSView] = [gap, button("Hủy", "\u{1b}", #selector(cancel)), button("Lưu", "\r", #selector(save))]
        if old != nil { let b = button("Xóa nhóm", "", #selector(remove)); b.hasDestructiveAction = true; buttons.insert(b, at: 0) }
        let row = NSStackView(views: buttons), all = NSStackView(views: [note, form.view, row])
        all.orientation = .vertical; all.alignment = .leading; all.spacing = 14; all.edgeInsets = .init(top: 16, left: 20, bottom: 16, right: 20)
        row.widthAnchor.constraint(equalTo: form.view.widthAnchor).isActive = true
        note.widthAnchor.constraint(equalTo: form.view.widthAnchor).isActive = true
        window.title = old == nil ? "Ghép ô chat thành dự án" : "Sửa dự án"
        window.contentView = all; window.setContentSize(all.fittingSize)
        window.isReleasedWhenClosed = false; window.delegate = self
        window.level = .floating; window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]   // BatonBar không có ở Dock hay ⌘Tab, nên cửa sổ không được lạc mất
        // Hiện ở màn hình đang có chuột.
        let area = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2 + area.height * 0.1))
        window.initialFirstResponder = form.field
        #if !DEBUG
        front()
        #endif
    }
    func front() { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    @objc func save() {
        let (p, why) = form.result(projects.list)
        guard let p else { note.stringValue = why; note.textColor = .systemOrange; NSAccessibility.post(element: note, notification: .announcementRequested, userInfo: [.announcement: why]); return }
        projects.save(p); window.close()
    }
    @objc func cancel() { window.close() }
    @objc func remove() { if let old { projects.remove(old.id) }; window.close() }
    func windowWillClose(_ n: Notification) { closed() }
}

struct ProjectsModule: NotchModule {
    let model: Model
    let id = "projects", priority = 40
    var isActive: Bool { false }
    var compactView: AnyView { AnyView(EmptyView()) }
    var expandedHeight: CGFloat { model.connected.count < 2 && model.projects.list.isEmpty ? 0 : rowHeight + CGFloat(model.projects.list.count) * 40 }
    var expandedView: AnyView { AnyView(ProjectsView(model: model, projects: model.projects)) }
}

struct ProjectsView: View {
    let model: Model
    @ObservedObject var projects: Projects
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary).frame(width: 16)
                Text(projects.list.isEmpty ? "Ghép ô chat ba app thành một dự án" : "Nhóm dự án").foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Pill("Ghép ô đang mở", height: 22) { model.editProject(nil) }.help("Phiếu của dự án sẽ tới đúng ô chat đã ghép, dù bạn đang mở ô khác")
            }.padding(.horizontal, 8).frame(height: rowHeight)
            ForEach(projects.list) { p in
                HoverRow(height: 40) { _ in
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.blue).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(Theme.title).lineLimit(1)
                            HStack(spacing: 6) {
                                ForEach(Ticket.names.filter { p.chats[$0] != nil }, id: \.self) { app in
                                    HStack(spacing: 4) {
                                        Circle().fill(Theme.source(app)).frame(width: 6, height: 6)
                                        Text(p.chats[app]!.name).font(Theme.note).foregroundStyle(.secondary).lineLimit(1)
                                    }.accessibilityElement(children: .combine).accessibilityLabel("\(app): \(p.chats[app]!.name)")
                                }
                            }
                        }.help(Ticket.names.compactMap { a in p.chats[a].map { "\(a): \($0.name)" } }.joined(separator: "\n"))
                        Spacer(minLength: 8)
                        Pill("Sửa", height: 22) { model.editProject(p) }.help("Đổi tên, thay ô chat hoặc xóa nhóm").accessibilityLabel("Sửa dự án \(p.name)")
                    }
                }
            }
        }
    }
}

#if DEBUG
extension ProjectForm { static var shown: ((ProjectForm) -> Void)? }
#endif
