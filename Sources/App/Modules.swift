import SwiftUI

/// Một loại nội dung của tai thỏ. Thêm tính năng mới: viết một module rồi thêm vào `modules(_:)`.
/// Khi thu gọn, module đang hoạt động có `priority` cao nhất nằm bên trái, kế tiếp nằm bên phải.
/// Khi mở rộng, các module xếp từ trên xuống theo cùng thứ tự.
@MainActor
protocol NotchModule {
    var tab: Tab { get }                  // mặc định là .home
    var id: String { get }
    var priority: Int { get }
    var card: String { get }              // các module cùng tên thẻ nằm chung một thẻ; mặc định mỗi module một thẻ
    var isActive: Bool { get }
    var compactView: AnyView { get }
    var expandedView: AnyView { get }
    var expandedHeight: CGFloat { get }   // 0 nghĩa là không có gì để hiện
}

extension NotchModule {
    var tab: Tab { .home }
    var card: String { id }
}

enum Tab: String, CaseIterable {
    case windows, home, notes, clipboard, rewind
    var title: String { ["windows": "Cửa sổ", "home": "Tổng quan", "notes": "Ghi chú", "clipboard": "Clipboard", "rewind": "Mốc"][rawValue]! }
    var symbol: String { ["windows": "macwindow.on.rectangle", "home": "square.grid.2x2", "notes": "note.text", "clipboard": "doc.on.clipboard", "rewind": "clock.arrow.circlepath"][rawValue]! }
}

@MainActor
func modules(_ model: Model) -> [any NotchModule] {
    let all: [any NotchModule] = [SessionsModule(model: model), RenderModule(render: model.render), ActivitiesModule(model: model),
                                   TrayModule(model: model), DisksModule(model: model), NotesModule(model: model), ClipboardModule(model: model),
                                   WindowSwitcherModule(model: model), AwakeModule(on: model.awake.on), RewindModule(model: model), TicketsModule(model: model), ProjectsModule(model: model)]
    return all.sorted { $0.priority > $1.priority }
}

struct SessionsModule: NotchModule {
    let model: Model
    let id = "sessions", priority = 100, card = "work"

    /// Hiện khi ô chat đang mở của một app đang chạy, đang chờ, hoặc vừa xong trong 30 giây.
    var isActive: Bool {
        model.shown.contains {
            $0.state == .running || $0.state == .waiting || Date().timeIntervalSince($0.changed) < 30
        }
    }
    var expandedHeight: CGFloat { CGFloat(max(1, min(model.sessions.count, 6))) * rowHeight }

    var compactView: AnyView {
        // Ưu tiên phiên cần chú ý khi có hơn 3, rồi xếp theo tên app để logo không nhảy chỗ.
        let top = model.shown.sorted { $0.state.priority < $1.state.priority }.prefix(3).sorted { ($0.source, $0.id) < ($1.source, $1.id) }
        return AnyView(HStack(spacing: 2) {
            ForEach(top) { s in
                SessionMark(source: s.source, state: s.state, compact: true).accessibilityElement()
                    .accessibilityLabel("\(s.source), \(s.name): \(s.state.label)")
            }
        })
    }

    var expandedView: AnyView {
        AnyView(VStack(spacing: 0) {
            if model.sessions.isEmpty {
                Text(model.connected.isEmpty ? "Chưa nối với AI nào, bấm bánh răng để nối" : "Chưa có phiên nào hoạt động")
                    .foregroundStyle(.secondary).frame(height: rowHeight)
            }
            ForEach(model.sessions.sorted { $0.changed > $1.changed }.prefix(6)) { s in
                Button { model.openApp(s.pids) } label: {
                    HoverRow(height: rowHeight) { _ in
                        HStack(spacing: 8) {
                            SessionMark(source: s.source, state: s.state)
                            Text(s.name).font(Theme.title).lineLimit(1).layoutPriority(1)
                            Text(s.source).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.source(s.source)).padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.source(s.source).opacity(0.14), in: Capsule()).fixedSize()
                            Text(s.detail).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(s.state.label).font(Theme.note).foregroundStyle(s.state.color).fixedSize()
                                .padding(.trailing, s.artifact == nil ? 0 : 24)
                        }
                    }
                }.buttonStyle(.plain).help("Mở ứng dụng đang chạy phiên này\n\(s.folder)")
                    // Nằm ngoài nút của cả dòng, nên bấm vào đây không mở ứng dụng.
                    .overlay(alignment: .trailing) {
                        if let f = s.artifact {
                            IconButton("doc.text.magnifyingglass", "Xem kết quả trong Finder: \(f.lastPathComponent)") { model.revealArtifact(s) }.padding(.trailing, 6)
                        }
                    }
            }
        })
    }
}

struct RenderModule: NotchModule {
    let render: Render?
    let id = "render", priority = 50, card = "work"
    var isActive: Bool { render != nil }
    var expandedHeight: CGFloat { render == nil ? 0 : 50 }

    var compactView: AnyView {
        AnyView(Text("\(render?.percent ?? 0)%").font(.system(size: 12, weight: .semibold)).monospacedDigit())
    }
    var expandedView: AnyView {
        guard let r = render else { return AnyView(EmptyView()) }
        return AnyView(VStack(spacing: 6) {
            HStack {
                Image(systemName: "film").foregroundStyle(.secondary)
                Text(r.name).font(Theme.title).lineLimit(1)
                Spacer()
                Text(eta(r.etaMs)).font(Theme.note).foregroundStyle(.secondary)
                Text("\(r.percent)%").font(Theme.note).monospacedDigit()
            }
            ProgressLine(percent: r.percent, color: .orange)
        }.padding(.horizontal, 8).frame(height: 50))
    }
}

/// Các việc có tiến độ: lệnh terminal gửi bằng batonbar-ctl, và việc chép/nén/tải của khay.
struct ActivitiesModule: NotchModule {
    let model: Model
    let id = "activities", priority = 40, card = "work"

    private func rank(_ a: Activity) -> Int { a.state != .running ? 2 : a.queued ? 1 : 0 }
    /// Đang chạy, rồi đang chờ, rồi đã xong; việc chờ xếp theo lượt, còn lại mới nhất trước.
    private var shown: [Activity] {
        Array(model.activities.sorted {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            return $0.queued ? $0.started < $1.started : $0.started > $1.started
        }.prefix(3))
    }
    var isActive: Bool {
        model.activities.contains { $0.state == .running || Date().timeIntervalSince($0.changed) < 30 }
    }
    private var hidden: Int { model.activities.count - shown.count }
    var expandedHeight: CGFloat { CGFloat(shown.count) * 40 + (hidden > 0 ? 24 : 0) }

    var compactView: AnyView {
        guard let a = shown.first else { return AnyView(EmptyView()) }
        if a.state == .running, let p = a.percent {
            return AnyView(Text("\(p)%").font(.system(size: 12, weight: .semibold)).monospacedDigit())
        }
        return AnyView(Image(systemName: a.symbol).symbolRenderingMode(.monochrome).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(a.state.color).accessibilityLabel("\(a.title): \(a.state.label)"))
    }

    var expandedView: AnyView {
        AnyView(VStack(spacing: 0) {
            ForEach(shown) { a in
                HoverRow(height: 40) { _ in
                    HStack(spacing: 6) {
                        Button { a.reveal.isEmpty ? model.openApp(a.pids) : NSWorkspace.shared.activateFileViewerSelecting(a.reveal) } label: {
                            VStack(spacing: 5) {
                                HStack(spacing: 8) {
                                    Image(systemName: a.symbol).symbolRenderingMode(.monochrome).frame(width: 16).foregroundStyle(a.state.color)
                                    Text(a.title).font(Theme.title).lineLimit(1)
                                    Text(a.text).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(elapsed(a)).font(Theme.note).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                                    if a.state != .running { Text(a.state.label).font(Theme.note).foregroundStyle(a.state.color).fixedSize() }
                                    else if let p = a.percent { Text("\(p)%").font(Theme.note).monospacedDigit().fixedSize() }
                                }
                                if a.state == .running, let p = a.percent { ProgressLine(percent: p, color: a.state.color) }
                            }.frame(height: 40).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(a.reveal.isEmpty ? "Mở ứng dụng đang chạy lệnh này" : "Hiện trong Finder")
                        if let cancel = a.cancel {
                            IconButton("xmark", a.cancelLabel) { cancel.set() }
                        } else if a.state == .failed {
                            IconButton("xmark", "Ẩn") { model.activities.removeAll { $0.id == a.id } }
                        }
                    }
                }
            }
            if hidden > 0 {
                HStack {
                    Text("và \(hidden) việc nữa").foregroundStyle(.secondary)
                    Spacer()
                    if model.activities.contains(where: { $0.cancel != nil }) {
                        Button("Hủy tất cả") { model.activities.compactMap(\.cancel).forEach { $0.set() } }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }.font(Theme.note).padding(.horizontal, 8).frame(height: 24)
            }
        })
    }

    private func elapsed(_ a: Activity) -> String {
        let s = Int((a.state == .running ? Date() : a.changed).timeIntervalSince(a.started))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
