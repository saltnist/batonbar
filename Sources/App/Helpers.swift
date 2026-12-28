import AppKit
import ServiceManagement

enum Paths {
    static let support = NSHomeDirectory() + "/Library/Application Support/BatonBar"
    static let hook = support + "/batonbar-hook"
    static let ctl = support + "/batonbar-ctl"
    static let socket = ProcessInfo.processInfo.environment["BATONBAR_SOCKET"] ?? support + "/hook.sock"
    static func resource(_ name: String) -> String { Bundle.main.resourcePath! + "/" + name }
}

enum Hooks {
    enum Target: String, CaseIterable {
        case claude, antigravity, codex
        var title: String { ["claude": "Claude Code", "antigravity": "Antigravity", "codex": "Codex (ChatGPT)"][rawValue]! }
        var config: String { NSHomeDirectory() + ["claude": "/.claude/settings.json", "antigravity": "/.gemini/config/hooks.json", "codex": "/.codex/hooks.json"][rawValue]! }
    }

    static var connected: Set<Target> {
        Set(Target.allCases.filter {
            guard let d = FileManager.default.contents(atPath: $0.config),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let h = $0 == .antigravity ? j["batonbar"] : j["hooks"],
                  let hd = try? JSONSerialization.data(withJSONObject: h, options: .withoutEscapingSlashes)
            else { return false }
            return String(decoding: hd, as: UTF8.self).contains(Paths.hook)
        })
    }

    /// Codex bỏ qua hook cho tới khi người dùng tự tin cậy trong ChatGPT, và ghi việc đó vào config.toml.
    static var codexTrusted: Bool {
        guard let d = FileManager.default.contents(atPath: NSHomeDirectory() + "/.codex/config.toml") else { return false }
        return String(decoding: d, as: UTF8.self).contains(Target.codex.config + ":user_prompt_submit:")
    }

    /// Trả thông báo lỗi, hoặc nil nếu thành công.
    static func run(_ action: String, _ target: Target) -> String? {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", Paths.resource("hooks.py"), action, target.rawValue, Paths.hook, target.config]
        p.standardError = err
        do { try p.run() } catch { return error.localizedDescription }
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return p.terminationStatus == 0 ? nil : text.split(separator: "\n").last.map(String.init) ?? "Không sửa được \(target.config)"
    }
}

/// Tự mở khi đăng nhập máy. macOS giữ trạng thái này, người dùng cũng đổi được trong Cài đặt hệ thống, nên luôn hỏi lại macOS.
enum LoginItem {
    static var on: Bool { SMAppService.mainApp.status == .enabled }
    /// Trả thông báo lỗi, hoặc nil nếu thành công.
    static func set(_ on: Bool) -> String? {
        // Chạy thẳng từ bộ cài, hoặc macOS đang chạy bản sao tạm của app vừa tải về: chỗ đó sẽ biến mất sau này.
        let bundle = Bundle.main.bundleURL, readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        if on, bundle.path.hasPrefix("/Volumes/") && readOnly || bundle.path.contains("/AppTranslocation/") { return "Hãy kéo BatonBar vào Applications rồi mở lại từ đó" }
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
        catch where SMAppService.mainApp.status != .requiresApproval { return "Không đổi được mục tự mở: \(error.localizedDescription)" }
        catch {}
        if on, SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return "Hãy bật BatonBar trong Mục đăng nhập của Cài đặt hệ thống"
        }
        return nil
    }
}

/// Chạy render_watch.py khi Resolve mở, dừng khi Resolve tắt.
@MainActor
final class RenderWatcher {
    private var process: Process?
    private let onMessage: @MainActor ([String: Any]) -> Void
    init(onMessage: @escaping @MainActor ([String: Any]) -> Void) { self.onMessage = onMessage }

    func tick() {
        #if DEBUG
        let fake = ProcessInfo.processInfo.environment["BATONBAR_RENDER_CMD"]
        #else
        let fake: String? = nil
        #endif
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").first
        if app == nil && fake == nil {
            if let p = process { p.terminate(); process = nil; onMessage([:]) }
            return
        }
        guard process == nil else { return }
        let p = Process(), out = Pipe()
        #if DEBUG
        if let fake {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = [fake]
        } else {
            guard let contents = app?.bundleURL.map({ $0.path + "/Contents" }) else { return }
            p.executableURL = URL(fileURLWithPath: contents + "/Resources/ResolvePython/ResolvePython")
            p.arguments = [Paths.resource("render_watch.py"), contents + "/Libraries/Fusion/fusionscript.so"]
        }
        #else
        guard let contents = app?.bundleURL.map({ $0.path + "/Contents" }) else { return }
        p.executableURL = URL(fileURLWithPath: contents + "/Resources/ResolvePython/ResolvePython")
        p.arguments = [Paths.resource("render_watch.py"), contents + "/Libraries/Fusion/fusionscript.so"]
        #endif
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return }
        process = p
        let handle = out.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            while case let d = handle.availableData, !d.isEmpty {
                buffer.append(d)
                while let i = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[buffer.startIndex..<i])
                    buffer = Data(buffer[(i + 1)...])
                    DispatchQueue.main.async {
                        if let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { self?.onMessage(j) }
                    }
                }
            }
            // Thoát bất thường: lần tick sau sẽ chạy lại nếu Resolve còn mở.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard let self, self.process === p else { return }
                self.process = nil; self.onMessage([:])
            }
        }
    }
    func stop() { process?.terminate() }
}
