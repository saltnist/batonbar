import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

/// Đọc và chỉnh âm lượng, độ sáng. Bản thử thay bằng giá trị giả để không đụng tới máy thật.
protocol LevelDevice: Sendable {
    /// nil nghĩa là không chỉnh được (ví dụ loa HDMI, hoặc nắp máy đang đóng): phím được trả lại cho macOS.
    func read(_ k: LevelHUD.Kind) -> (value: Float, muted: Bool)?
    func write(_ k: LevelHUD.Kind, _ value: Float, muted: Bool)
    /// Mức cao nhất: 1, hoặc 2 khi đang mở khóa độ sáng XDR.
    func top(_ k: LevelHUD.Kind) -> Float
}
extension LevelDevice { func top(_ k: LevelHUD.Kind) -> Float { 1 } }

struct SystemLevels: LevelDevice {
    private static let display = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (UInt32, Float) -> Int32
    private typealias Can = @convention(c) (UInt32) -> Bool
    private static func symbol<T>(_ n: String, _ t: T.Type) -> T? { dlsym(display, n).map { unsafeBitCast($0, to: t) } }
    private static var builtin: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsActive($0) != 0 }
    }
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func get<T: BitwiseCopyable>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> T? {
        var a = a, v = v, n = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v : nil
    }
    private static func put<T: BitwiseCopyable>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) {
        var a = a, v = v
        AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }
    private static var speaker: AudioObjectID? {
        Self.get(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal), AudioObjectID(0)).flatMap { $0 == 0 ? nil : $0 }
    }
    private static let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), mute = address(kAudioDevicePropertyMute)

    /// Độ sáng thường của màn hình máy, 0 tới 1.
    static var panel: Float? {
        get {
            guard let d = builtin, symbol("DisplayServicesCanChangeBrightness", Can.self)?(d) == true, symbol("DisplayServicesSetBrightness", Set.self) != nil else { return nil }
            var b: Float = 0
            return symbol("DisplayServicesGetBrightness", Get.self)?(d, &b) == 0 ? b : nil
        }
        set { if let v = newValue, let d = builtin { _ = symbol("DisplayServicesSetBrightness", Set.self)?(d, v) } }
    }

    func top(_ k: LevelHUD.Kind) -> Float { k == .brightness ? ExtraLight.shared.top : 1 }
    func read(_ k: LevelHUD.Kind) -> (value: Float, muted: Bool)? {
        if k == .brightness {
            let extra = ExtraLight.shared.value
            return Self.panel.map { (extra > 0 ? 1 + extra : $0, false) }
        }
        guard let d = Self.speaker, let v = Self.get(d, Self.volume, Float32(0)) else { return nil }
        var a = Self.volume, ok: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(d, &a, &ok) == noErr, ok.boolValue else { return nil }
        return (v, (Self.get(d, Self.mute, UInt32(0)) ?? 0) != 0)
    }
    func write(_ k: LevelHUD.Kind, _ value: Float, muted: Bool) {
        if k == .brightness { Self.panel = min(value, 1); ExtraLight.shared.set(value - 1); return }
        guard let d = Self.speaker else { return }
        Self.put(d, Self.volume, Float32(value))
        Self.put(d, Self.mute, UInt32(muted ? 1 : 0))
    }
}

/// Thanh âm lượng và độ sáng ở tai thỏ, thay cho thanh của macOS.
@MainActor
final class LevelHUD: ObservableObject {
    enum Kind: Sendable { case volume, brightness }
    struct Level: Equatable { var kind: Kind, value: Float, muted: Bool, top: Float = 1 }
    @Published private(set) var level = Level(kind: .volume, value: 0, muted: false)
    private(set) var visible = false
    @Published var enabled = UserDefaults.standard.object(forKey: "hud") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "hud"); tick() }
    }
    var changed: () -> Void = {}
    let keys: MediaKeys
    private var hide: Timer?

    init(device: any LevelDevice = SystemLevels()) {
        keys = MediaKeys(device: device)
        keys.changed = { [weak self] l in DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(l) } } }
    }
    /// Gọi mỗi giây: bật khi có quyền Trợ năng, tắt khi mất quyền.
    func tick() { keys.set(enabled: enabled && AXIsProcessTrusted()) }

    func show(_ l: Level) {
        if level != l { level = l }
        hide?.invalidate()
        hide = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.visible = false; self?.changed() }
        }
        if !visible { visible = true; changed() }
    }
}

/// Bắt riêng các phím âm lượng và độ sáng. Không nhận phím gõ chữ.
final class MediaKeys: @unchecked Sendable {
    var changed: @Sendable (LevelHUD.Level) -> Void = { _ in }
    private let device: any LevelDevice
    private let lock = NSLock()
    private var tap: CFMachPort?, loop: CFRunLoop?, isBusy = false
    private var held = Set<Int>(), theirs = Set<Int>()   // phím đang giữ do ta xử lý, và phím đang giữ đã giao cho macOS
    private var wanted = false
    init(device: any LevelDevice) { self.device = device }

    /// Tai thỏ đang hiện thứ khác (khung mở, duyệt quyền): để macOS tự xử lý và hiện thanh của nó.
    var busy: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isBusy }
        set { lock.lock(); isBusy = newValue; lock.unlock() }
    }

    @MainActor func set(enabled: Bool) {
        if enabled, wanted {
            // macOS có thể ngắt bộ nhận phím mà không báo.
            lock.lock(); let t = tap; lock.unlock()
            guard let t, !CGEvent.tapIsEnabled(tap: t) else { return }
            CGEvent.tapEnable(tap: t, enable: true)
            if CGEvent.tapIsEnabled(tap: t) { return }
            set(enabled: false)   // không bật lại được thì dựng cái mới
        }
        guard enabled != wanted else { return }
        if !enabled {
            wanted = false
            lock.lock(); let t = tap, l = loop; tap = nil; loop = nil; held = []; theirs = []; lock.unlock()
            if let t { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
            if let l { CFRunLoopStop(l) }
            return
        }
        let mask = CGEventMask(1 << 14)   // NX_SYSDEFINED: chỉ các phím chức năng
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, me in
            Unmanaged<MediaKeys>.fromOpaque(me!).takeUnretainedValue().receive(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        wanted = true
        lock.lock(); tap = t; lock.unlock()
        nonisolated(unsafe) let source = CFMachPortCreateRunLoopSource(nil, t, 0)
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let mine = CFRunLoopGetCurrent()
            lock.lock(); loop = mine; lock.unlock()
            CFRunLoopAddSource(mine, source, .commonModes)
            started.signal()
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start(); started.wait()
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Có thể đã lỡ mất lần thả phím.
            lock.lock(); let t = tap; held = []; theirs = []; lock.unlock()
            if let t { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        // Không đổi sang NSEvent ở đây: hàm này chạy ngoài luồng chính, và với phím Caps Lock thì macOS cho app thoát ngay.
        // Trường 99 là subtype, 149 là data1 của NSEvent. Nếu macOS đổi số thì phím chỉ về lại cách xử lý mặc định.
        func field(_ n: UInt32) -> Int { CGEventField(rawValue: n).map { Int(event.getIntegerValueField($0)) } ?? 0 }
        guard type.rawValue == 14, field(99) == 8 else { return false }
        let data = field(149), state = (data & 0xFF00) >> 8
        guard state == 0x0A || state == 0x0B else { return false }   // chỉ nhấn hoặc thả
        return handle(code: (data & 0xFFFF_0000) >> 16, down: state == 0x0A, flags: .init(rawValue: UInt(event.flags.rawValue)))
    }

    /// Trả true nếu đã tự xử lý phím. Mã phím theo ev_keymap.h: 0/1 âm lượng, 7 tắt tiếng, 2/3 độ sáng.
    func handle(code: Int, down: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        guard [0, 1, 2, 3, 7].contains(code) else { return false }
        // Ai nhận lúc nhấn thì nhận luôn các nhịp lặp và lúc thả, dù khung mở hay đóng giữa chừng.
        lock.lock()
        let mine = held.contains(code), passed = theirs.contains(code), skip = isBusy && !mine
        if !down { held.remove(code); theirs.remove(code) }
        lock.unlock()
        if !down { return mine }
        if !passed, !skip, adjust(code, flags) {
            lock.lock(); held.insert(code); lock.unlock()
            return true
        }
        // Đang giữ mà loa bỗng không chỉnh được thì vẫn nuốt nốt cho tới khi thả, để macOS không nhận nửa chừng.
        if mine { return true }
        lock.lock(); theirs.insert(code); lock.unlock()
        return false
    }

    private func adjust(_ code: Int, _ flags: NSEvent.ModifierFlags) -> Bool {
        // Option + phím này mở Cài đặt, Control đổi màn hình: để macOS lo.
        let option = flags.contains(.option), fine = option && flags.contains(.shift)
        guard !flags.contains(.control), !option || fine else { return false }
        let kind: LevelHUD.Kind = code == 2 || code == 3 ? .brightness : .volume
        guard let now = device.read(kind) else { return false }
        var next = LevelHUD.Level(kind: kind, value: now.value, muted: now.muted, top: device.top(kind))
        if code == 7 { next.muted.toggle() } else {
            let up = code == 0 || code == 2, steps: Float = fine ? 64 : 16
            // Bám theo nấc 1/16 (hoặc 1/64) như macOS.
            let at = now.value * steps
            next.value = min(max((up ? floor(at + 0.01) + 1 : ceil(at - 0.01) - 1) / steps, 0), next.top)
            if kind == .volume { next.muted = next.value == 0 }
        }
        device.write(kind, next.value, muted: next.muted)
        changed(next)
        return true
    }
}

struct HUDView: View {
    @ObservedObject var hud: LevelHUD
    @Environment(\.accessibilityReduceMotion) private var still
    private var symbol: String {
        let l = hud.level
        if l.kind == .brightness { return l.value < 0.5 ? "sun.min.fill" : "sun.max.fill" }
        return l.muted ? "speaker.slash.fill" : l.value < 0.34 ? "speaker.wave.1.fill" : l.value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
    var body: some View {
        let l = hud.level, shown = l.muted ? 0 : CGFloat(l.value / l.top)
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 20)
            Capsule().fill(.white.opacity(0.16)).frame(height: 4).overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(l.value > 1 ? Color.yellow : .white).frame(width: g.size.width * shown).shadow(color: .white.opacity(0.35), radius: 3) }
            }.animation(still ? nil : .easeOut(duration: 0.1), value: shown)
            Text(l.muted ? "Tắt" : "\(Int((l.value * 100).rounded()))").font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
        }
        .padding(.horizontal, 18).frame(height: 28)
        .accessibilityElement().accessibilityLabel(l.kind == .volume ? "Âm lượng" : "Độ sáng").accessibilityValue(l.muted ? "Tắt tiếng" : "\(Int(l.value * 100)) phần trăm")
    }
}
