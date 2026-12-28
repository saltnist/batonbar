import AppKit

/// So hai bản của một file văn bản bằng /usr/bin/diff.
enum Diff {
    enum Kind { case same, old, new, place }
    struct Line { let kind: Kind, text: String }
    static let maxLines = 5000, maxWidth = 1000

    /// Chạy ngoài luồng chính.
    static func lines(_ old: Data?, _ new: Data?) throws -> [Line] {
        for d in [old, new].compactMap({ $0 }) where d.contains(0) || String(data: d, encoding: .utf8) == nil { throw RewindError("Không phải file văn bản, không xem được ở đây") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("batonbar-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a"), b = dir.appendingPathComponent("b")
        try (old ?? Data()).write(to: a); try (new ?? Data()).write(to: b)
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/diff"); p.arguments = ["-u", "-a", a.path, b.path]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try p.run()
        let stop = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: stop)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); stop.cancel()
        guard p.terminationReason == .exit, p.terminationStatus < 2 else { throw RewindError("Không so sánh được file này") }
        return parse(data)
    }

    private static func parse(_ data: Data) -> [Line] {
        var out: [Line] = []
        // Tách theo byte, vì Swift coi "\r\n" là một ký tự.
        for raw in data.split(separator: 10, omittingEmptySubsequences: false).dropFirst(2) {
            guard let mark = raw.first else { continue }
            if out.count >= maxLines { out.append(Line(kind: .place, text: "Còn nữa, chỉ hiện \(maxLines) dòng đầu")); break }
            let s = String(decoding: raw.dropFirst(), as: UTF8.self).replacingOccurrences(of: "\r", with: "")
            let text = s.count > maxWidth ? s.prefix(maxWidth) + "…" : s
            switch mark {
            case 43: out.append(Line(kind: .new, text: text))
            case 45: out.append(Line(kind: .old, text: text))
            case 64:
                let n = s.components(separatedBy: "+").dropFirst().first?.prefix { $0.isNumber } ?? "0"
                if n != "0" { out.append(Line(kind: .place, text: "Dòng \(n)")) }   // 0 nghĩa là bản hiện tại trống
            case 92: out.append(Line(kind: .place, text: "(không xuống dòng ở cuối file)"))
            default: out.append(Line(kind: .same, text: text))
            }
        }
        return out
    }
}

/// Một cửa sổ dùng lại cho mọi lần xem. Chỉ để đọc.
@MainActor
final class DiffWindow: NSWindow {
    private static var shared: DiffWindow?
    private let info = NSTextField(wrappingLabelWithString: ""), body = NSTextView.scrollableTextView()
    private var view: NSTextView { body.documentView as! NSTextView }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false; minSize = NSSize(width: 420, height: 260)
        info.font = .systemFont(ofSize: 12); info.textColor = .secondaryLabelColor
        view.isEditable = false; view.isRichText = true; view.textContainerInset = NSSize(width: 10, height: 10); view.usesFindBar = true
        let box = NSStackView(views: [info, body])
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 10
        box.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 0, right: 14)
        box.setHuggingPriority(.defaultLow, for: .vertical); body.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentView = box
        body.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -28).isActive = true
        center()
    }

    @discardableResult
    static func show(_ title: String, _ note: String, _ lines: [Diff.Line]) -> DiffWindow {
        let w = shared ?? DiffWindow(); shared = w
        w.title = title; w.info.stringValue = note
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), all = NSMutableAttributedString()
        for l in lines {
            let (sign, back, ink): (String, NSColor, NSColor) = switch l.kind {
            case .old: ("− ", .systemRed.withAlphaComponent(0.18), .labelColor)
            case .new: ("+ ", .systemGreen.withAlphaComponent(0.18), .labelColor)
            case .same: ("  ", .clear, .secondaryLabelColor)
            case .place: ("", .clear, .tertiaryLabelColor)
            }
            all.append(NSAttributedString(string: sign + l.text + "\n", attributes: [.font: font, .foregroundColor: ink, .backgroundColor: back]))
        }
        w.view.textStorage?.setAttributedString(all); w.view.scroll(.zero)
        #if DEBUG
        w.orderBack(nil)   // bản thử không được giành bàn phím
        #else
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.makeFirstResponder(w.view)
        #endif
        return w
    }

    override func cancelOperation(_ sender: Any?) { close() }
    /// App không có thanh menu, nên tự nhận các phím tắt quen thuộc.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return super.performKeyEquivalent(with: e) }
        // Gửi tới nơi đang có con trỏ, nên trong ô tìm kiếm thì chép và dán chữ của ô đó.
        func send(_ s: Selector) { NSApp.sendAction(s, to: nil, from: self) }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "w": close()
        case "c": send(#selector(NSText.copy(_:)))
        case "x": send(#selector(NSText.cut(_:)))
        case "v": send(#selector(NSText.paste(_:)))
        case "a": send(#selector(NSResponder.selectAll(_:)))
        case "f": let i = NSMenuItem(); i.tag = NSTextFinder.Action.showFindInterface.rawValue; view.performTextFinderAction(i)
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }
}
