import AppKit
import Metal
import QuartzCore

/// Mức sáng thêm ngoài 100%, dùng chung cho luồng nhận phím và luồng chính. 0 là không thêm, 1 là gấp đôi.
final class ExtraLight: @unchecked Sendable {
    static let shared = ExtraLight()
    private let lock = NSLock()
    private var on = false, level: Float = 0
    var changed: @Sendable () -> Void = {}

    var top: Float { lock.lock(); defer { lock.unlock() }; return on ? 2 : 1 }
    var value: Float { lock.lock(); defer { lock.unlock() }; return on ? level : 0 }
    func set(on: Bool) { lock.lock(); self.on = on; level = on ? 1 : 0; lock.unlock(); changed() }
    func set(_ v: Float) {
        lock.lock(); let new = on ? min(max(v, 0), 1) : 0, same = new == level; level = new; lock.unlock()
        if !same { changed() }
    }
}

/// Phần chạm vào màn hình thật. Bản thử thay bằng thiết bị giả.
@MainActor
protocol LightPanel: AnyObject {
    /// Màn hình của máy có vùng sáng HDR và đang bật.
    var supported: Bool { get }
    /// Đang có app khác tăng sáng theo cách này.
    var taken: Bool { get }
    /// macOS đang cho sáng gấp mấy lần mức 100%. Máy nóng thì macOS tự hạ số này.
    var headroom: Float { get }
    /// Mở hoặc đóng vùng sáng HDR.
    func open(_ on: Bool)
    /// Nhân bảng độ sáng của màn hình. Trả false nếu macOS không nhận.
    func scale(_ factor: Float) -> Bool
    /// Hệ số đang có trên màn hình, đọc lại từ macOS.
    var current: Float { get }
    func restore()
    var brightness: Float? { get set }
}

@MainActor
final class BuiltinPanel: LightPanel {
    private var window: NSWindow?, layer: CAMetalLayer?, queue: MTLCommandQueue?
    private var base: [[CGGammaValue]] = []

    private var screen: NSScreen? {
        NSScreen.screens.first { s in Self.id(s).map { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsActive($0) != 0 } ?? false }
    }
    private static func id(_ s: NSScreen) -> CGDirectDisplayID? { s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }

    var supported: Bool { (screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1.5 }
    /// Bảng bình thường ở 90% chưa chạm 1; chạm rồi là đang bị nâng.
    var taken: Bool { table().map { t in t.contains { $0[$0.count * 9 / 10] > 0.999 } } ?? false }
    var headroom: Float { Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) }

    private func table() -> [[CGGammaValue]]? {
        guard let s = screen, let d = Self.id(s) else { return nil }
        let size = CGDisplayGammaTableCapacity(d); var n: UInt32 = 0
        var r = [CGGammaValue](repeating: 0, count: Int(size)), g = r, b = r
        guard CGGetDisplayTransferByTable(d, size, &r, &g, &b, &n) == .success, n > 1 else { return nil }
        return [r, g, b].map { Array($0.prefix(Int(n))) }
    }
    /// macOS cắt mọi giá trị đọc lại ở 1, nên so ở phần tư đầu của bảng, chỗ nâng gấp đôi vẫn chưa bị cắt.
    var current: Float {
        guard base.count == 3, let now = table()?[1], now.count == base[1].count else { return 1 }
        let i = now.count / 4
        return base[1][i] > 0.01 ? now[i] / base[1][i] : 1
    }

    func open(_ on: Bool) {
        guard on else { window?.orderOut(nil); window = nil; layer = nil; queue = nil; base = []; return }
        guard let s = screen else { return }
        if base.isEmpty, let t = table() { base = t }
        if window == nil {
            guard let device = MTLCreateSystemDefaultDevice(), let q = device.makeCommandQueue() else { return }
            let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.isOpaque = true; w.hasShadow = false; w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)   // trên khung tai thỏ, vì bị che thì macOS coi như không có
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let l = CAMetalLayer()
            l.device = device; l.pixelFormat = .rgba16Float; l.wantsExtendedDynamicRangeContent = true
            l.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3); l.drawableSize = CGSize(width: 2, height: 2)
            let v = NSView(frame: .zero); v.wantsLayer = true; v.layer = l; w.contentView = v
            window = w; layer = l; queue = q
        }
        // Giấu điểm sáng dưới tai thỏ, chỗ không có điểm ảnh nào nhìn thấy được.
        window?.setFrame(NSRect(x: s.frame.midX, y: s.frame.maxY - 3, width: 1, height: 1), display: false)
        window?.orderFrontRegardless()
        draw()
    }

    private func draw() {
        guard let d = layer?.nextDrawable(), let c = queue?.makeCommandBuffer() else { return }
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = d.texture; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store
        p.colorAttachments[0].clearColor = MTLClearColor(red: 16, green: 16, blue: 16, alpha: 1)
        c.makeRenderCommandEncoder(descriptor: p)?.endEncoding()
        c.present(d); c.commit()
    }

    func scale(_ f: Float) -> Bool {
        guard let s = screen, let d = Self.id(s), base.count == 3 else { return false }
        let t = base.map { $0.map { $0 * f } }
        return CGSetDisplayTransferByTable(d, UInt32(t[0].count), t[0], t[1], t[2]) == .success
    }
    func restore() { CGDisplayRestoreColorSyncSettings() }

    var brightness: Float? {
        get { SystemLevels.panel }
        set { if let v = newValue { SystemLevels.panel = v } }
    }
}

/// Mở khóa độ sáng HDR cho mọi nội dung. Luôn tắt khi mở lại app. App bị tắt đột ngột thì macOS tự trả bảng màu về như cũ.
@MainActor
final class Xdr: ObservableObject {
    static let lowest = 20   // pin còn chừng này phần trăm thì tự tắt
    @Published private(set) var on = false
    var notify: (Toast) -> Void = { _ in }
    var changed: () -> Void = {}
    var battery: () -> Int? = { nil }
    var panel: any LightPanel
    private(set) var factor: Float = 1
    private var before: Float?, ramp: Timer?, opened = false, ticks = 0
    private let light = ExtraLight.shared

    init() {
        #if DEBUG
        panel = FakePanel()
        #else
        panel = BuiltinPanel()
        #endif
        light.changed = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.follow() } } }
    }

    func toggle() {
        if on { stop(); return }
        func refuse(_ s: String) { notify(Toast(symbol: "sun.max.trianglebadge.exclamationmark", good: false, title: "Chưa bật được sáng XDR", text: s)) }
        guard panel.supported else { return refuse("Chỉ dùng được với màn hình XDR của máy") }
        guard !panel.taken else { return refuse("App khác đang tăng sáng, hãy thoát app đó trước") }
        if let b = battery(), b <= Self.lowest { return refuse("Pin còn \(b)%, hãy cắm sạc") }
        before = panel.brightness; panel.brightness = 1
        on = true; ticks = 0; light.set(on: true); changed()
    }

    /// Trả màn hình về như trước khi bật. Người dùng đã tự hạ độ sáng thì giữ mức họ chọn.
    func stop() {
        guard on else { return }
        on = false; ramp?.invalidate(); ramp = nil
        light.set(on: false)
        close()
        if let b = before, let now = panel.brightness, now > 0.97 { panel.brightness = b }
        before = nil; changed()
    }

    private func close() {
        if factor != 1 { panel.restore(); factor = 1 }
        if opened { panel.open(false); opened = false }
    }

    /// Đi dần tới mức đang chọn. Vùng sáng HDR cũng mở dần, và không bao giờ vượt mức macOS đang cho, vì vượt thì phần sáng nhất bị bệt trắng.
    private func follow() {
        guard on, ramp == nil else { return }
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(t, forMode: .common); ramp = t
        idle = 0
    }
    private var idle = 0

    func step() {
        guard on else { return }
        let want = 1 + light.value
        if want > 1, !opened { panel.open(true); opened = true }
        let goal = max(1, min(want, panel.headroom))
        // Hạ thì theo ngay khi macOS thu hẹp vùng sáng, tăng thì từ từ cho đỡ chói.
        let next = goal < factor ? max(goal, factor - 0.08) : min(goal, factor + 0.04)
        if abs(next - factor) > 0.0005 {
            idle = 0
            if panel.scale(next) { factor = next } else { ramp?.invalidate(); ramp = nil }
            return
        }
        idle += 1
        // Đứng yên 3 giây thì thôi, từ đó `tick` xem lại mỗi giây.
        if idle > 90 { ramp?.invalidate(); ramp = nil; if want == 1 { close() } }
    }

    /// Gọi mỗi giây.
    func tick() {
        guard on else { return }
        ticks += 1
        if ticks % 15 == 0, let b = battery(), b <= Self.lowest {
            stop(); notify(Toast(symbol: "battery.25percent", good: false, title: "Đã tắt sáng XDR", text: "Pin còn \(b)%")); return
        }
        guard ramp == nil, light.value > 0, panel.supported else { return }
        // Màn hình vừa ngủ dậy hoặc vừa nối lại: macOS đã đặt lại bảng màu và có thể đã đóng vùng sáng.
        let lost = abs(panel.current - factor) > 0.03, room = panel.headroom
        guard lost || room < 1.05 || abs(min(1 + light.value, room) - factor) > 0.02 else { return }
        if lost { factor = 1 }
        panel.open(true); opened = true; follow()
    }
}

#if DEBUG
@MainActor
final class FakePanel: LightPanel {
    var supported = true, taken = false, limit: Float = 3, room: Float = 1, current: Float = 1, opens = 0, isOpen = false, restores = 0, brightness: Float? = 0.4
    var headroom: Float { if isOpen { room = min(limit, room + 0.1) } else { room = 1 }; return min(room, limit) }
    func open(_ on: Bool) { isOpen = on; opens += 1 }
    func scale(_ f: Float) -> Bool { current = f; return true }
    func restore() { current = 1; restores += 1 }
}
#endif
