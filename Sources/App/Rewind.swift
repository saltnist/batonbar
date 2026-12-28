import Foundation

/// Cỗ máy thời gian: trước mỗi lượt AI, chép (clone APFS) các thư mục được bảo vệ; xong lượt thì so sánh để biết file nào đã đổi.
/// Mọi việc chạy trên một hàng đợi, nên bản chụp, so sánh và trả lại không bao giờ chen nhau.

/// Dấu nhận biết của một file. Bản clone giữ nguyên kích thước, giờ sửa và quyền, nên so được thẳng với bản gốc.
struct FileMark: Codable, Equatable { var size: Int64, sec: Int, nsec: Int, mode: UInt16 }

struct FileChange: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case edited, added, deleted }
    let path: String, kind: Kind
    let after: FileMark?   // file lúc lượt kết thúc; nil nếu đã bị xóa
    var id: String { path }
}

struct Turn: Codable, Equatable, Identifiable {
    let id: String, folder: String, source: String, session: String, start: Date
    var name: String
    var end: Date?
    var overlap = false          // có lượt khác chạy cùng lúc trên cùng thư mục
    var large: [String] = []     // file quá lớn, không được lưu
    var changes: [FileChange] = []
    var planned: [String]?       // chỉ mốc hoàn tác: các file BatonBar định đổi, ghi trước khi đổi để app bị tắt ngang vẫn biết
    var isUndo: Bool { source == RewindStore.undoSource }
}

enum FileStatus: Equatable { case ready, changedLater, restored, blocked(String) }

struct RewindError: Error { let text: String; init(_ t: String) { text = t } }

final class RewindStore: @unchecked Sendable {
    static let undoSource = "Trả lại"
    /// Thư mục tạo lại được hoặc không được đụng tới. Dùng chung cho lúc chụp, lúc so sánh và lúc trả lại.
    static let skipped: Set<String> = [".git", "node_modules", ".venv", "build", ".build", "__pycache__"]
    static let maxFile: Int64 = 50_000_000, maxFiles = 20_000, maxAge: TimeInterval = 7 * 86400
    static let minFree: Int64 = 5_000_000_000
    var maxTotal: Int64 = 1_000_000_000
    var beforeCheck: () -> Void = {}   // chỉ dùng khi thử: giả lập app khác ghi vào đúng lúc tráo file

    let root: String
    let queue = DispatchQueue(label: "io.github.saltnist.batonbar.rewind", qos: .userInitiated)
    var changed: @Sendable ([Turn]) -> Void = { _ in }
    // Chỉ đụng tới trên `queue`.
    private var turns: [Turn] = []
    private var pruning = false
    /// Đọc và xóa mốc cũ. Tách khỏi `queue` để không bao giờ làm chậm lúc chụp.
    let cleaner = DispatchQueue(label: "io.github.saltnist.batonbar.rewind.cleaner", qos: .utility)

    init(root: String) { self.root = root }

    private func dir(_ id: String) -> String { root + "/" + id }
    private func tree(_ id: String) -> String { dir(id) + "/tree" }
    private func publish() { changed(turns.sorted { $0.start > $1.start }) }

    // MARK: Đọc thư mục

    struct Scan { var files: [String: FileMark] = [:], large: Set<String> = [] }

    static func mark(_ path: String) -> (FileMark, stat)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return (FileMark(size: Int64(st.st_size), sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec, mode: st.st_mode), st)
    }

    /// Duyệt một thư mục theo bộ lọc chung. Không đi theo liên kết tượng trưng. Không đọc được chỗ nào thì báo lỗi, vì bỏ qua sẽ trông như file bị xóa.
    static func scan(_ base: String, deadline: Date = .distantFuture, visit: (_ rel: String, _ isDir: Bool, _ st: stat) throws -> Void = { _, _, _ in }) throws -> Scan {
        var out = Scan(), pending = [""]
        while let rel = pending.popLast() {
            let here = rel.isEmpty ? base : base + "/" + rel
            guard let d = opendir(here) else {
                if errno == ENOENT && !rel.isEmpty { continue }   // vừa bị xóa trong lúc duyệt
                throw RewindError("không đọc được \(rel.isEmpty ? (base as NSString).lastPathComponent : rel)")
            }
            defer { closedir(d) }
            while let e = readdir(d) {
                let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                if name == "." || name == ".." || name == ".DS_Store" || name.hasPrefix(".batonbar-tam-") { continue }
                let path = rel.isEmpty ? name : rel + "/" + name
                guard let (m, st) = mark(base + "/" + path) else { continue }
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    if skipped.contains(name) { continue }
                    try visit(path, true, st); pending.append(path)
                case S_IFREG, S_IFLNK:
                    if name == ".git" { continue }   // worktree: .git là một file
                    // File chỉ có trên đám mây: đụng vào sẽ khiến macOS tải về.
                    if Int64(st.st_size) > maxFile || st.st_flags & UInt32(SF_DATALESS) != 0 { out.large.insert(path); continue }
                    try visit(path, false, st)
                    out.files[path] = m
                    if out.files.count > maxFiles { throw RewindError("có hơn \(maxFiles) file") }
                    if out.files.count % 64 == 0, Date() > deadline { throw RewindError("chụp quá lâu") }
                default: continue   // socket, pipe
                }
            }
        }
        if Date() > deadline { throw RewindError("chụp quá lâu") }
        return out
    }

    /// Chép bằng clone: tức thì, không tốn chỗ cho tới khi một bên bị sửa.
    private static func clone(_ from: String, _ to: String) throws {
        guard clonefile(from, to, UInt32(CLONE_NOFOLLOW)) == 0 else {
            if errno == ENOENT { return }   // vừa bị xóa
            throw RewindError(errno == EXDEV || errno == ENOTSUP ? "ổ này không chụp nhanh được" : String(cString: strerror(errno)))
        }
    }

    private func snapshot(_ folder: String, _ id: String, deadline: Date) throws -> Scan {
        var fs = statfs()
        guard statfs(root, &fs) == 0, Int64(fs.f_bavail) * Int64(fs.f_bsize) > Self.minFree else { throw RewindError("ổ máy sắp đầy") }
        let to = tree(id)
        guard mkdir(dir(id), 0o700) == 0, mkdir(to, 0o700) == 0 else { throw RewindError("không tạo được chỗ lưu mốc") }
        do {
            return try Self.scan(folder, deadline: deadline) { rel, isDir, st in
                let dst = to + "/" + rel
                if isDir { guard mkdir(dst, 0o700) == 0 else { throw RewindError("không tạo được chỗ lưu mốc") } }
                else {
                    try Self.clone(folder + "/" + rel, dst)
                    // File bị khóa thì bản chép cũng khóa, sau này không dọn được.
                    if st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 { lchflags(dst, 0) }
                }
            }
        } catch { remove(id); throw error }
    }

    /// Chụp thử rồi bỏ. Hook chỉ chờ 1 giây cho tất cả thư mục, nên quá 0,6 giây thì coi như không bảo vệ được.
    func trial(_ folders: [String], done: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            let start = Date()
            for f in folders {
                let id = UUID().uuidString
                do { _ = try snapshot(f, id, deadline: start.addingTimeInterval(0.6)); remove(id) }
                catch { return done((error as? RewindError).map { $0.text == "chụp quá lâu" ? "quá nhiều file, chụp không kịp" : $0.text } ?? error.localizedDescription) }
            }
            done(nil)
        }
    }

    private static func sameContent(_ a: String, _ b: String) -> Bool { FileManager.default.contentsEqual(atPath: a, andPath: b) }

    /// So bản chụp với thư mục hiện tại (hoặc với một bản chụp mới hơn).
    private func compare(_ t: Turn, with now: String, _ new: Scan) throws -> [FileChange] {
        let old = try Self.scan(tree(t.id)).files, before = Set(t.large)
        var out: [FileChange] = []
        for (p, m) in old {
            if let n = new.files[p] {
                if n == m { continue }
                if n.size == m.size, n.mode == m.mode, Self.sameContent(tree(t.id) + "/" + p, now + "/" + p) { continue }
                out.append(FileChange(path: p, kind: .edited, after: n))
            } else if new.large.contains(p) { out.append(FileChange(path: p, kind: .edited, after: Self.mark(t.folder + "/" + p)?.0)) }
            else { out.append(FileChange(path: p, kind: .deleted, after: nil)) }
        }
        for (p, n) in new.files where old[p] == nil && !before.contains(p) { out.append(FileChange(path: p, kind: .added, after: n)) }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: Lượt

    /// Đọc lại các mốc cũ khi mở app. Lượt còn dở (app hoặc AI bị tắt ngang) thì chốt luôn với hiện trạng.
    func load() {
        queue.async { [self] in
            let fm = FileManager.default
            try? fm.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var url = URL(fileURLWithPath: root), v = URLResourceValues()
            v.isExcludedFromBackup = true; try? url.setResourceValues(v)   // Time Machine không cần chép thêm bản thứ hai
            for id in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where UUID(uuidString: id) != nil {
                if let d = fm.contents(atPath: dir(id) + "/info.json"), let t = try? JSONDecoder().decode(Turn.self, from: d), t.id == id { turns.append(t) } else { remove(id) }
            }
            for t in turns where t.end == nil {
                close(t.id)
                // App bị tắt lúc đang trả lại: không biết file đã đổi thêm từ đó hay chưa, nên bắt xác nhận từng file thay vì coi là sẵn sàng.
                if t.isUndo, let i = turns.firstIndex(where: { $0.id == t.id }) {
                    turns[i].changes = turns[i].changes.map { FileChange(path: $0.path, kind: $0.kind, after: FileMark(size: -1, sec: 0, nsec: 0, mode: 0)) }
                    save(turns[i])
                }
            }
            prune(); publish()
        }
    }

    /// Chụp mọi thư mục trước khi AI bắt đầu. `done` nhận danh sách lỗi; hook chỉ được thả sau đó.
    func begin(session: String, source: String, name: String, folders: [String], deadline: Date, done: @escaping @Sendable ([String]) -> Void) {
        queue.async { [self] in
            var errors: [String] = []
            let previous = turns.filter { $0.session == session && $0.end == nil }
            var fresh: [String: (Turn, Scan)] = [:]
            for f in folders {
                let id = UUID().uuidString
                do {
                    let s = try snapshot(f, id, deadline: deadline)
                    var t = Turn(id: id, folder: f, source: source, session: session, start: Date(), name: name)
                    t.large = s.large.sorted()
                    for i in turns.indices where turns[i].folder == f && turns[i].end == nil && turns[i].session != session {
                        turns[i].overlap = true; t.overlap = true; save(turns[i])
                    }
                    guard save(t) else { remove(id); throw RewindError("không ghi được mốc") }
                    fresh[f] = (t, s)
                } catch { errors.append("\((f as NSString).lastPathComponent): \((error as? RewindError)?.text ?? error.localizedDescription)") }
            }
            done(errors)
            // Lượt trước của phiên này chưa báo xong: chốt bằng chính bản vừa chụp, vì từ đây AI có thể đã sửa tiếp.
            for t in previous { if let (n, s) = fresh[t.folder] { close(t.id, tree(n.id), s) } else { close(t.id) } }
            turns += fresh.values.map(\.0)
            publish()
        }
    }

    /// Hết lượt. Còn việc nền thì cập nhật danh sách nhưng chưa chốt.
    func finish(session: String, name: String, final: Bool, done: @escaping @Sendable ([Turn]) -> Void) {
        queue.async { [self] in
            var out: [Turn] = []
            for i in turns.indices where turns[i].session == session && turns[i].end == nil { turns[i].name = name }   // tên phiên thường chỉ có sau câu đầu
            for t in turns where t.session == session && t.end == nil { if let c = close(t.id, final: final) { out.append(c) } }
            if !out.isEmpty && final { prune() }
            publish(); done(out)
        }
    }

    /// Lượt không đổi file nào thì bỏ mốc, nên danh sách chỉ còn những lượt đáng xem.
    @discardableResult
    private func close(_ id: String, _ now: String? = nil, _ given: Scan? = nil, final: Bool = true) -> Turn? {
        guard let i = turns.firstIndex(where: { $0.id == id }) else { return nil }
        var t = turns[i]
        do {
            let all = try compare(t, with: now ?? t.folder, given ?? Self.scan(t.folder))
            // Mốc hoàn tác chỉ ghi các file BatonBar định đổi, để hoàn tác không gỡ nhầm phần app khác ghi.
            // APFS không phân biệt hoa thường, nên tên trên ổ có thể khác tên trong mốc. Lọc ra rỗng thì giữ hết, vì thà thừa còn hơn mất mốc.
            let mine = t.planned.map { p in let names = Set(p.map { $0.lowercased() }); return all.filter { names.contains($0.path.lowercased()) } }
            t.changes = mine.map { $0.isEmpty ? all : $0 } ?? all
        } catch { if final { t.end = Date(); turns[i] = t; save(t) }; return nil }   // thư mục đang không đọc được: vẫn giữ mốc
        if final {
            if t.changes.isEmpty { turns.remove(at: i); remove(id); return nil }
            t.end = Date()
        }
        turns[i] = t; save(t)
        return t.changes.isEmpty ? nil : t
    }

    @discardableResult
    private func save(_ t: Turn) -> Bool {
        guard let d = try? JSONEncoder().encode(t) else { return false }
        return (try? d.write(to: URL(fileURLWithPath: dir(t.id) + "/info.json"), options: .atomic)) != nil
    }

    private func remove(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        unlink(dir(id) + "/info.json")   // mất file này là mốc không còn hiệu lực, kể cả khi app tắt trước lúc xóa xong
        let d = dir(id)
        cleaner.async { try? FileManager.default.removeItem(atPath: d) }
    }

    /// Bỏ mốc quá 7 ngày, rồi bỏ dần mốc cũ nhất cho tới khi phần dữ liệu cũ đang giữ còn dưới mức trần.
    /// Việc đọc mọi mốc có thể lâu, nên làm ở hàng đợi riêng để lượt kế tiếp không phải chờ.
    private func prune() {
        guard !pruning else { return }
        pruning = true
        let all = turns.sorted { $0.start > $1.start }
        cleaner.async { [self] in
            let out = excess(all)
            queue.async { [self] in
                pruning = false
                let gone = turns.filter { out.contains($0.id) && $0.end != nil }
                guard !gone.isEmpty else { return }
                turns.removeAll { t in gone.contains { $0.id == t.id } }
                gone.forEach { remove($0.id) }
                publish()
            }
        }
    }

    private func excess(_ all: [Turn]) -> Set<String> {
        var out = Set<String>(), kept = Set<String>()
        // Chỉ tính bản cũ khác với bản đang dùng, vì phần giống nhau không chiếm thêm chỗ. Mỗi phiên bản của một file chỉ tính một lần, cho mốc mới nhất đang giữ nó.
        var seen = Set<String>(), live: [String: FileMark?] = [:], total: Int64 = 0
        for t in all {
            if t.end != nil && Date().timeIntervalSince(t.start) > Self.maxAge { out.insert(t.id); continue }
            for (p, m) in (try? Self.scan(tree(t.id)).files) ?? [:] {
                let full = t.folder + "/" + p
                let now: FileMark?
                if let k = live[full] { now = k } else { now = Self.mark(full)?.0; live[full] = now }
                if now != m, seen.insert("\(full)|\(m.size)|\(m.sec)|\(m.nsec)").inserted { total += m.size }
            }
            guard t.end != nil else { continue }
            // Mốc mới nhất của mỗi thư mục luôn được giữ, vì xóa hàng loạt chính là lúc cần nó.
            if !kept.insert(t.folder).inserted, total > maxTotal { out.insert(t.id) }
        }
        return out
    }

    func clear() {
        queue.async { [self] in
            for t in turns where t.end != nil { remove(t.id) }
            turns.removeAll { $0.end != nil }
            publish()
        }
    }

    // MARK: Trả lại từng file

    /// Đường dẫn phải nằm trong thư mục gốc, và không đi qua liên kết tượng trưng để ra ngoài.
    private func safe(_ folder: String, _ rel: String) -> Bool {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !rel.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || Self.skipped.contains(String($0)) && $0 != parts.last! }) else { return false }
        guard let (_, top) = Self.mark(folder), top.st_mode & S_IFMT == S_IFDIR else { return false }
        var p = folder
        for part in parts.dropLast() {
            p += "/" + part
            guard let (_, st) = Self.mark(p) else { return true }   // chưa có thì sẽ được tạo mới
            if st.st_mode & S_IFMT != S_IFDIR { return false }
        }
        return true
    }

    /// Có AI đang chạy trên thư mục này: đổi file lúc này là sửa dưới chân nó, và thay đổi sẽ bị tính nhầm cho lượt của nó.
    private func busy(_ folder: String) -> Bool { turns.contains { $0.folder == folder && $0.end == nil } }

    private func state(_ t: Turn, _ c: FileChange) -> FileStatus {
        guard t.end != nil else { return .blocked("AI còn việc nền") }
        let s = content(t, c)
        return (s == .ready || s == .changedLater) && busy(t.folder) ? .blocked("AI đang chạy ở thư mục này") : s
    }

    private func content(_ t: Turn, _ c: FileChange) -> FileStatus {
        guard safe(t.folder, c.path) else { return .blocked("Đường dẫn đã thành thứ khác") }
        let live = t.folder + "/" + c.path, now = Self.mark(live)
        if let now, now.1.st_mode & S_IFMT == S_IFDIR { return .blocked("Chỗ này giờ là một thư mục") }
        if c.kind == .added { return now == nil ? .restored : now!.0 == c.after ? .ready : .changedLater }
        guard let old = Self.mark(tree(t.id) + "/" + c.path)?.0 else { return .blocked("Mốc không còn file này") }
        if let now, now.0 == old || now.0.size == old.size && now.0.mode == old.mode && Self.sameContent(live, tree(t.id) + "/" + c.path) { return .restored }
        return now?.0 == c.after ? .ready : .changedLater
    }

    func status(_ id: String, done: @escaping @Sendable ([String: FileStatus]) -> Void) {
        queue.async { [self] in
            guard let t = turns.first(where: { $0.id == id }) else { return done([:]) }
            done(Dictionary(t.changes.map { ($0.path, state(t, $0)) }, uniquingKeysWith: { a, _ in a }))
        }
    }

    /// Đưa một file về như trước lượt. Luôn lưu một mốc ngay trước đó, nên chính việc trả lại cũng hoàn tác được.
    /// `force` là người dùng đã xác nhận dù file có thay đổi mới hơn. Trả nil nếu xong, hoặc lý do không làm được.
    func restore(_ id: String, _ path: String, force: Bool, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                 done: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            guard let t = turns.first(where: { $0.id == id }), let c = t.changes.first(where: { $0.path == path }) else { return done("Mốc này không còn nữa") }
            do { try put(t, c, force, trash); done(nil) }
            catch { done((error as? RewindError)?.text ?? error.localizedDescription) }
        }
    }

    /// Kết quả trả lại cả lượt. Các file không thể đổi cùng một khoảnh khắc, nên phải nói rõ file nào chưa xong.
    struct Batch: Sendable { var done = 0, later: [String] = [], failed: [(path: String, why: String)] = [] }

    /// Trả lại mọi file của một lượt, chỉ lưu một mốc chung ngay trước đó. File đã đổi thêm sau lượt thì bỏ qua, để người dùng tự quyết từng file.
    func restoreAll(_ id: String, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                    done: @escaping @Sendable (Result<Batch, RewindError>) -> Void) {
        queue.async { [self] in
            guard let t = turns.first(where: { $0.id == id }) else { return done(.failure(RewindError("Mốc này không còn nữa"))) }
            guard t.end == nil || !busy(t.folder) else { return done(.failure(RewindError("AI đang chạy ở thư mục này, chờ xong rồi thử lại"))) }
            guard t.changes.contains(where: { state(t, $0) == .ready }) else { return done(.failure(RewindError("Không còn file nào trả lại được ngay"))) }
            do {
                var undo = try checkpoint(t, "cả lượt", t.changes.map(\.path)), out = Batch(), written: [String] = []
                // File mới thêm đi trước: nó có thể đang chiếm chỗ của file hay thư mục cũ, kể cả khi chỉ khác chữ hoa chữ thường.
                for c in t.changes.filter({ $0.kind == .added }) + t.changes.filter({ $0.kind != .added }) {
                    switch state(t, c) {   // hỏi lại từng file, vì file trước đó vừa đổi thư mục
                    case .restored: continue
                    case .changedLater: out.later.append(c.path)
                    case .blocked(let why): out.failed.append((c.path, why))
                    case .ready:
                        do { try write(t, c, undo.id, trash); out.done += 1; written.append(c.path) }
                        catch { out.failed.append((c.path, (error as? RewindError)?.text ?? error.localizedDescription)) }
                    }
                }
                if out.done == 0 { remove(undo.id) } else { undo.name = "\(out.done) file"; undo.planned = written; keep(undo) }
                done(.success(out))
            } catch { done(.failure(error as? RewindError ?? RewindError(error.localizedDescription))) }
        }
    }

    private func put(_ t: Turn, _ c: FileChange, _ force: Bool, _ trash: (URL) throws -> Void) throws {
        switch state(t, c) {
        case .restored: return
        case .blocked(let why): throw RewindError(why)
        case .changedLater: guard force else { throw RewindError("File đã đổi thêm sau lượt này, hãy bấm lại để xác nhận") }
        case .ready: break
        }
        let undo = try checkpoint(t, (c.path as NSString).lastPathComponent, [c.path])
        do { try write(t, c, undo.id, trash) } catch { remove(undo.id); throw error }
        keep(undo)
    }

    /// Lưu hiện trạng của thư mục ngay trước khi trả lại.
    private func checkpoint(_ t: Turn, _ name: String, _ paths: [String]) throws -> Turn {
        var undo = Turn(id: UUID().uuidString, folder: t.folder, source: Self.undoSource, session: "", start: Date(), name: name)
        undo.planned = paths
        undo.large = try snapshot(t.folder, undo.id, deadline: .distantFuture).large.sorted()
        guard save(undo) else { remove(undo.id); throw RewindError("Không lưu được mốc trước khi trả lại") }
        return undo
    }

    private func keep(_ undo: Turn) { turns.append(undo); close(undo.id); publish() }

    private func write(_ t: Turn, _ c: FileChange, _ undo: String, _ trash: (URL) throws -> Void) throws {
        let live = t.folder + "/" + c.path, now = Self.mark(live)?.0
        // Bản hiện tại phải thật sự nằm trong mốc vừa lưu (ví dụ file nay đã quá lớn thì không), nếu không thì không được ghi đè. Chỗ đang trống thì không có gì để mất.
        let saved = Self.mark(tree(undo) + "/" + c.path)?.0
        guard now == nil || saved == now else { throw RewindError(saved == nil ? "File hiện tại quá lớn để lưu lại trước" : "File đang được sửa, hãy thử lại") }
        func still() -> Bool { safe(t.folder, c.path) && Self.mark(live)?.0 == now }
        let busy = RewindError("File vừa bị app khác sửa, chưa đổi gì. Hãy thử lại")
        guard still() else { throw busy }   // trước cả khi tạo thư mục, để không tạo nhầm qua một liên kết vừa bị đổi
        if c.kind == .added {
            try trash(URL(fileURLWithPath: live))   // vào Thùng rác nên nội dung nào cũng còn
            return
        }
        let parent = (live as NSString).deletingLastPathComponent, temp = parent + "/.batonbar-tam-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        guard clonefile(tree(t.id) + "/" + c.path, temp, UInt32(CLONE_NOFOLLOW)) == 0 else { throw RewindError("Không chép được bản cũ: \(String(cString: strerror(errno)))") }
        guard still() else { unlink(temp); throw busy }
        // Tráo hai file trong một bước rồi mới kiểm tra bản vừa lấy ra, nên app khác ghi vào đúng lúc này cũng không bị mất: lệch thì tráo lại.
        guard renamex_np(temp, live, UInt32(now == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else { let e = errno; unlink(temp); throw e == EEXIST || e == ENOENT ? busy : RewindError("Không ghi được file: \(String(cString: strerror(e)))") }
        guard now != nil else { return }
        beforeCheck()
        guard Self.mark(temp)?.0 == now else {
            if renamex_np(temp, live, UInt32(RENAME_SWAP)) == 0 { unlink(temp) }
            throw busy
        }
        unlink(temp)
    }

    // MARK: Xem thay đổi

    struct Pair: Sendable { let old: Data?, new: Data?, later: Bool }

    /// Nội dung trước lượt và hiện tại của một file. Mốc không giữ bản lúc lượt kết thúc, nên `later` báo rằng bản hiện tại có lẫn thay đổi khác.
    func pair(_ id: String, _ path: String, done: @escaping @Sendable (Result<Pair, RewindError>) -> Void) {
        queue.async { [self] in
            guard let t = turns.first(where: { $0.id == id }), let c = t.changes.first(where: { $0.path == path }) else { return done(.failure(RewindError("Mốc này không còn nữa"))) }
            guard safe(t.folder, c.path) else { return done(.failure(RewindError("Đường dẫn đã thành thứ khác"))) }
            do {
                let old = c.kind == .added ? nil : try Self.text(tree(t.id) + "/" + c.path)
                if c.kind != .added && old == nil { throw RewindError("Mốc không còn file này") }
                done(.success(Pair(old: old, new: try Self.text(t.folder + "/" + c.path), later: content(t, c) == .changedLater)))
            } catch { done(.failure(error as? RewindError ?? RewindError(error.localizedDescription))) }
        }
    }

    /// Chỉ đọc file thường và nhỏ, để không giữ hàng đợi lâu và không kéo file từ đám mây về. Trả nil nếu không có file.
    private static func text(_ path: String) throws -> Data? {
        guard let (m, st) = mark(path) else { return nil }
        guard st.st_mode & S_IFMT == S_IFREG else { throw RewindError("Đây là liên kết hoặc thư mục, không xem được") }
        guard m.size <= 2_000_000, st.st_flags & UInt32(SF_DATALESS) == 0 else { throw RewindError("File lớn hơn 2 MB, không xem được ở đây") }
        guard let d = FileManager.default.contents(atPath: path) else { throw RewindError("Không đọc được file") }
        return d
    }
}
