import SwiftUI

/// Hằng số và thành phần dùng chung của giao diện "Obsidian Liquid Glass".
enum Theme {
    static let obsidian = Color(red: 0.024, green: 0.024, blue: 0.031)
    static let blue = Color(red: 0.16, green: 0.48, blue: 0.96)
    static let shellRadius: CGFloat = 26, cardRadius: CGFloat = 14, rowRadius: CGFloat = 10
    static let cardPad: CGFloat = 6, gap: CGFloat = 8, side: CGFloat = 14
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let title = Font.system(size: 12.5, weight: .medium), heading = Font.system(size: 12.5, weight: .semibold)
    static let body = Font.system(size: 12), note = Font.system(size: 11)
    /// Màu nhãn nguồn, tránh trùng màu của các trạng thái.
    static func source(_ name: String) -> Color {
        name == "Antigravity" ? Color(red: 0.60, green: 0.80, blue: 1) : name == "Codex" ? Color(white: 0.88) : Color(red: 0.90, green: 0.80, blue: 0.68)
    }
}

/// Không dùng @State vì bộ biên dịch dòng lệnh không có macro đó; mỗi hàng giữ một đối tượng nhỏ này.
final class Hover: ObservableObject {
    @Published var on = false
    #if DEBUG
    static var forced = false   // bản thử: coi như chuột đang ở trên mọi hàng, để chụp
    var shown: Bool { on || Self.forced }
    #else
    var shown: Bool { on }
    #endif
}

private struct PanelOpenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Khung chính đang mở. Khung luôn được dựng sẵn, nên hiệu ứng lặp phải tắt khi nó ẩn.
    var panelOpen: Bool { get { self[PanelOpenKey.self] } set { self[PanelOpenKey.self] = newValue } }
}

/// Vỏ tai thỏ: hai tai cong lõm ở góc trên, bo tròn ở góc dưới. `outline` bỏ cạnh trên để vẽ viền sáng.
struct ShellShape: Shape {
    var ear: CGFloat, top: CGFloat, bottom: CGFloat
    var outline = false
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(ear, .init(top, bottom)) }
        set { ear = newValue.first; top = newValue.second.first; bottom = newValue.second.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let h = r.height, b = min(bottom, h / 2, r.width / 2)
        if top > 0 {   // viên nổi: bo đều bốn góc
            p.addRoundedRect(in: r, cornerSize: CGSize(width: min(top, h / 2), height: min(top, h / 2)), style: .continuous)
            return p
        }
        let e = min(ear, max(h - b, 0)), x0 = r.minX + e, x1 = r.maxX - e
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: x0, y: r.minY + e), control: CGPoint(x: x0, y: r.minY))
        p.addLine(to: CGPoint(x: x0, y: r.maxY - b))
        p.addArc(tangent1End: CGPoint(x: x0, y: r.maxY), tangent2End: CGPoint(x: x0 + b, y: r.maxY), radius: b)
        p.addLine(to: CGPoint(x: x1 - b, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: x1, y: r.maxY), tangent2End: CGPoint(x: x1, y: r.maxY - b), radius: b)
        p.addLine(to: CGPoint(x: x1, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: x1, y: r.minY))
        if !outline { p.closeSubpath() }
        return p
    }
}

/// Nền kính cho màn hình ngoài. Bật "Giảm độ trong suốt" thì dùng nền đặc.
struct FloatingGlass: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var solid
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if solid { shape.fill(Theme.obsidian) }
        else if #available(macOS 26, *) { Color.clear.glassEffect(.regular.tint(.black.opacity(0.35)), in: shape).overlay(shape.fill(.black.opacity(0.4))) }
        else { shape.fill(.ultraThinMaterial).overlay(shape.fill(.black.opacity(0.55))) }
    }
}

extension View {
    /// Thẻ nhóm nội dung.
    func card(_ fill: Double = 0.055) -> some View { modifier(Card(fill: fill)) }
    func capsuleGlass(_ on: Bool, fill: Color? = nil, stroke: Color? = nil) -> some View {
        background(fill ?? .white.opacity(on ? 0.17 : 0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(stroke ?? .white.opacity(0.10), lineWidth: 1)).contentShape(Capsule())
    }
}
private struct Card: ViewModifier {
    let fill: Double
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let s = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous), strong = contrast == .increased
        content.background(s.fill(.white.opacity(strong ? fill + 0.05 : fill)))
            .overlay(s.strokeBorder(.white.opacity(strong ? 0.35 : 0.08), lineWidth: 1).allowsHitTesting(false))
    }
}

/// Hàng trong danh sách, sáng lên khi rê chuột. Nội dung biết mình có đang được rê hay không.
struct HoverRow<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: (Bool) -> Content
    @StateObject private var hover = Hover()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        content(hover.shown).padding(.horizontal, 8).frame(height: height)
            .background(.white.opacity(hover.shown ? 0.08 : 0), in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover.on = $0 }
            .animation(still ? nil : .easeOut(duration: 0.12), value: hover.on)
    }
}

/// Nút viên thuốc.
struct Pill: View {
    enum Kind { case glass, plain, danger, primary }
    let title: String
    var symbol: String?
    var kind = Kind.glass
    var height: CGFloat = 26
    let run: () -> Void
    @StateObject private var hover = Hover()
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, symbol: String? = nil, kind: Kind = .glass, height: CGFloat = 26, run: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.kind = kind; self.height = height; self.run = run
    }
    var body: some View {
        let on = hover.shown && enabled
        Button(action: run) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: height > 23 ? 10.5 : 9.5, weight: .medium)) }
                Text(title)
            }
            .font(.system(size: height > 23 ? 11.5 : 11, weight: .medium)).lineLimit(1)
            .padding(.horizontal, height > 28 ? 15 : height > 23 ? 11 : 9).frame(height: height)
            .modifier(Skin(kind: kind, on: on))
        }.buttonStyle(.plain).fixedSize().onHover { hover.on = $0 }
    }
    private struct Skin: ViewModifier {
        let kind: Kind, on: Bool
        func body(content: Content) -> some View {
            switch kind {
            case .glass: content.capsuleGlass(on)
            case .plain: content.foregroundStyle(on ? .primary : .secondary).capsuleGlass(on, fill: .white.opacity(on ? 0.08 : 0), stroke: .clear)
            case .danger: content.foregroundStyle(Color(red: 1, green: 0.62, blue: 0.6)).capsuleGlass(on, fill: .red.opacity(on ? 0.28 : 0.18), stroke: .red.opacity(0.4))
            case .primary: content.capsuleGlass(on, fill: on ? Color(red: 0.24, green: 0.55, blue: 1) : Theme.blue, stroke: .white.opacity(0.18))
            }
        }
    }
}

/// Nút tròn chỉ có biểu tượng.
struct IconButton: View {
    let symbol: String, label: String
    var size: CGFloat = 22, weight = Font.Weight.semibold, filled = false
    let run: () -> Void
    @StateObject private var hover = Hover()
    init(_ symbol: String, _ label: String, size: CGFloat = 22, weight: Font.Weight = .semibold, filled: Bool = false, run: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.size = size; self.weight = weight; self.filled = filled; self.run = run
    }
    var body: some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: size * 0.42, weight: weight)).foregroundStyle(hover.on ? .primary : .secondary)
                .frame(width: size, height: size)
                .background(.white.opacity(hover.on ? 0.17 : filled ? 0.08 : 0), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(filled ? 0.10 : 0), lineWidth: 1)).contentShape(Circle())
        }.buttonStyle(.plain).onHover { hover.on = $0 }.help(label).accessibilityLabel(label)
    }
}

/// Thanh chọn dạng viên thuốc, nền của mục đang chọn trượt theo.
struct SegmentedPill<T: Hashable>: View {
    struct Item { let value: T, symbol: String, title: String?, label: String }
    let items: [Item], selection: T
    var height: CGFloat = 26, pad: CGFloat = 11
    let pick: (T) -> Void
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.value) { i in
                let on = i.value == selection
                Button { pick(i.value) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: i.symbol).font(.system(size: 11, weight: .regular))
                        if let t = i.title { Text(t).font(.system(size: 11.5, weight: .medium)) }
                    }
                    .lineLimit(1).fixedSize().padding(.horizontal, pad).frame(height: height)
                    .background { if on { Capsule().fill(.white.opacity(0.16)).matchedGeometryEffect(id: "on", in: space) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(on ? .primary : .secondary).help(i.label)
                .accessibilityLabel(i.label).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.07), lineWidth: 1).allowsHitTesting(false))
        .animation(still ? nil : Theme.spring, value: selection)
    }
}

/// Logo của app kèm trạng thái: đang chạy có vòng tím quay chậm, chờ bạn có vòng cam, lỗi có vòng đỏ, xong thì chỉ còn logo.
/// Vẽ bằng Core Animation để vòng quay không bắt SwiftUI tính lại giao diện.
struct SessionMark: View {
    static let size: CGFloat = 18
    let source: String, state: SessionState
    var compact = false   // ở dạng thu gọn thì luôn chuyển động; trong khung thì chỉ khi khung đang mở
    @Environment(\.panelOpen) private var open
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Mark(source: source, state: state, moving: (compact || open) && !still).frame(width: Self.size, height: Self.size).accessibilityHidden(true)
    }
    private struct Mark: NSViewRepresentable {
        let source: String, state: SessionState, moving: Bool
        final class Icon: NSView {
            private let logo = CALayer(), track = CAShapeLayer(), ring = CAShapeLayer()
            private var source = "", now: SessionState?, moving = false
            override init(frame: NSRect) {
                super.init(frame: frame)
                wantsLayer = true
                let all = CGRect(x: 0, y: 0, width: size, height: size), circle = CGPath(ellipseIn: all.insetBy(dx: 0.9, dy: 0.9), transform: nil)
                logo.frame = all.insetBy(dx: 3, dy: 3); logo.cornerRadius = logo.bounds.width / 2; logo.masksToBounds = true
                logo.contentsGravity = .resizeAspectFill; logo.minificationFilter = .trilinear
                // Biểu tượng app có lề trong suốt; phóng to để ô màu phủ kín hình tròn.
                logo.contentsRect = CGRect(x: 0.12, y: 0.12, width: 0.76, height: 0.76)
                layer?.addSublayer(logo)
                for l in [track, ring] {
                    l.frame = all; l.path = circle; l.fillColor = nil; l.lineWidth = 1.6; l.lineCap = .round; l.contentsScale = 2
                    layer?.addSublayer(l)
                }
            }
            required init?(coder: NSCoder) { nil }
            func set(_ name: String, _ s: SessionState, _ move: Bool) {
                guard name != source || s != now || move != moving else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                if name != source {
                    let image = IconCache.shared.icon("logo " + name) {
                        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Courier.bundle(name)).map { NSWorkspace.shared.icon(forFile: $0.path) }
                    }
                    logo.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
                source = name; now = s; moving = move
                let c = NSColor(s.color)
                ring.removeAllAnimations()
                track.isHidden = s != .running; ring.isHidden = s == .done
                track.strokeColor = c.withAlphaComponent(0.25).cgColor; ring.strokeColor = c.cgColor
                ring.strokeEnd = s == .running ? 0.3 : 1
                if s == .running, move { ring.add(turn(), forKey: "move") }
            }
            /// 4 giây một vòng. Vòng nhỏ và quay chậm nên 24 hình/giây đã êm.
            private func turn() -> CAAnimation {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0; a.toValue = -2 * Double.pi
                a.duration = 4; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                return a
            }
        }
        func makeNSView(context: Context) -> Icon { Icon(frame: NSRect(x: 0, y: 0, width: size, height: size)) }
        func updateNSView(_ v: Icon, context: Context) { v.set(source, state, moving) }
    }
}

struct ProgressLine: View {
    let percent: Int, color: Color
    var body: some View {
        Capsule().fill(.white.opacity(0.12)).frame(height: 4).overlay(alignment: .leading) {
            GeometryReader { g in
                Capsule().fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(g.size.width * Double(min(max(percent, 0), 100)) / 100, percent > 0 ? 4 : 0))
                    .shadow(color: color.opacity(0.45), radius: 3)
            }
        }
    }
}
