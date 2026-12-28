import Foundation

/// Theo dõi app đám mây (Google Drive, iCloud Drive...) tải file lên sau khi BatonBar đã đặt file vào thư mục của nó.
/// Chỉ hỏi trạng thái qua macOS, không tự tải gì.
enum CloudUpload {
    static func name(_ folder: URL) -> String {
        let p = folder.path
        if p.contains("/Mobile Documents/") { return "iCloud Drive" }
        guard let r = p.range(of: "/Library/CloudStorage/") else { return "đám mây" }
        let provider = p[r.upperBound...].prefix { $0 != "-" && $0 != "/" }
        return provider == "GoogleDrive" ? "Google Drive" : String(provider)
    }

    /// Phân biệt dịch vụ và tài khoản. Bàn làm việc và Tài liệu có thể được iCloud đồng bộ, nên mọi chỗ ngoài CloudStorage coi là iCloud.
    static func account(_ u: URL) -> String {
        let p = u.resolvingSymlinksInPath().path
        guard let r = p.range(of: "/Library/CloudStorage/") else { return "iCloud" }
        return String(p[r.upperBound...].prefix { $0 != "/" })
    }

    /// File cần chờ. Bỏ file ẩn như .DS_Store vì app đám mây thường không tải chúng lên.
    private static func files(_ roots: [URL]) -> [(url: URL, size: Int64)] {
        roots.flatMap { root -> [(url: URL, size: Int64)] in
            let inside = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
            return ([""] + inside).compactMap { sub in
                guard !sub.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "Icon\r" }) else { return nil }
                let path = sub.isEmpty ? root.path : root.path + "/" + sub
                var st = stat()
                guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
                return (URL(fileURLWithPath: path), st.st_size)
            }
        }
    }

    /// Chờ tới khi mọi file đã lên. Trả câu báo kết quả.
    static func wait(_ roots: [URL], name: String, cancel: CancelFlag, report: (String, Double?) -> Void) throws -> String {
        var left = files(roots), missing = 0
        let count = left.count, total = max(left.reduce(0) { $0 + $1.size }, 1)
        let keys: Set<URLResourceKey> = [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey]
        while true {
            report("Đang tải lên \(name)" + (count > 1 ? ", còn \(left.count)/\(count) file" : ""),
                   count > 1 ? 1 - Double(left.reduce(0) { $0 + $1.size }) / Double(total) : nil)
            // Chờ trước rồi mới hỏi: ngay sau khi chép, app đám mây có thể chưa kịp nhận ra file mới.
            for _ in 0..<10 {
                if cancel.isSet { throw JobStopped(text: "Đã thôi theo dõi", cancelled: true, vanish: true) }
                usleep(100_000)
            }
            var problem: String?
            left.removeAll { f in
                guard FileManager.default.fileExists(atPath: f.url.path) else { missing += 1; return true }
                let v = try? URL(fileURLWithPath: f.url.path).resourceValues(forKeys: keys)
                if let e = v?.ubiquitousItemUploadingError { problem = e.localizedDescription }
                return v?.ubiquitousItemIsUploaded == true
            }
            if left.isEmpty {
                // File bị dời hoặc xóa trong lúc chờ thì không thể khẳng định nó đã lên.
                if missing > 0 { throw JobStopped(text: "\(missing) file không còn ở chỗ cũ nên không rõ đã lên chưa", cancelled: false) }
                return "Đã tải lên \(name) xong"
            }
            if let problem { report("\(name) báo lỗi, sẽ tự thử lại: \(problem)", nil); usleep(2_000_000) }
        }
    }
}
