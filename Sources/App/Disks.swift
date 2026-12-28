import AppKit
import SwiftUI

struct DiskWarning: Equatable, Identifiable {
    let id: String, name: String, free: Int64, critical: Bool
}

enum Disks {
    /// Sắp đầy khi còn dưới 10%, tối đa 50 GB (khoảng 6–12 clip gốc). Nguy cấp khi còn dưới một phần ba mức đó.
    static func warning(id: String, name: String, free: Int64, total: Int64, wasLow: Bool) -> DiskWarning? {
        let limit = min(total / 10, 50_000_000_000)
        // Đã cảnh báo thì chờ trống hơn 20% mới tắt, để không nhấp nháy quanh ngưỡng.
        guard free < (wasLow ? limit / 5 * 6 : limit) else { return nil }
        return DiskWarning(id: id, name: name, free: free, critical: free < limit / 3)
    }

    /// Ổ khởi động và các ổ ngoài từ 200 GB; bỏ qua thẻ nhớ và file .dmg vì chúng đầy là chuyện thường.
    static func check(previous: [DiskWarning]) -> [DiskWarning] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsLocalKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys), v.volumeIsLocal == true, let total = v.volumeTotalCapacity else { return nil }
            let root = v.volumeIsRootFileSystem == true
            guard root || (v.volumeIsReadOnly == false && total >= 200_000_000_000) else { return nil }
            // Số "important" tính cả phần macOS tự dọn được, giống số Finder hiện; ổ ngoài thường trả 0.
            let free = max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
            return warning(id: url.path, name: v.volumeName ?? url.lastPathComponent, free: free, total: Int64(total),
                           wasLow: previous.contains { $0.id == url.path })
        }
    }
}

extension Model {
    func checkDisks() {
        let previous = disks
        Task.detached {
            let now = Disks.check(previous: previous)
            await MainActor.run { self.updateDisks(now) }
        }
    }

    func updateDisks(_ now: [DiskWarning]) {
        // Chỉ báo khi mới xuống dưới ngưỡng hoặc chuyển sang nguy cấp.
        for d in now where !disks.contains(where: { $0.id == d.id && ($0.critical || !d.critical) }) {
            show(Toast(symbol: "externaldrive.badge.exclamationmark", good: false, title: "\(d.name) sắp đầy", text: "Còn \(gigabytes(d.free))"))
        }
        if disks != now { disks = now }
    }
}

func gigabytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

struct DisksModule: NotchModule {
    let model: Model
    let id = "disks", priority = 45
    var isActive: Bool { model.disks.contains(where: \.critical) }
    var expandedHeight: CGFloat { CGFloat(min(model.disks.count, 2)) * 32 }
    var compactView: AnyView {
        AnyView(Image(systemName: "externaldrive.fill").symbolRenderingMode(.monochrome).foregroundStyle(.red).accessibilityLabel("Ổ đĩa sắp đầy"))
    }
    var expandedView: AnyView {
        AnyView(VStack(spacing: 0) {
            ForEach(model.disks.sorted { $0.free < $1.free }.prefix(2)) { d in
                Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!) } label: {
                    HoverRow(height: 32) { _ in
                        HStack(spacing: 8) {
                            Image(systemName: "externaldrive.fill").symbolRenderingMode(.monochrome).frame(width: 16)
                            Text("\(d.name) sắp đầy").font(Theme.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text("còn \(gigabytes(d.free))").font(Theme.note).monospacedDigit().fixedSize()
                        }.foregroundStyle(d.critical ? Color(red: 1, green: 0.42, blue: 0.4) : .orange)
                    }
                }.buttonStyle(.plain).help("Mở cài đặt Dung lượng")
            }
        })
    }
}
