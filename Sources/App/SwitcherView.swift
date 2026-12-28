import SwiftUI

struct WindowSwitcherModule: NotchModule {
    let model: Model
    let id = "windows", priority = 0, tab = Tab.windows
    var isActive: Bool { false }
    var compactView: AnyView { AnyView(EmptyView()) }
    static let width = PanelView.width - Theme.side * 2 - Theme.cardPad * 2
    var expandedHeight: CGFloat { model.switcher.trusted ? 28 + Theme.gap + SwitcherView.height(model.switcher, width: Self.width) + Theme.cardPad * 2 : 96 }
    var expandedView: AnyView { AnyView(SwitcherTab(switcher: model.switcher)) }
}

/// Tab "Cửa sổ" khi rê chuột: bấm để chuyển, có nút đóng, đổi được kiểu hiển thị.
struct SwitcherTab: View {
    @ObservedObject var switcher: Switcher
    var body: some View {
        if switcher.trusted {
            VStack(spacing: Theme.gap) {
                HStack {
                    Text(switcher.altTabRunning ? "Tắt AltTab để dùng ⌘ Tab ở đây" : "⌘ Tab để chuyển nhanh").font(Theme.note)
                        .foregroundStyle(switcher.altTabRunning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(1)
                    Spacer()
                    SegmentedPill(items: [.init(value: SwitcherStyle.icons, symbol: "square.grid.2x2", title: nil, label: "Kiểu biểu tượng"),
                                          .init(value: .titles, symbol: "list.bullet", title: nil, label: "Kiểu tiêu đề")],
                                  selection: switcher.style, height: 22, pad: 9) { switcher.style = $0 }
                }.padding(.leading, 8).frame(height: 28)
                SwitcherView(switcher: switcher, width: WindowSwitcherModule.width, closable: true)
                    .frame(maxWidth: .infinity).padding(Theme.cardPad).card()
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Cần quyền Trợ năng để thấy và chuyển cửa sổ. Không cần quyền quay màn hình.").foregroundStyle(.secondary).lineLimit(2)
                Pill("Mở cài đặt quyền", symbol: "lock.open") { switcher.askPermission() }
            }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).card()
        }
    }
}

struct SwitcherView: View {
    @ObservedObject var switcher: Switcher
    let width: CGFloat, closable: Bool
    private static let tile: CGFloat = 56, line: CGFloat = 34, maxRows = 3, maxLines = 10

    private static func columns(_ width: CGFloat) -> Int { max(Int(width / tile), 1) }
    static func height(_ s: Switcher, width: CGFloat) -> CGFloat {
        let n = s.windows.count
        if n == 0 { return 40 }
        if s.style == .titles { return CGFloat(min(n, maxLines)) * line }
        let c = columns(width)
        return CGFloat(min((n + c - 1) / c, maxRows)) * tile + 26
    }

    var body: some View {
        if switcher.windows.isEmpty {
            Text("Không có cửa sổ nào đang mở").foregroundStyle(.secondary).frame(height: 40)
        } else {
            ScrollViewReader { proxy in
                Group { if switcher.style == .icons { icons } else { titles } }
                    .onChange(of: switcher.selected) { _, i in
                        if switcher.windows.indices.contains(i) { proxy.scrollTo(switcher.windows[i].id) }
                    }
            }
        }
    }

    private var current: WindowInfo? { switcher.windows.indices.contains(switcher.selected) ? switcher.windows[switcher.selected] : nil }

    private var icons: some View {
        VStack(spacing: 0) {
            let c = Self.columns(width), all = (switcher.windows.count + c - 1) / c, rows = min(all, Self.maxRows)
            Group {
                if all > rows { ScrollView { grid(c) }.scrollIndicators(.hidden) } else { grid(c) }
            }.frame(height: CGFloat(rows) * Self.tile)
            HStack(spacing: 6) {
                if let c = current {
                    Text(c.title).font(Theme.title).lineLimit(1).truncationMode(.middle)
                    if c.title != c.app { Text("·  \(c.app)").foregroundStyle(.secondary).fixedSize() }
                }
            }.padding(.horizontal, 8).frame(height: 26)
        }
    }

    private func grid(_ c: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: switcher.windows.count, by: c)), id: \.self) { start in
                HStack(spacing: 0) {
                    ForEach(Array(switcher.windows.enumerated())[start..<min(start + c, switcher.windows.count)], id: \.element.id) { i, w in
                        WindowTile(window: w, on: i == switcher.selected, closable: closable, switcher: switcher, index: i).equatable()
                            .frame(width: Self.tile, height: Self.tile).id(w.id)
                    }
                }
            }
        }.frame(maxWidth: .infinity)
    }

    private var titles: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(switcher.windows.enumerated()), id: \.element.id) { i, w in
                    let on = i == switcher.selected
                    HStack(spacing: 8) {
                        Button { switcher.activate(w) } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: w.icon).resizable().frame(width: 20, height: 20).opacity(w.minimized ? 0.5 : 1)
                                Text(w.title).fontWeight(on ? .medium : .regular).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                Spacer(minLength: 8)
                                if w.title != w.app { Text(w.app).font(Theme.note).foregroundStyle(.secondary).lineLimit(1) }
                                if w.minimized { Text("thu nhỏ").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 1).background(.white.opacity(0.10), in: Capsule()).fixedSize() }
                            }.frame(maxHeight: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if closable && on { IconButton("xmark", "Đóng cửa sổ", size: 20) { switcher.close(w) } }
                    }.padding(.horizontal, 8).frame(height: Self.line)
                        .background(.white.opacity(on ? 0.14 : 0), in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
                        .onHover { if $0 { switcher.highlight(i) } }.id(w.id)
                }
            }
        }.scrollIndicators(.hidden).frame(height: CGFloat(min(switcher.windows.count, Self.maxLines)) * Self.line)
    }
}

/// So sánh được, nên đổi lựa chọn chỉ vẽ lại hai ô liên quan thay vì cả lưới.
struct WindowTile: View, Equatable {
    let window: WindowInfo, on: Bool, closable: Bool, switcher: Switcher, index: Int
    @Environment(\.accessibilityReduceMotion) private var still
    nonisolated static func == (a: WindowTile, b: WindowTile) -> Bool {
        a.window.id == b.window.id && a.window.title == b.window.title && a.window.minimized == b.window.minimized && a.on == b.on && a.index == b.index
    }
    var body: some View {
        Image(nsImage: window.icon).resizable().frame(width: 40, height: 40).opacity(window.minimized ? 0.5 : 1)
            .frame(width: 50, height: 50)
            .background { if on { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.white.opacity(0.14)) } }
            .overlay { if on { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1) } }
            .scaleEffect(on && !still ? 1.06 : 1).animation(still ? nil : .easeOut(duration: 0.1), value: on)
            .frame(width: 56, height: 56).contentShape(Rectangle())
            .onTapGesture { switcher.activate(window) }
            .accessibilityElement().accessibilityLabel("\(window.title), \(window.app)")
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityAction { switcher.activate(window) }
            .overlay(alignment: .topTrailing) {
                if closable && on {
                    Button { switcher.close(window) } label: {
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Color(white: 0.3)).font(.system(size: 16))
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Đóng cửa sổ")
                }
            }
            .onHover { if $0 { switcher.highlight(index) } }
    }
}
