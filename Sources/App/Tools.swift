import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers
import Vision

/// Nén, tách nền, tải link. Kết quả luôn là file mới, không động vào bản gốc.
enum Tools {
    typealias Report = (String, Double?) -> Void
    static let bin = "/opt/homebrew/bin/"

    static func isImage(_ u: URL) -> Bool { UTType(filenameExtension: u.pathExtension)?.conforms(to: .image) ?? false }
    static func isVideo(_ u: URL) -> Bool { UTType(filenameExtension: u.pathExtension)?.conforms(to: .movie) ?? false }

    /// Ghi vào file tạm cạnh bản gốc rồi mới đổi sang tên thật, nên không để lại file dở dang.
    private static func output(for source: URL, _ label: String, _ ext: String, _ make: (URL) throws -> Void) throws -> URL {
        let folder = source.deletingLastPathComponent()
        let part = folder.appendingPathComponent(".batonbar-\(UUID().uuidString.prefix(8)).\(ext)")
        Leftovers.add(part)
        defer { try? FileManager.default.removeItem(at: part); Leftovers.remove(part) }
        try make(part)
        return try Transfer.place(part, in: folder, name: "\(source.deletingPathExtension().lastPathComponent) (\(label)).\(ext)")
    }

    static func compress(_ source: URL, cancel: CancelFlag, report: @escaping Report) throws -> URL {
        let before = try Transfer.size(source)
        return try output(for: source, "nén", isImage(source) ? "heic" : "mp4") { part in
            if isImage(source) { report("Đang nén ảnh", nil); try heic(source, part) }
            else { try hevc(source, part, cancel, report) }
            if try Transfer.size(part) >= before { throw TransferError("File đã nhỏ sẵn, nén không lợi hơn") }
        }
    }

    static func hevc(_ source: URL, _ part: URL, _ cancel: CancelFlag, label: String = "Đang nén", quality: Int = 55, _ report: @escaping Report) throws {
        var json = ""
        try run("ffprobe", ["-v", "error", "-show_entries", "stream=codec_type,codec_name,pix_fmt:format=duration", "-of", "json", source.path], cancel) { json += $0 }
        let info = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:]
        let streams = info["streams"] as? [[String: Any]] ?? []
        guard let video = streams.first(where: { $0["codec_type"] as? String == "video" }) else { throw TransferError("Không tìm thấy hình trong file") }
        let duration = Double((info["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        let pixel = video["pix_fmt"] as? String ?? ""
        let deep = pixel.contains("10") || pixel.contains("12") || pixel.contains("16")   // giữ 10-bit cho D-Log
        let aac = streams.filter { $0["codec_type"] as? String == "audio" }.allSatisfy { $0["codec_name"] as? String == "aac" }
        report(label, 0)
        try run("ffmpeg", ["-hide_banner", "-nostdin", "-v", "error", "-n", "-progress", "pipe:1", "-i", source.path,
                           "-map", "0:v:0", "-map", "0:a?", "-c:v", "hevc_videotoolbox", "-q:v", "\(quality)"]
                + (deep ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : ["-pix_fmt", "nv12"])
                + (aac ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "256k"])
                + ["-tag:v", "hvc1", "-map_metadata", "0", "-movflags", "+faststart", part.path], cancel) { line in
            if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), duration > 0 {
                report(label, min(us / 1_000_000 / duration, 1))
            }
        }
    }

    private static func heic(_ source: URL, _ part: URL) throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let dst = CGImageDestinationCreateWithURL(part as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { throw TransferError("Không đọc được ảnh") }
        CGImageDestinationAddImageFromSource(dst, src, 0, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw TransferError("Không ghi được ảnh") }
    }

    static func cutout(_ source: URL, cancel: CancelFlag, report: Report) throws -> URL {
        report("Đang tách nền", nil)
        guard let image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else { throw TransferError("Không đọc được ảnh") }
        let handler = VNImageRequestHandler(ciImage: image), request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { throw TransferError("Không thấy chủ thể trong ảnh") }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        if cancel.isSet { throw CancellationError() }
        return try output(for: source, "tách nền", "png") { part in
            try CIContext().writePNGRepresentation(of: CIImage(cvPixelBuffer: buffer), to: part, format: .RGBA8,
                                                  colorSpace: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }

    static func image(_ source: URL) throws -> CGImage {
        guard let i = CGImageSourceCreateWithURL(source as CFURL, nil).flatMap(image) else { throw TransferError("Không đọc được ảnh") }
        return i
    }
    /// Xoay đúng chiều ảnh chụp và thu gọn ảnh quá lớn.
    static func image(_ s: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                   kCGImageSourceThumbnailMaxPixelSize: 6000] as CFDictionary)
    }

    /// Đọc chữ Việt và Anh, chạy offline.
    static func text(in image: CGImage, _ cancel: CancelFlag) throws -> String {
        let q = VNRecognizeTextRequest()
        q.recognitionLevel = .accurate
        q.recognitionLanguages = ["vi-VN", "en-US"]
        q.usesLanguageCorrection = true
        cancel.onCancel { q.cancel() }
        do { try VNImageRequestHandler(cgImage: image).perform([q]) } catch { throw cancel.isSet ? CancellationError() : error }
        return (q.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Chạy công cụ Homebrew, đưa từng dòng đầu ra cho `line`. Lỗi thì ném dòng báo lỗi cuối cùng.
    static func run(_ tool: String, _ args: [String], _ cancel: CancelFlag, _ line: (String) -> Void) throws {
        guard FileManager.default.isExecutableFile(atPath: bin + tool) else { throw TransferError("Chưa cài \(tool)") }
        let p = Process(), out = Pipe(), errors = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errors) }
        p.executableURL = URL(fileURLWithPath: bin + tool)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": bin + ":/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = try FileHandle(forWritingTo: errors)
        try p.run()
        cancel.onCancel {
            p.terminate()
            // Không chịu dừng thì tắt hẳn, trước khi app hết thời gian chờ thoát.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
        var buffer = Data()
        while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
            buffer.append(d)
            while let i = buffer.firstIndex(of: 10) {
                line(String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self))
                buffer = Data(buffer[(i + 1)...])
            }
        }
        p.waitUntilExit()
        if cancel.isSet { throw CancellationError() }
        guard p.terminationStatus == 0 else {
            let text = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            throw TransferError(text.split(separator: "\n").last.map { String($0.prefix(160)) } ?? "\(tool) bị lỗi")
        }
    }
}

/// Kết quả Antigravity để lại cho người dùng xem (kế hoạch, báo cáo, ảnh).
enum Artifacts {
    private static let kinds: Set = ["md", "html", "pdf", "svg", "png", "jpg", "jpeg", "heic", "webp", "gif"]
    #if DEBUG
    static let reveal: ([URL]) -> Void = { print("reveal", $0.map(\.lastPathComponent)) }
    #else
    static let reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    #endif
    /// Chỉ xem ngay trong thư mục: nháp nằm ở `scratch`, dữ liệu nội bộ nằm trong thư mục ẩn.
    static func newest(in dir: String) -> URL? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return files.compactMap { u -> (URL, Date)? in
            guard kinds.contains(u.pathExtension.lowercased()), let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
            return (u, v.contentModificationDate ?? .distantPast)
        }.max { $0.1 < $1.1 }?.0
    }
}

/// Đối tượng này sống suốt app, vì macOS báo kết quả sau khi bảng chọn thiết bị đóng.
@MainActor
final class AirDrop: NSObject {
    static let shared = AirDrop()
    private var service: NSSharingService?
    func send(_ files: [URL]) -> Bool {
        guard !files.isEmpty, let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: files) else { return false }
        service = s
        #if DEBUG
        print("airdrop", files.map(\.lastPathComponent))
        #else
        NSApp.activate(ignoringOtherApps: true)
        s.perform(withItems: files)
        #endif
        return true
    }
}
