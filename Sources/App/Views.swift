import SwiftUI

let wing: CGFloat = 62
let rowHeight: CGFloat = 34

extension SessionState {
    var color: Color {
        switch self {
        case .running: return Color(red: 0.72, green: 0.55, blue: 1)   // tím, tách hẳn khỏi xanh lá của "đã xong"
        case .waiting: return .orange
        case .done: return .green
        case .failed: return .red
        }
    }
    var priority: Int {
        switch self {
        case .waiting: return 0
        case .running: return 1
        case .failed: return 2
        case .done: return 3
        }
    }
    var label: String {
        switch self {
        case .running: return "Đang chạy"
        case .waiting: return "Chờ bạn"
        case .done: return "Đã xong"
        case .failed: return "Lỗi"
        }
    }
}

func eta(_ ms: Int?) -> String {
    guard let ms, ms > 0 else { return "" }
    let s = ms / 1000
    if s >= 3600 { return "còn \(s / 3600) giờ \(s % 3600 / 60) phút" }
    return s >= 60 ? "còn \(s / 60) phút" : "còn \(s) giây"
}

enum Mode: Equatable { case hidden, compact, toast, panel, approval, drop, switcher, hud
    /// Các chế độ mở rộng, có viền sáng và bóng đổ.
    var isBig: Bool { [.panel, .approval, .switcher, .drop].contains(self) }
}

/// Trạng thái riêng của từng màn hình.
@MainActor
final class ScreenState: ObservableObject {
    @Published var hovering = false
    @Published var pinned = false       // mở bằng phím tắt
    var instant = false                 // đổi kích thước ngay, không có hiệu ứng
    @Published var switching = false    // đang giữ Command + Tab
    @Published var hud = false          // đang chỉnh âm lượng hoặc độ sáng
    @Published var dropping = false     // đang kéo file tới gần
    @Published var fullScreen = false   // chỉ dùng cho màn hình không có tai thỏ
    let notch: CGSize, floating: Bool
    init(notch: CGSize, floating: Bool) { self.notch = notch; self.floating = floating }
}

@MainActor
struct Layout {
    static let window = CGSize(width: 680, height: 800)   // chừa chỗ cho tai cong và bóng đổ
    let model: Model, state: ScreenState
    var gap: CGFloat { state.floating ? 5 : 0 }

    var mode: Mode {
        if state.switching { return .switcher }
        if state.dropping { return .drop }
        if model.editing && (state.hovering || state.pinned) { return .panel }
        if !model.approvals.isEmpty { return .approval }
        if state.hovering || state.pinned { return .panel }
        if state.hud { return .hud }
        if model.toast != nil { return .toast }
        return modules(model).contains { $0.isActive } && !state.fullScreen ? .compact : .hidden
    }
    var panelSize: CGSize { CGSize(width: PanelView.width, height: state.notch.height + PanelView.height(model, notch: state.notch.height)) }
    var size: CGSize {
        let notch = state.notch
        // Viên thuốc nổi không cần chừa chỗ cho camera.
        let compact = state.floating ? wing * 2 : notch.width + wing * 2
        switch mode {
        case .hidden: return state.floating ? CGSize(width: 60, height: 0) : notch
        case .compact: return CGSize(width: compact, height: notch.height)
        case .toast: return CGSize(width: max(model.toast?.ticket == nil ? 420 : 560, compact), height: notch.height + 40)
        case .hud: return CGSize(width: max(280, compact), height: notch.height + 30)
        case .panel: return panelSize
        case .approval: return CGSize(width: 520, height: notch.height + ApprovalView.height)
        case .switcher:
            let icons = model.switcher.style == .icons, n = CGFloat(max(model.switcher.windows.count, 1))
            // Kiểu biểu tượng rộng vừa đủ số cửa sổ.
            let width = icons ? min(max(n * 56, 280), 504) : 400
            return CGSize(width: width + 40, height: notch.height + 8 + SwitcherView.height(model.switcher, width: width) + 16)
        case .drop: return CGSize(width: 440, height: notch.height + 116)
        }
    }
}

struct RootView: View {
    @ObservedObject var model: Model
    @ObservedObject var state: ScreenState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let layout = Layout(model: model, state: state)
        let mode = layout.mode, size = layout.size, floating = state.floating
        // Lúc ẩn, khung trùng khít tai thỏ thật: không tai cong, không viền.
        let ear: CGFloat = floating || mode == .hidden ? 0 : mode.isBig ? 13 : 8
        let bottom: CGFloat = mode.isBig ? Theme.shellRadius : mode == .hidden ? 10 : mode == .compact ? 13 : 18
        let top: CGFloat = floating ? (mode == .compact || mode == .hidden ? 14 : mode.isBig ? Theme.shellRadius : 20) : 0
        let outer = CGSize(width: size.width + ear * 2, height: size.height)
        let shape = ShellShape(ear: ear, top: top, bottom: bottom)
        // Phiếu chờ có thể nằm đó cả ngày, nên nhường chỗ cho việc đang chạy.
        let on = modules(model).filter(\.isActive), active = on.filter { $0.id != "tickets" } + on.filter { $0.id == "tickets" }
        let still = reduceMotion || state.instant
        let motion: Animation? = still ? nil : Theme.spring
        let strong = contrast == .increased
        ZStack(alignment: .top) {
            // Bóng chỉ hiện dần sau khi khung đã đứng yên, vì tính lại bóng ở từng khung hình rất nặng.
            // Màn hình ngoài thì kính của hệ thống tự có bóng, và nền đen này sẽ che mất kính.
            if mode.isBig && !state.instant && !floating {
                shape.fill(.black).shadow(color: .black.opacity(0.55), radius: 22, y: 12)
                    .frame(width: outer.width, height: outer.height)
                    .id("\(outer)")
                    .transition(.asymmetric(insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.22).delay(0.3)), removal: .identity))
            }
            if floating && size.height > 0 {
                FloatingGlass(radius: min(top, size.height / 2)).frame(width: size.width, height: size.height).animation(motion, value: size)
            }
            // Nội dung và nền được dàn trang một lần ở kích thước cuối, chỉ mặt nạ chuyển động,
            // nên chữ và biểu tượng không phải tính lại vị trí ở từng khung hình.
            ZStack(alignment: .top) {
                if !floating {
                    // Ngang tai thỏ thì đen tuyệt đối cho liền với phần cứng, xuống dưới mới chuyển sang màu obsidian.
                    Theme.obsidian
                    VStack(spacing: 0) {
                        Color.black.frame(height: state.notch.height)
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 36)
                    }
                }
                // Khung chính luôn được dựng sẵn và chỉ ẩn đi, để lúc mở không phải tạo lại từ đầu.
                PanelView(model: model, notch: state.notch.height)
                    .environment(\.panelOpen, mode == .panel)
                    .frame(width: layout.panelSize.width, height: max(layout.panelSize.height - state.notch.height, 0), alignment: .top)
                    .padding(.top, state.notch.height)
                    .opacity(mode == .panel ? 1 : 0).animation(still ? nil : .easeOut(duration: 0.12), value: mode)
                    .allowsHitTesting(mode == .panel).accessibilityHidden(mode != .panel)
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if mode != .hidden {
                            (active.first?.compactView ?? AnyView(Color.clear)).frame(width: wing)
                            Spacer(minLength: 0)
                            HStack(spacing: 5) {
                                (active.dropFirst().first?.compactView ?? AnyView(Color.clear)).lineLimit(1)
                                // Hai bên đã có việc khác thì vẫn nhắc là đang giữ máy thức hoặc có phiếu chờ. Cánh chỉ rộng 62 điểm nên xếp dọc, không kèm số.
                                let more = Set(active.dropFirst(2).map(\.id))
                                if more.contains("awake") || more.contains("tickets") {
                                    VStack(spacing: 2) {
                                        if more.contains("awake") { AwakeModule.icon(9) }
                                        if more.contains("tickets") { TicketsModule.icon(9, model.tickets.list.count) }
                                    }.fixedSize()
                                }
                            }.frame(width: wing)
                        }
                    }.frame(width: size.width, height: mode == .hidden ? 0 : state.notch.height).animation(motion, value: size.width)
                    Group {
                        switch mode {
                        case .hidden, .compact, .panel: EmptyView()
                        case .toast: if let t = model.toast { ToastView(model: model, tickets: model.tickets, toast: t) }
                        case .hud: HUDView(hud: model.hud)
                        case .approval: if let a = model.approvals.first { ApprovalView(model: model, approval: a).id(a.id) }
                        case .drop: DropView()
                        case .switcher: SwitcherView(switcher: model.switcher, width: size.width - 40, closable: false).font(Theme.body).padding(.horizontal, 20).padding(.top, 8)
                        }
                    }
                    .frame(width: size.width, height: max(size.height - state.notch.height, 0), alignment: .top)
                    .allowsHitTesting(mode != .panel)
                    .transition(.opacity).id(mode)
                    .animation(still ? nil : .easeOut(duration: 0.14), value: mode)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .mask(alignment: .top) { shape.frame(width: outer.width, height: outer.height).animation(motion, value: outer) }
            // Viền sáng như mép kính: mờ ở trên, sáng nhẹ ở cạnh dưới.
            ShellShape(ear: ear, top: top, bottom: bottom, outline: true)
                .stroke(LinearGradient(colors: [.white.opacity(floating ? 0.18 : 0), .white.opacity(strong ? 0.5 : floating ? 0.18 : 0.15)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .frame(width: outer.width, height: outer.height).animation(motion, value: outer)
                .opacity(mode == .hidden ? 0 : mode.isBig || floating ? 1 : 0.6).allowsHitTesting(false)
        }
        .padding(.top, layout.gap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Chữ phụ sáng hơn mặc định của macOS để dễ đọc trên nền đen.
        .foregroundStyle(.white, .white.opacity(strong ? 0.86 : 0.66), .white.opacity(strong ? 0.75 : 0.5))
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onChange(of: mode) { _, m in if m != .panel, model.menu { model.menu = false } }
    }
}

struct ToastView: View {
    let model: Model
    @ObservedObject var tickets: Tickets
    let toast: Toast
    var body: some View {
        if let t = toast.ticket, tickets.waiting[t.id] != nil { row(cancel: t) }
        else if let t = toast.ticket, let chat = tickets.chats[t.id], !tickets.sent.contains(t.id) { direct(t, chat) }
        else if let t = toast.ticket { Button { model.hand(t) } label: { row().contentShape(Rectangle()) }.buttonStyle(.plain).help("Mở \(t.to) và dán sẵn câu gửi") } else { row() }
    }
    /// Phiếu gửi thẳng được thì có hai cách chuyển. Bấm vào chữ thì mở "Tổng quan", để không dán hay gửi nhầm.
    private func direct(_ t: Ticket, _ chat: DirectChat) -> some View {
        HStack(spacing: 8) {
            Button { model.select(.home); model.toast = nil } label: {
                HStack(spacing: 8) {
                    Image(systemName: toast.symbol).foregroundStyle(.green)
                    Text("\(t.from) gửi \(t.to)").font(Theme.heading).fixedSize()
                    Text("vào “\(chat.name)” · \(t.title)").foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Mở tab Tổng quan")
            Pill("Dán", height: 22) { model.hand(t) }.help("Mở \(t.to) và dán câu gửi, bạn tự nhấn Enter")
            Pill("Gửi luôn", kind: .primary, height: 22) { model.sendNow(t) }.help("Gửi ngay vào phiên “\(chat.name)”, không cần nhấn Enter")
        }.font(Theme.body).padding(.horizontal, 18).frame(height: 34)
    }
    private func row(cancel: Ticket? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol).foregroundStyle(toast.good ? .green : .orange)
            Text(toast.title).font(Theme.heading).lineLimit(1).layoutPriority(1)
            Text(toast.text).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if let cancel { Pill("Hủy gửi", height: 22) { model.cancelWait(cancel) } }
            else if let t = toast.ticket { Text("Đưa sang \(t.to)").font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).frame(height: 22).background(Theme.blue, in: Capsule()).fixedSize() }
        }.font(Theme.body).padding(.horizontal, 18).frame(height: 34)
    }
}

struct PanelView: View {
    @ObservedObject var model: Model
    let notch: CGFloat

    // Chiều cao tính ở một chỗ, dùng chung cho vẽ và vùng nhận chuột.
    static let width: CGFloat = 480, limit: CGFloat = 520
    static let nav: CGFloat = 32, top: CGFloat = 6, below: CGFloat = 10, foot: CGFloat = 14, notice: CGFloat = 30, menuHeight: CGFloat = 320

    /// Các module của tab, gom theo thẻ.
    static func cards(_ model: Model) -> [(id: String, items: [any NotchModule])] {
        var out: [(id: String, items: [any NotchModule])] = []
        for m in modules(model) where m.tab == model.tab && m.expandedHeight > 0 {
            if let i = out.firstIndex(where: { $0.id == m.card }) { out[i].items.append(m) } else { out.append((m.card, [m])) }
        }
        return out
    }
    static func content(_ model: Model) -> CGFloat {
        let c = cards(model), pad = model.tab == .home ? Theme.cardPad * 2 : 0
        return c.reduce(0) { $0 + pad + $1.items.reduce(0) { $0 + $1.expandedHeight } } + CGFloat(max(c.count - 1, 0)) * Theme.gap
    }
    private static func chrome(_ model: Model) -> CGFloat {
        top + nav + below + foot + (model.problem == nil ? 0 : notice + Theme.gap) + (model.approvals.isEmpty ? 0 : notice + Theme.gap)
    }
    /// Phần nội dung được hiện; dài hơn thì cuộn, để khung không che quá nửa màn hình.
    static func visible(_ model: Model, _ notch: CGFloat) -> CGFloat { min(content(model), limit - notch - chrome(model)) }
    static func height(_ model: Model, notch: CGFloat) -> CGFloat {
        max(chrome(model) + visible(model, notch), model.menu ? top + nav + 6 + menuHeight + foot : 0)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    SegmentedPill(items: Tab.allCases.map { .init(value: $0, symbol: $0.symbol, title: $0.title, label: $0.title) }, selection: model.tab, pad: 8) { model.menu = false; model.select($0) }
                    Spacer(minLength: 4)
                    IconButton("gearshape", "Cài đặt", size: 28, weight: .regular, filled: true) { model.menu.toggle() }
                }.frame(height: Self.nav).padding(.bottom, Self.below)
                // Đang gõ thì không để khung duyệt chen ngang, chỉ nhắc ở đây.
                if !model.approvals.isEmpty {
                    Button { model.editing = false } label: {
                        Label("\(model.approvals[0].source) đang chờ duyệt. Bấm để xem", systemImage: "hand.raised.fill").foregroundStyle(.orange)
                            .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.notice)
                            .capsuleGlass(false, fill: .orange.opacity(0.14), stroke: .orange.opacity(0.3))
                    }.buttonStyle(.plain).padding(.bottom, Theme.gap)
                }
                let shown = Self.visible(model, notch)
                Group {
                    if Self.content(model) > shown { ScrollView { stack }.scrollIndicators(.hidden) } else { stack }
                }.frame(height: shown, alignment: .top)
                if let p = model.problem {
                    Text(p).foregroundStyle(.orange).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.notice).padding(.top, Theme.gap)
                }
            }
            if model.menu {
                // Bấm ra ngoài menu thì đóng.
                Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { model.menu = false }.padding(.top, Self.nav + 4).padding(.horizontal, -Theme.side)
                HStack { Spacer(); SettingsMenu(model: model, hud: model.hud, awake: model.awake, xdr: model.xdr) }.padding(.top, Self.nav + 6)
            }
        }.font(Theme.body).padding(.horizontal, Theme.side).padding(.top, Self.top)
    }

    private var stack: some View {
        VStack(spacing: Theme.gap) {
            ForEach(Self.cards(model), id: \.id) { c in
                let inside = VStack(spacing: 0) { ForEach(c.items, id: \.id) { m in m.expandedView.frame(height: m.expandedHeight, alignment: .top) } }
                if model.tab == .home { inside.padding(Theme.cardPad).frame(maxWidth: .infinity).card() } else { inside }
            }
        }
    }
}

/// Menu của nút bánh răng. Vẽ ngay trong khung, vì chuột sang một popover riêng thì khung sẽ tự đóng.
struct SettingsMenu: View {
    @ObservedObject var model: Model
    @ObservedObject var hud: LevelHUD
    @ObservedObject var awake: Awake
    @ObservedObject var xdr: Xdr
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Hooks.Target.allCases, id: \.self) { t in
                let on = model.connected.contains(t)
                let wait = t == .codex && on && !model.codexTrusted
                row(wait ? .orange : on ? .green : .gray, wait ? "Codex: chờ bạn tin cậy" : t.title, on ? "Ngắt" : "Nối") { model.toggle(t) }
                    .help(wait ? "Mở ChatGPT > Settings > Hooks và tin cậy các hook batonbar-hook. Trước đó Codex bỏ qua chúng." : "")
            }
            row(hud.enabled ? .green : .gray, "Âm lượng, độ sáng", hud.enabled ? "Tắt" : "Bật") { hud.enabled.toggle() }
            row(xdr.on ? .green : .gray, "Sáng XDR (tới 200%)", xdr.on ? "Tắt" : "Bật") { xdr.toggle() }
                .help("Mở khóa độ sáng HDR cho mọi nội dung. Dùng phím độ sáng để chỉnh từ 100 tới 200. Tự tắt khi pin còn \(Xdr.lowest)%.")
            row(awake.on ? .green : .gray, "Giữ máy thức", awake.on ? "Tắt" : "Bật") { awake.toggle() }
                .help("Máy vẫn chạy cả khi gập nắp. Tự tắt khi pin còn \(Awake.lowest)%.")
            row(.clear, "Tắt màn hình sau", awake.displayLabel) { awake.nextDisplay() }.opacity(awake.on ? 1 : 0.6)
                .help("Thời gian không dùng máy, chỉ áp dụng khi đang giữ máy thức. Bấm để đổi.")
            row(model.atLogin ? .green : .gray, "Tự mở khi đăng nhập", model.atLogin ? "Tắt" : "Bật") { model.toggleLogin() }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 3)
            Button { NSApp.terminate(nil) } label: {
                HoverRow(height: 32) { _ in
                    HStack { Image(systemName: "power").font(.system(size: 11, weight: .medium)); Text("Thoát BatonBar"); Spacer() }.foregroundStyle(Color(red: 1, green: 0.5, blue: 0.47))
                }
            }.buttonStyle(.plain)
        }
        .padding(6).frame(width: 250, height: PanelView.menuHeight)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
    }
    private func row(_ dot: Color, _ name: String, _ action: String, _ run: @escaping () -> Void) -> some View {
        HoverRow(height: 34) { _ in
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(name).lineLimit(1)
                Spacer()
                Pill(action, height: 22, run: run)
            }
        }
    }
}

struct ApprovalView: View {
    @ObservedObject var model: Model
    let approval: Approval
    static let height: CGFloat = 6 + 22 + 8 + 140 + 10 + 30 + 16
    // Khung này tự hiện ra, nên khóa nút một chút để không bấm nhầm khi đang bấm việc khác.
    private var armed: Bool { model.armed == approval.id }

    var body: some View {
        let code = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(approval.source) muốn dùng \(approval.tool)").font(.system(size: 13, weight: .semibold))
                Text(approval.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if model.approvals.count > 1 { Text("+\(model.approvals.count - 1) chờ").font(Theme.note).foregroundStyle(.orange) }
            }.frame(height: 22).padding(.bottom, 8)
            ScrollView {
                Text(verbatim: approval.body).font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 140).background(Color.black.opacity(0.45), in: code).clipShape(code)
            .overlay(code.strokeBorder(.white.opacity(0.09), lineWidth: 1).allowsHitTesting(false)).padding(.bottom, 10)
            HStack(spacing: 8) {
                Pill("Trả lời trong \(approval.source)", kind: .plain, height: 30) { model.decide(approval, "pass") }
                Spacer()
                Pill("Từ chối", kind: .danger, height: 30) { model.decide(approval, "deny") }
                if !approval.truncated {
                    Pill("Cho phép", kind: .primary, height: 30) { model.decide(approval, "allow") }
                }
            }.disabled(!armed).opacity(armed ? 1 : 0.45)
        }
        .font(Theme.body).padding(.horizontal, 18).padding(.top, 6)
        .task { try? await Task.sleep(for: .milliseconds(700)); model.armed = approval.id }
    }
}
