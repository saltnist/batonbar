import AppKit
import SwiftUI

/// Ghi chú nhanh, lưu thành một file Markdown thường để mở được bằng app khác.
@MainActor
final class Notes: ObservableObject {
    static let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BATONBAR_NOTES"] ?? NSHomeDirectory() + "/Ghi chú nhanh.md")
    @Published private(set) var text = ""
    @Published private(set) var problem: String?
    @Published var wantsFocus = false
    private var dirty = false, onDisk: Date?
    private var timer: Timer?

    private var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: Self.url.path))?[.modificationDate] as? Date }

    /// Đọc lại nếu file đã được sửa ở app khác. Không bao giờ bỏ chữ chưa lưu.
    func reload() {
        guard !dirty, modified != onDisk || onDisk == nil else { return }
        guard FileManager.default.fileExists(atPath: Self.url.path) else { text = ""; onDisk = nil; return }
        do { text = try String(contentsOf: Self.url, encoding: .utf8); onDisk = modified; problem = nil }
        catch { problem = "Không đọc được file ghi chú, chưa ghi đè gì" }
    }

    func edit(_ new: String) {
        guard new != text else { return }
        text = new; dirty = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.save() } }
    }

    func append(_ s: String) {
        reload()
        edit(text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + s + "\n")
        save()
    }

    func save() {
        timer?.invalidate()
        guard dirty else { return }
        do {
            // File bị sửa ở nơi khác trong lúc đang gõ: giữ bản đó lại bên cạnh trước khi ghi.
            if let m = modified, m != onDisk {
                let folder = Self.url.deletingLastPathComponent(), part = folder.appendingPathComponent(".batonbar-\(UUID().uuidString.prefix(8)).md")
                defer { Transfer.discard(part) }
                try FileManager.default.copyItem(at: Self.url, to: part)
                let kept = try Transfer.place(part, in: folder, name: "Ghi chú nhanh (bản khác).md")
                problem = "File bị sửa ở app khác, đã giữ bản đó: \(kept.lastPathComponent)"
            } else { problem = nil }
            try Data(text.utf8).write(to: Self.url, options: .atomic)
            dirty = false; onDisk = modified
        } catch { problem = "Chưa lưu được: \(error.localizedDescription)" }
    }
}

/// Ô soạn thảo thuần chữ. Dùng NSTextView để tắt dấu ngoặc cong và tự nhận phím tắt, vì app không có menu Edit.
struct NoteEditor: NSViewRepresentable {
    @ObservedObject var notes: Notes
    let model: Model

    final class Editor: NSTextView {
        var notes: Notes?, model: Model?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func becomeFirstResponder() -> Bool { model?.editing = true; return super.becomeFirstResponder() }
        override func cancelOperation(_ sender: Any?) { model?.editing = false; model?.closePanels() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            takeFocusIfAsked()
        }
        func takeFocusIfAsked() {
            guard window != nil, notes?.wantsFocus == true else { return }
            DispatchQueue.main.async { [self] in
                guard let window, let notes, notes.wantsFocus else { return }
                notes.wantsFocus = false
                window.makeKey(); window.makeFirstResponder(self)
                setSelectedRange(NSRange(location: string.utf16.count, length: 0))
            }
        }
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
            switch (flags, e.charactersIgnoringModifiers?.lowercased()) {
            case ([.command], "c"): copy(nil)
            case ([.command], "x"): cut(nil)
            case ([.command], "v"): pasteAsPlainText(nil)
            case ([.command], "a"): selectAll(nil)
            case ([.command], "z"): undoManager?.undo()
            case ([.command, .shift], "z"): undoManager?.redo()
            default: return super.performKeyEquivalent(with: e)
            }
            return true
        }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        let notes: Notes
        init(_ n: Notes) { notes = n }
        func textDidChange(_ n: Notification) { if let v = n.object as? NSTextView { notes.edit(v.string) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(notes) }
    func makeNSView(context: Context) -> NSScrollView {
        let editor = Editor(frame: .zero), scroll = NSScrollView()
        editor.notes = notes; editor.model = model
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = .white
        editor.insertionPointColor = .white
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 7, height: 10)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.string = notes.text
        editor.setAccessibilityLabel("Ghi chú nhanh")
        scroll.documentView = editor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // Không đụng vào khi bộ gõ tiếng Việt đang ghép chữ.
        if let e = scroll.documentView as? NSTextView, e.string != notes.text, !e.hasMarkedText() { e.string = notes.text }
        (scroll.documentView as? Editor)?.takeFocusIfAsked()
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.notes.save()
        (scroll.documentView as? Editor)?.model?.editing = false
    }
}

struct NotesModule: NotchModule {
    let model: Model
    let id = "notes", priority = 0, tab = Tab.notes
    var isActive: Bool { false }
    var expandedHeight: CGFloat { 250 }
    var compactView: AnyView { AnyView(EmptyView()) }
    var expandedView: AnyView { AnyView(NotesView(notes: model.notes, model: model)) }
}

struct NotesView: View {
    @ObservedObject var notes: Notes
    let model: Model
    var body: some View {
        VStack(spacing: 0) {
            NoteEditor(notes: notes, model: model).padding(.horizontal, 5).padding(.top, 2)
            HStack {
                Text(notes.problem ?? "Tự lưu vào \((Notes.url.path as NSString).abbreviatingWithTildeInPath)")
                    .foregroundStyle(notes.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Pill("Mở file", symbol: "arrow.up.forward", height: 22) { notes.save(); NSWorkspace.shared.open(Notes.url) }
                    .disabled(!FileManager.default.fileExists(atPath: Notes.url.path))
            }.font(Theme.note).padding(.leading, 12).padding(.trailing, 8).frame(height: 36)
        }.card(0.05)
    }
}
