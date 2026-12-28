import Foundation

struct TransferError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var actions: [() -> Void] = []
    private var ended = false
    /// Việc nền đã dừng hẳn và dọn xong file tạm.
    var finished: Bool {
        get { lock.lock(); defer { lock.unlock() }; return ended }
        set { lock.lock(); ended = newValue; lock.unlock() }
    }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() {
        lock.lock(); value = true; let run = actions; actions = []; lock.unlock()
        run.forEach { $0() }
    }
    func onCancel(_ f: @escaping () -> Void) {
        lock.lock(); let already = value; if !already { actions.append(f) }; lock.unlock()
        if already { f() }
    }
}

/// Nhớ các file tạm đang dùng, để lần mở sau dọn nếu app hoặc máy bị tắt đột ngột. File tạm bị ẩn và có thể nặng
/// hàng trăm GB, nên người dùng khó biết vì sao ổ đầy.
enum Leftovers {
    private static let key = "tempFiles", lock = NSLock()
    nonisolated(unsafe) private static var live = Set<String>()   // của lần chạy này, không được đụng tới
    private static func edit(_ change: (inout [String]) -> Void) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        change(&list)
        list.isEmpty ? UserDefaults.standard.removeObject(forKey: key) : UserDefaults.standard.set(Array(list.suffix(100)), forKey: key)
    }
    static func add(_ u: URL) { lock.lock(); live.insert(u.path); edit { $0.append(u.path) }; lock.unlock() }
    static func remove(_ u: URL) { lock.lock(); live.remove(u.path); edit { $0.removeAll { $0 == u.path } }; lock.unlock() }

    /// Gọi lúc mở app và mỗi khi gắn thêm ổ. Chỉ xóa đúng các đường dẫn đã ghi, và tên phải là tên tạm do app đặt.
    static func clean() {
        DispatchQueue.global(qos: .utility).async {
            lock.lock(); let old = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { !live.contains($0) }; lock.unlock()
            for path in old {
                let u = URL(fileURLWithPath: path), ours = u.lastPathComponent.range(of: "^\\.batonbar-[0-9A-F]{8}([-.]|$)", options: .regularExpression) != nil
                if ours {
                    // Ổ đang rút ra: để dành tới lúc gắn lại.
                    guard FileManager.default.fileExists(atPath: u.deletingLastPathComponent().path) else { continue }
                    Transfer.discard(u)
                }
                var st = stat()
                if !ours || lstat(path, &st) != 0 { remove(u) }
            }
        }
    }
}

/// Chép/chuyển file nặng. Quy tắc: không bao giờ ghi đè, và chỉ xóa bản gốc khi bản mới đã khớp từng byte.
enum Transfer {
    /// `completed` được gọi sau mỗi mục đã xong hẳn, vì mục sau có thể lỗi hoặc bị hủy.
    /// `progress` nhận (việc đang làm, phần đã xong 0...1). Trả đường dẫn các bản mới.
    static func run(_ sources: [URL], to folder: URL, move: Bool, cancel: CancelFlag, completed: (URL) -> Void = { _ in },
                    progress: @escaping (String, Double?) -> Void) throws -> [URL] {
        let fm = FileManager.default
        let folder = folder.resolvingSymlinksInPath()
        var slow: [URL] = [], results: [URL] = []
        for s in sources {
            guard (try? fm.attributesOfItem(atPath: s.path)) != nil else { throw TransferError("Không còn thấy \(s.lastPathComponent)") }
            let real = s.resolvingSymlinksInPath().path
            if folder.path == real || folder.path.hasPrefix(real + "/") { throw TransferError("Không thể đưa thư mục vào chính nó") }
        }
        for s in sources {
            if cancel.isSet { throw CancellationError() }
            let parent = s.deletingLastPathComponent().resolvingSymlinksInPath()
            if move && parent.path == folder.path { results.append(s); completed(s); continue }   // đã ở đúng chỗ
            if !(move && sameCloud(s, folder)) { try download(s, folder, cancel, progress) }
            if let quick = try sameVolume(s, folder, move: move) { results.append(quick); completed(s) } else { slow.append(s) }
        }
        guard !slow.isEmpty else { return results }

        if move { try slow.forEach(checkRemovable) }
        let sizes = try slow.map(size)
        let total = max(sizes.reduce(0, +), 1)
        if let free = try fm.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? Int64, free < total {
            throw TransferError("Ổ đích thiếu \(ByteCountFormatter.string(fromByteCount: total - free, countStyle: .file))")
        }
        // Mỗi byte được chép một lần và đọc lại một lần để so.
        var finished: Int64 = 0
        for (s, bytes) in zip(slow, sizes) {
            let part = folder.appendingPathComponent(".batonbar-\(UUID().uuidString.prefix(8))-\(s.lastPathComponent)")
            Leftovers.add(part)
            defer { discard(part); Leftovers.remove(part) }   // sau khi đổi tên thì không còn gì để xóa
            let before = try stamp(s)
            let base = finished
            try copy(s, part, cancel) { progress("Đang chép", Double(base * 2 + $0) / Double(total * 2)) }
            try compare(s, part, cancel) { progress("Đang kiểm tra", Double(base * 2 + bytes + $0) / Double(total * 2)) }
            guard try stamp(s) == before else { throw TransferError("\(s.lastPathComponent) bị sửa trong lúc chép") }
            // File đang khóa thì bản tạm cũng bị khóa và không đổi tên được: mở khóa, đặt tên, rồi khóa lại.
            var st = stat()
            let locked = lstat(part.path, &st) == 0 && st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0
            if locked { lchflags(part.path, st.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)) }
            let target = try place(part, in: folder, name: s.lastPathComponent)
            if locked { lchflags(target.path, st.st_flags) }
            results.append(target)
            if move {
                do { try fm.removeItem(at: s) }
                catch { throw TransferError("\(s.lastPathComponent) đã sang nơi mới đầy đủ, nhưng chưa xóa hết được bản gốc") }
            }
            completed(s)
            finished += bytes
        }
        return results
    }

    /// Nằm trong Google Drive, iCloud Drive...: file có thể chưa ở trên máy, và chép vào xong vẫn còn phải tải lên.
    static func isCloud(_ u: URL) -> Bool { (try? URL(fileURLWithPath: u.path).resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false }

    /// Cùng một dịch vụ và cùng tài khoản đám mây. Dời file bên trong đó thì không phải tải về hay tải lên lại.
    static func sameCloud(_ a: URL, _ b: URL) -> Bool { isCloud(a) && isCloud(b) && CloudUpload.account(a) == CloudUpload.account(b) }

    /// File chỉ có trên mạng: bảo Drive tải về trước, để thấy tiến độ và hủy được. Nếu không, lệnh chép sẽ đứng im tới khi tải xong.
    private static func download(_ s: URL, _ folder: URL, _ cancel: CancelFlag, _ progress: (String, Double?) -> Void) throws {
        guard isCloud(s) else { return }
        let dataless = UInt32(0x4000_0000)   // SF_DATALESS
        var left = try entries(s).filter { isFile($0.st) && $0.st.st_flags & dataless != 0 }.map { (path: full(s, $0.path), size: $0.st.st_size) }
        guard !left.isEmpty else { return }
        let total = left.reduce(0) { $0 + $1.size }, count = left.count
        for place in [s.deletingLastPathComponent(), folder] {
            if let free = try FileManager.default.attributesOfFileSystem(forPath: place.path)[.systemFreeSize] as? Int64, free < total {
                throw TransferError("Không đủ chỗ để tải \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) từ đám mây về")
            }
        }
        for f in left { try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: f.path)) }
        while true {
            try left.removeAll { f in
                var st = stat()
                guard lstat(f.path, &st) == 0 else { throw TransferError("Không còn thấy \((f.path as NSString).lastPathComponent)") }
                if st.st_flags & dataless == 0 { return true }
                if let e = try? URL(fileURLWithPath: f.path).resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]).ubiquitousItemDownloadingError { throw TransferError("Không tải được từ đám mây: \(e.localizedDescription)") }
                return false
            }
            if left.isEmpty { return }
            // macOS không cho biết đã tải được bao nhiêu phần của một file, nên một file thì không hiện phần trăm.
            progress(count > 1 ? "Đang tải từ đám mây về, còn \(left.count)/\(count) file" : "Đang chờ tải từ đám mây về", count > 1 ? 1 - Double(left.reduce(0) { $0 + $1.size }) / Double(max(total, 1)) : nil)
            if cancel.isSet { throw CancellationError() }
            usleep(200_000)
        }
    }

    /// Đổi tên hoặc nhân bản APFS, gần như tức thì. nil nghĩa là khác ổ hoặc ổ không hỗ trợ.
    private static func sameVolume(_ s: URL, _ folder: URL, move: Bool) throws -> URL? {
        var a = stat(), b = stat()
        guard lstat(s.path, &a) == 0, stat(folder.path, &b) == 0 else { throw TransferError("Không mở được \(folder.lastPathComponent)") }
        guard a.st_dev == b.st_dev else { return nil }
        for name in names(s.lastPathComponent) {
            let target = folder.appendingPathComponent(name)
            let ok = move ? renamex_np(s.path, target.path, UInt32(RENAME_EXCL)) : clonefile(s.path, target.path, 0)
            if ok == 0 { return target }
            if errno == EEXIST { continue }
            if [ENOTSUP, EXDEV, EINVAL].contains(errno) { return nil }
            throw TransferError(String(cString: strerror(errno)))
        }
        throw TransferError("Quá nhiều file trùng tên")
    }

    /// Đặt file vào tên cuối cùng, không ghi đè.
    static func place(_ part: URL, in folder: URL, name: String, exclusive: Bool = true) throws -> URL {
        for n in names(name) {
            let target = folder.appendingPathComponent(n)
            if exclusive {
                if renamex_np(part.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
                if errno == EEXIST { continue }
                guard errno == ENOTSUP || errno == EINVAL else { throw TransferError(String(cString: strerror(errno))) }
            }
            // Ổ không hỗ trợ RENAME_EXCL (một số ổ mạng): giữ chỗ bằng một mục rỗng mà hệ thống chỉ cho tạo khi
            // tên còn trống, rồi thay chính mục đó. Nhờ vậy không thể đè lên file người khác vừa tạo.
            var st = stat()
            guard lstat(part.path, &st) == 0 else { throw TransferError(String(cString: strerror(errno))) }
            let folderPart = st.st_mode & S_IFMT == S_IFDIR
            if folderPart {
                if mkdir(target.path, 0o700) != 0 { if errno == EEXIST { continue }; throw TransferError(String(cString: strerror(errno))) }
            } else {
                let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                if fd < 0 { if errno == EEXIST { continue }; throw TransferError(String(cString: strerror(errno))) }
                close(fd)
            }
            guard rename(part.path, target.path) == 0 else {
                let code = errno
                if folderPart { rmdir(target.path) } else if lstat(target.path, &st) == 0, st.st_size == 0 { unlink(target.path) }
                throw TransferError(String(cString: strerror(code)))
            }
            return target
        }
        throw TransferError("Quá nhiều file trùng tên")
    }

    /// "clip.mp4", "clip 2.mp4", "clip 3.mp4"...
    private static func names(_ name: String) -> [String] {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        return [name] + (2...999).map { ext.isEmpty ? "\(name) \($0)" : "\(stem) \($0).\(ext)" }
    }

    /// Mọi thứ bên trong (file, thư mục, liên kết), theo đường dẫn tương đối; "" là chính nó. Không đi theo liên kết.
    private static func entries(_ root: URL) throws -> [(path: String, st: stat)] {
        func look(_ sub: String) throws -> stat {
            var st = stat()
            guard lstat(full(root, sub), &st) == 0 else { throw TransferError("Không đọc được \(sub.isEmpty ? root.lastPathComponent : sub): \(String(cString: strerror(errno)))") }
            return st
        }
        let top = try look("")
        guard top.st_mode & S_IFMT == S_IFDIR else { return [("", top)] }
        return try [("", top)] + FileManager.default.subpathsOfDirectory(atPath: root.path).map { ($0, try look($0)) }
    }
    private static func isFile(_ st: stat) -> Bool { st.st_mode & S_IFMT == S_IFREG }
    private static func full(_ root: URL, _ sub: String) -> String { sub.isEmpty ? root.path : root.path + "/" + sub }

    static func size(_ root: URL) throws -> Int64 { try entries(root).reduce(0) { isFile($1.st) ? $0 + $1.st.st_size : $0 } }
    private static func stamp(_ root: URL) throws -> [String] {
        try entries(root).map { "\($0.path)|\($0.st.st_mode)|\($0.st.st_size)|\($0.st.st_mtimespec.tv_sec).\($0.st.st_mtimespec.tv_nsec)" }
    }

    /// Kiểm tra trước khi chép: nếu sẽ không xóa được bản gốc thì dừng ngay, không để tới lúc xóa dở.
    private static func checkRemovable(_ root: URL) throws {
        func fail(_ why: String) -> TransferError { TransferError("\(root.lastPathComponent) \(why) nên không chuyển được. Hãy dùng Chép tới.") }
        guard access(root.deletingLastPathComponent().path, W_OK) == 0 else { throw fail("nằm trong thư mục chỉ đọc") }
        for e in try entries(root) {
            if e.st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0 { throw fail("có mục đang bị khóa") }
            if e.st.st_mode & S_IFMT == S_IFDIR, access(full(root, e.path), W_OK | X_OK) != 0 { throw fail("có thư mục chỉ đọc") }
        }
    }

    /// Xóa bản tạm do chính app tạo, kể cả khi nó mang theo quyền chỉ đọc hoặc khóa của bản gốc.
    static func discard(_ part: URL) {
        var st = stat()
        guard lstat(part.path, &st) == 0, (try? FileManager.default.removeItem(at: part)) == nil else { return }
        func open(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0 else { return }
            lchflags(path, 0)
            guard st.st_mode & S_IFMT == S_IFDIR else { return }
            chmod(path, 0o700)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] { open(path + "/" + name) }
        }
        open(part.path)
        try? FileManager.default.removeItem(at: part)
    }

    /// Nhãn màu, thông tin Finder và resource fork: những thứ mất đi thì người dùng nhận ra.
    private static func extras(_ path: String) -> [Data?] {
        ["com.apple.metadata:_kMDItemUserTags", "com.apple.FinderInfo", "com.apple.ResourceFork"].map { name in
            let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard n > 0 else { return nil }
            var d = Data(count: n)
            let got = d.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
            return got == n && d.contains { $0 != 0 } ? d : nil
        }
    }

    private final class CopyContext {
        var done: Int64 = 0, current: Int64 = 0, code: Int32 = 0, stage: Int32 = 0
        let cancel: CancelFlag, report: (Int64) -> Void
        init(_ c: CancelFlag, _ r: @escaping (Int64) -> Void) { cancel = c; report = r }
    }

    private static func copy(_ s: URL, _ d: URL, _ cancel: CancelFlag, _ report: @escaping (Int64) -> Void) throws {
        let context = CopyContext(cancel, report)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            let c = Unmanaged<CopyContext>.fromOpaque(ctx!).takeUnretainedValue()
            if c.cancel.isSet { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR { c.code = errno; c.stage = what; return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA {
                var n: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n)
                if stage == COPYFILE_PROGRESS { c.current = n; c.report(c.done + n) }
                if stage == COPYFILE_FINISH { c.done += n; c.current = 0; c.report(c.done) }
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        try withExtendedLifetime(context) {
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
            if copyfile(s.path, d.path, state, flags) != 0 {
                let code = context.code != 0 ? context.code : errno   // lúc trả về, errno chỉ còn là "đã hủy"
                if cancel.isSet { throw CancellationError() }
                throw TransferError("Chép lỗi: \(String(cString: strerror(code)))")
            }
        }
    }

    /// Đọc lại cả hai bản từ ổ đĩa (bỏ qua bộ nhớ đệm) và so từng byte.
    private static func compare(_ a: URL, _ b: URL, _ cancel: CancelFlag, _ report: (Int64) -> Void) throws {
        let source = try entries(a), copied = Dictionary(try entries(b).map { ($0.path, $0.st) }, uniquingKeysWith: { x, _ in x })
        for e in source {
            guard let other = copied[e.path], other.st_mode & S_IFMT == e.st.st_mode & S_IFMT else { throw TransferError("Bản chép thiếu \(e.path), đã giữ nguyên bản gốc") }
            if e.st.st_mode & S_IFMT == S_IFLNK {
                let fm = FileManager.default
                guard try fm.destinationOfSymbolicLink(atPath: full(a, e.path)) == fm.destinationOfSymbolicLink(atPath: full(b, e.path)) else { throw TransferError("Liên kết \(e.path) không khớp, đã giữ nguyên bản gốc") }
            }
            guard extras(full(a, e.path)) == extras(full(b, e.path)) else { throw TransferError("Ổ đích không giữ được nhãn màu hoặc thông tin Finder, đã giữ nguyên bản gốc") }
        }
        let list = source.filter { isFile($0.st) }.map(\.path)
        let chunk = 8 << 20
        let x = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        let y = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { x.deallocate(); y.deallocate() }
        func fill(_ fd: Int32, _ p: UnsafeMutableRawPointer) throws -> Int {
            var n = 0
            while n < chunk {
                let r = read(fd, p + n, chunk - n)
                if r < 0 { throw TransferError("Đọc lại bị lỗi: \(String(cString: strerror(errno)))") }
                if r == 0 { break }
                n += r
            }
            return n
        }
        var done: Int64 = 0
        for f in list {
            let fa = open(full(a, f), O_RDONLY), fb = open(full(b, f), O_RDONLY)
            defer { close(fa); close(fb) }
            guard fa >= 0, fb >= 0 else { throw TransferError("Không mở được để kiểm tra") }
            if fcntl(fb, F_FULLFSYNC) != 0 { fsync(fb) }
            _ = fcntl(fa, F_NOCACHE, 1); _ = fcntl(fb, F_NOCACHE, 1)
            while true {
                if cancel.isSet { throw CancellationError() }
                let n = try fill(fa, x), m = try fill(fb, y)
                guard n == m, memcmp(x, y, n) == 0 else { throw TransferError("Bản chép không khớp bản gốc, đã giữ nguyên bản gốc") }
                if n == 0 { break }
                done += Int64(n); report(done)
            }
        }
    }
}
