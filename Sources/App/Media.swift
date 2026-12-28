import AppKit
import SwiftUI

/// Một lựa chọn tải: "1080p60", "MP3 320"...
struct MediaOption: Identifiable, Equatable, Sendable {
    let id: String          // cũng là nhãn hiển thị
    let selector: String    // cú pháp -f của yt-dlp
    var audio: String?      // mp3 / m4a; nil là video
    var bitrate: String?
    var bytes: Int64?
    var converts = false    // VP9/AV1, sẽ chuyển sang HEVC sau khi tải
}

struct Media: Equatable, Sendable {
    let title: String, duration: Double, thumbnail: URL?
    let videos: [MediaOption], audios: [MediaOption]
    let firstOfList: Bool
}

enum MediaState: Equatable { case loading, ready(Media), failed(String) }

extension Media {
    private static let stereoAAC = "ba[acodec^=mp4a][audio_channels<=2]/ba[ext=m4a]/ba"

    /// Đọc kết quả `yt-dlp -J`.
    static func parse(_ data: Data) throws -> Media {
        guard var j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TransferError("Không đọc được thông tin link") }
        let list = j["_type"] as? String == "playlist"
        if list {
            guard let first = (j["entries"] as? [Any])?.compactMap({ $0 as? [String: Any] }).first else { throw TransferError("Danh sách này trống") }
            j = first
        }
        if j["is_live"] as? Bool == true { throw TransferError("Đang phát trực tiếp, chưa tải được") }
        // Số do trang web đưa: chặn cỡ để đổi sang số nguyên không làm app thoát.
        func sane(_ v: Any?) -> Double { min(max((v as? NSNumber)?.doubleValue ?? 0, 0), 1e12) }
        func whole(_ v: Double) -> Int64 { Int64(min(v, 1e18)) }
        let duration = sane(j["duration"])
        let formats = (j["formats"] as? [[String: Any]] ?? [j]).filter {
            $0["has_drm"] as? Bool != true && $0["ext"] as? String != "mhtml"
        }
        func num(_ f: [String: Any], _ k: String) -> Double { sane(f[k]) }
        func codec(_ f: [String: Any], _ k: String) -> String { (f[k] as? String ?? "").lowercased() }
        func bytes(_ f: [String: Any]) -> Int64? {
            let n = max(num(f, "filesize"), num(f, "filesize_approx"))
            if n > 0 { return Int64(n) }
            return num(f, "tbr") > 0 && duration > 0 ? whole(num(f, "tbr") * 125 * duration) : nil
        }
        let audioOnly = formats.filter { codec($0, "vcodec") == "none" && codec($0, "acodec") != "none" }
        let video = formats.filter { codec($0, "vcodec") != "none" }
        guard !audioOnly.isEmpty || !video.isEmpty else { throw TransferError("Không tìm thấy video hay nhạc tải được trong link này") }
        let audioBytes = audioOnly.filter { codec($0, "acodec").hasPrefix("mp4a") && num($0, "audio_channels") <= 2 }.compactMap(bytes).max() ?? 0

        // Mỗi độ phân giải chọn một bản: ưu tiên H.264/HEVC để dựng phim được ngay, rồi tới số khung hình, SDR, bitrate.
        func foreign(_ f: [String: Any]) -> Bool { ["vp", "av01", "av1"].contains { codec(f, "vcodec").hasPrefix($0) } }
        func score(_ f: [String: Any]) -> [Double] {
            [foreign(f) ? 0 : 1, num(f, "fps"), codec(f, "dynamic_range") == "sdr" || f["dynamic_range"] == nil ? 1 : 0,
             num(f, "filesize") > 0 ? 1 : 0, num(f, "tbr")]
        }
        var best: [Int: [String: Any]] = [:]
        for f in video {
            // Video dọc 1080x1920 vẫn gọi là 1080p.
            let h = num(f, "width") > 0 ? min(num(f, "width"), num(f, "height")) : num(f, "height")
            guard h > 0, f["format_id"] is String else { continue }
            if let old = best[Int(h)], !score(old).lexicographicallyPrecedes(score(f)) { continue }
            best[Int(h)] = f
        }
        var heights = best.keys.sorted(by: >)
        if heights.count > 8 { heights = Array(heights.prefix(8)) }
        var videos = heights.map { h -> MediaOption in
            let f = best[h]!, id = f["format_id"] as! String, silent = codec(f, "acodec") == "none"
            let fps = num(f, "fps").rounded()
            let selector = silent ? stereoAAC.split(separator: "/").map { "\(id)+\($0)" }.joined(separator: "/") + "/\(id)" : id
            return MediaOption(id: "\(h)p" + (fps > 30 ? "\(Int(fps))" : ""), selector: selector,
                               bytes: bytes(f).map { $0 + (silent ? audioBytes : 0) }, converts: foreign(f))
        }
        if videos.isEmpty && !video.isEmpty {
            videos = [MediaOption(id: "Bản gốc", selector: "bv*+ba/b", bytes: video.compactMap(bytes).max())]
        }

        var audios: [MediaOption] = []
        func size(_ kbps: Double) -> Int64? { duration > 0 ? whole(kbps * 125 * duration) : nil }
        if video.isEmpty && audioOnly.allSatisfy({ $0["ext"] as? String == "mp3" }) {
            audios = [MediaOption(id: "MP3 gốc", selector: "ba/b", audio: "mp3", bytes: audioOnly.compactMap(bytes).max())]
        } else if !audioOnly.isEmpty || video.contains(where: { codec($0, "acodec") != "none" }) {
            audios = [MediaOption(id: "MP3 320", selector: "ba/b", audio: "mp3", bitrate: "320K", bytes: size(320)),
                      MediaOption(id: "MP3 192", selector: "ba/b", audio: "mp3", bitrate: "192K", bytes: size(192)),
                      MediaOption(id: "M4A gốc", selector: stereoAAC + "/b", audio: "m4a", bytes: audioBytes > 0 ? audioBytes : nil)]
        }
        return Media(title: j["title"] as? String ?? "Không có tên", duration: duration,
                     thumbnail: (j["thumbnail"] as? String).flatMap(URL.init(string:)), videos: videos, audios: audios, firstOfList: list)
    }
}

extension Tools {
    private static let common = ["--no-playlist", "--playlist-items", "1", "--socket-timeout", "20", "--ffmpeg-location", bin]

    /// Hỏi thông tin link, chưa tải gì.
    static func probe(_ link: URL) throws -> Media {
        var json = ""
        do { try run("yt-dlp", common + ["-J", "--", link.absoluteString], CancelFlag()) { json += $0 } }
        catch { throw friendly(error) }
        return try Media.parse(Data(json.utf8))
    }

    static func download(_ link: URL, _ option: MediaOption, to folder: URL, cancel: CancelFlag, report: @escaping Report) throws -> URL {
        // Tải vào thư mục tạm ẩn, xong mới đưa ra ngoài, nên hủy giữa chừng không để lại file dở.
        let temp = folder.appendingPathComponent(".batonbar-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        Leftovers.add(temp)
        defer { try? FileManager.default.removeItem(at: temp); Leftovers.remove(temp) }
        report("Đang tải", 0)

        var args = common + ["--newline", "--no-simulate", "--progress", "--no-mtime", "-P", temp.path, "-o", "%(title).150B.%(ext)s", "-f", option.selector,
                             "--progress-template", "download:TT %(progress._percent_str)s",
                             "--print", "after_move:TF %(filepath)s"]
        if let audio = option.audio {
            args += ["-x", "--audio-format", audio, "--embed-metadata", "--embed-thumbnail", "--convert-thumbnails", "jpg"]
            if let b = option.bitrate { args += ["--audio-quality", b] }
        } else { args += ["--merge-output-format", "mp4", "--remux-video", "mp4"] }

        // Hình và tiếng được tải thành hai lượt; lượt tiếng nhỏ nên chỉ chiếm 10% cuối.
        let twoParts = option.selector.contains("+")
        var file: String?, second = false, last = 0.0
        do {
            try run("yt-dlp", args + ["--", link.absoluteString], cancel) { line in
                if line.hasPrefix("TF ") { file = String(line.dropFirst(3)) }
                if line.hasPrefix("TT "), let p = Double(line.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: " %"))) {
                    if p < last - 50 { second = true }
                    last = p
                    // Tải đủ rồi thì còn bước ghép hình tiếng hoặc chuyển sang MP3.
                    if p >= 100 && (second || !twoParts) { return report("Đang xử lý", nil) }
                    report("Đang tải", (twoParts ? (second ? 90 + p / 10 : p * 0.9) : p) / 100)
                }
            }
        } catch { throw friendly(error) }
        guard let file else { throw TransferError("Không tải được file nào") }
        var made = URL(fileURLWithPath: file)
        let stem = made.deletingPathExtension().lastPathComponent
        if option.audio == nil, let codec = try videoCodec(made, cancel), !["h264", "hevc"].contains(codec) {
            let hevc = temp.appendingPathComponent("hevc.mp4")
            try self.hevc(made, hevc, cancel, label: "Đang chuyển sang HEVC", quality: 60, report)
            made = hevc
        }
        let name = option.audio == nil && option.id != "Bản gốc" ? "\(stem) [\(option.id)]" : stem
        return try Transfer.place(made, in: folder, name: "\(name).\(made.pathExtension)")
    }

    private static func videoCodec(_ u: URL, _ cancel: CancelFlag) throws -> String? {
        var codec: String?
        try run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_name", "-of", "csv=p=0", u.path], cancel) {
            if codec == nil { codec = $0.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) }
        }
        return codec
    }

    private static func friendly(_ error: Error) -> Error {
        guard let e = error as? TransferError, let text = e.errorDescription else { return error }
        let t = text.lowercased()
        if t.contains("drm") { return TransferError("Nội dung có bảo vệ bản quyền (DRM), không tải được") }
        if t.contains("sign in") || t.contains("log in") || t.contains("login") || t.contains("cookies") { return TransferError("Trang này đòi đăng nhập, app chưa hỗ trợ") }
        if t.contains("unsupported url") || t.contains("no video") { return TransferError("Không tìm thấy video hay nhạc trong link này") }
        if t.contains("unable to download webpage") || t.contains("timed out") || t.contains("resolve") { return TransferError("Không mở được trang, kiểm tra lại mạng hoặc link") }
        return TransferError(text.replacingOccurrences(of: "ERROR: ", with: ""))
    }
}

extension Model {
    static let downloads = ProcessInfo.processInfo.environment["BATONBAR_DOWNLOADS"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    func probe(_ url: URL) {
        func set(_ s: MediaState) { if let i = tray.firstIndex(where: { $0.url == url }) { tray[i].media = s } }
        set(.loading)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: MediaState
            do { result = .ready(try Tools.probe(url)) } catch { result = .failed(error.localizedDescription) }
            DispatchQueue.main.async { MainActor.assumeIsolated { set(result) } }
        }
    }

    func download(_ item: TrayItem, _ option: MediaOption) {
        guard case let .ready(media)? = item.media else { return }
        choosing = nil
        tray.removeAll { $0.url == item.url }   // từ đây đã có mục tiến độ
        let folder = Self.downloads
        job("\(option.id) · \(media.title)", option.audio == nil ? "arrow.down.circle.fill" : "music.note", Self.netQueue) { cancel, report in
            let file = try Tools.download(item.url, option, to: folder, cancel: cancel, report: report)
            return ("Đã lưu vào Downloads", [file])
        } failed: { [weak self] in
            // Trả link về khay để thử lại.
            if let self, !self.tray.contains(where: { $0.url == item.url }) { self.tray.append(item) }
        }
    }
}

/// Bảng chọn định dạng của một link.
struct ChooserView: View {
    let model: Model, item: TrayItem
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    static func height(_ item: TrayItem) -> CGFloat {
        guard case let .ready(m)? = item.media else { return 52 + 44 }
        func grid(_ n: Int) -> CGFloat { n == 0 ? 0 : 24 + CGFloat((n + 3) / 4) * 48 }
        return 52 + grid(m.videos.count) + grid(m.audios.count) + (note(m) == nil ? 0 : 20)
    }
    static func note(_ m: Media) -> String? {
        if m.videos.contains(where: \.converts) { return "↻ Sẽ chuyển sang HEVC sau khi tải để dựng phim được, nên lâu hơn." }
        return m.firstOfList ? "Đây là danh sách, chỉ tải mục đầu tiên." : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if case let .ready(m)? = item.media, let t = m.thumbnail {
                    AsyncImage(url: t) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.1) }
                        .frame(width: 64, height: 36).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(Theme.heading).lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Pill("Quay lại", kind: .plain, height: 22) { model.choosing = nil }
            }.frame(height: 52)
            switch item.media {
            case let .ready(m)?:
                section("Video MP4", m.videos)
                section("Nhạc", m.audios)
                if let n = Self.note(m) { Text(n).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).frame(height: 20) }
            case let .failed(text)?:
                HStack {
                    Text(text).foregroundStyle(.orange).lineLimit(2)
                    Spacer()
                    Pill("Thử lại", symbol: "arrow.clockwise", height: 22) { model.probe(item.url) }
                }.frame(height: 44)
            default:
                Text("Đang đọc link, thường mất vài giây…").foregroundStyle(.secondary).frame(height: 44)
            }
        }.padding(.horizontal, 6)
    }

    private var subtitle: String {
        var parts = [item.url.host ?? ""]
        if case let .ready(m)? = item.media, m.duration > 0 {
            let s = Int(m.duration)
            parts.append(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func section(_ title: String, _ options: [MediaOption]) -> some View {
        if !options.isEmpty {
            Text(title).font(Theme.note).foregroundStyle(.secondary).frame(height: 24)
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                ForEach(options) { o in
                    Button { model.download(item, o) } label: {
                        OptionTile { VStack(spacing: 1) {
                            Text(o.id + (o.converts ? " ↻" : "")).font(.system(size: 12, weight: .semibold))
                            Text(o.bytes.map { "~" + gigabytes($0) } ?? "không rõ cỡ").font(.system(size: 10)).foregroundStyle(.secondary)
                        } }
                    }.buttonStyle(.plain)
                }
            }.frame(height: CGFloat((options.count + 3) / 4) * 48, alignment: .top)
        }
    }
}

private struct OptionTile<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @StateObject private var hover = Hover()
    var body: some View {
        let s = RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
        content().lineLimit(1).frame(maxWidth: .infinity).frame(height: 42)
            .background(.white.opacity(hover.on ? 0.17 : 0.08), in: s)
            .overlay(s.strokeBorder(.white.opacity(hover.on ? 0.24 : 0.08), lineWidth: 1)).contentShape(Rectangle())
            .onHover { hover.on = $0 }
    }
}
