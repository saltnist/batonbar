import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI

/// Các lệnh nguồn điện. Bản thử thay bằng thiết bị giả để không đụng tới máy thật.
@MainActor
protocol PowerDevice {
    func hold(system: Bool)
    func hold(display: Bool)
    func hold(lid: Bool)
    func displayOff()
    /// Cấm máy ngủ hẳn (`pmset disablesleep`), để cắm sạc lúc đã gập nắp cũng không ngủ. `wait`: chờ lệnh chạy xong.
    func forbidSleep(_ on: Bool, wait: Bool)
    var sleepForbidden: Bool { get }
    /// Không còn lệnh cấm ngủ nào đang chạy dở, nên `sleepForbidden` đáng tin.
    var settled: Bool { get }
    /// App khác (ví dụ trình phát phim) đang giữ màn hình sáng.
    var displayWanted: Bool { get }
    var idle: TimeInterval { get }
    /// Phần trăm pin khi đang dùng pin; nil khi cắm điện.
    var battery: Int? { get }
    /// Lần ngủ gần nhất là do gập nắp.
    var sleptByLid: Bool { get }
    var locked: Bool { get }
}

@MainActor
final class SystemPower: PowerDevice {
    private var held: [String: IOPMAssertionID] = [:]
    private let power = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))

    private func set(_ type: String, _ on: Bool) {
        if on, held[type] == nil {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "BatonBar keep awake" as CFString, &id) == kIOReturnSuccess { held[type] = id }
        } else if !on, let id = held.removeValue(forKey: type) { IOPMAssertionRelease(id) }
    }
    func hold(system on: Bool) { set(kIOPMAssertPreventUserIdleSystemSleep, on) }
    func hold(display on: Bool) { set(kIOPMAssertPreventUserIdleDisplaySleep, on) }
    /// Lệnh có trong IOPMLibDefs.h, không cần quyền quản trị, nhưng Apple không viết tài liệu. Nhân macOS nhớ giá trị này
    /// kể cả khi app đã tắt, nên phải trả lại lúc thoát.
    func hold(lid on: Bool) {
        var v: UInt64 = on ? 1 : 0
        _ = IOConnectCallScalarMethod(power, UInt32(kPMSetClamshellSleepState), &v, 1, nil, nil)
    }
    private let queue = DispatchQueue(label: "batonbar.power", qos: .userInitiated)
    /// Cần quyền quản trị. Chỉ chạy được khi máy có sẵn quy tắc sudo cho đúng lệnh này (Power Protect của Amphetamine cài);
    /// không có thì sudo -n từ chối ngay, không hỏi mật khẩu.
    func forbidSleep(_ on: Bool, wait: Bool) {
        let run: @Sendable () -> Void = {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            // Có hạn chờ, để dịch vụ nguồn điện bị treo cũng không giữ app lại lúc thoát.
            let ended = DispatchSemaphore(value: 0)
            p.terminationHandler = { _ in ended.signal() }
            if (try? p.run()) != nil { _ = ended.wait(timeout: .now() + 3) }
        }
        if wait { queue.sync(execute: run); return }
        pending += 1
        queue.async { run(); DispatchQueue.main.async { MainActor.assumeIsolated { self.pending -= 1 } } }
    }
    private var pending = 0
    var settled: Bool { pending == 0 }
    private func root(_ key: String) -> Any? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    var sleepForbidden: Bool { root("SleepDisabled") as? Bool ?? false }
    func displayOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
        try? p.run()
    }
    var displayWanted: Bool {
        var d: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&d) == kIOReturnSuccess, let s = d?.takeRetainedValue() as? [String: Int] else { return true }
        return [kIOPMAssertPreventUserIdleDisplaySleep, "NoDisplaySleepAssertion"].contains { s[$0] ?? 0 > 0 }
    }
    var idle: TimeInterval { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    var sleptByLid: Bool { root("Last Sleep Reason") as? String == "Clamshell Sleep" }
    var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
    var battery: Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue,
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in list {
            if let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
               let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 { return now * 100 / max }
        }
        return nil
    }
}

/// Giữ máy thức, kể cả khi gập nắp. Chỉ bật bằng tay, và luôn tắt khi app mở lại.
@MainActor
final class Awake: ObservableObject {
    static let lowest = 10                  // pin còn chừng này phần trăm thì tự tắt
    static let choices = [0, 5, 15, 30, -1] // phút không dùng máy; 0 là theo cài đặt của macOS, -1 là không tắt màn hình
    @Published private(set) var on = false
    @Published private(set) var display = UserDefaults.standard.integer(forKey: "awakeDisplay")
    var notify: (Toast) -> Void = { _ in }
    var changed: () -> Void = {}
    var device: any PowerDevice
    private var ticks = 0, dark = false, plugged = false, renew = 0, slept = false, tries = 0
    private var works = false   // đã thấy lệnh cấm ngủ có tác dụng, tức máy có quy tắc sudo
    private var activity: NSObjectProtocol?   // không để macOS làm chậm nhịp mỗi giây khi màn hình tắt
    /// Ta đã cấm máy ngủ và chưa thấy nó được trả về. Lưu lại để lần mở app sau còn trả, nếu app bị tắt đột ngột.
    private var owes = UserDefaults.standard.bool(forKey: "awakeForbid") { didSet { UserDefaults.standard.set(owes, forKey: "awakeForbid") } }

    init() {
        #if DEBUG
        device = FakePower()
        #else
        device = SystemPower()
        #endif
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        }
    }

    /// Lần trước app bị tắt đột ngột trong lúc đang giữ: trả lại cách ngủ bình thường. Chỉ gọi khi đã chắc đây là
    /// bản BatonBar duy nhất, nếu không sẽ gạt mất công tắc mà bản kia đang giữ.
    func restore() {
        if UserDefaults.standard.bool(forKey: "awakeHeld") { release(wait: false) }
        else if owes { device.forbidSleep(false, wait: false) }
    }

    func toggle() {
        if on { stop(); return }
        if let b = device.battery, b <= Self.lowest {
            notify(Toast(symbol: "battery.25percent", good: false, title: "Chưa bật giữ máy thức", text: "Pin còn \(b)%, hãy cắm sạc"))
            return
        }
        UserDefaults.standard.set(true, forKey: "awakeHeld")
        device.hold(system: true); device.hold(lid: true)
        // App khác (ví dụ Amphetamine) đã cấm ngủ sẵn thì để yên, lúc tắt cũng không gạt của họ.
        if owes || !device.sleepForbidden { owes = true; device.forbidSleep(true, wait: false) }
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "BatonBar keep awake") }
        on = true; ticks = 0; tries = 0; works = false; dark = false; slept = false
        plugged = device.battery == nil; renew = 0
        updateDisplay(); changed()
    }

    /// `wait`: app sắp thoát, phải trả xong rồi mới đi.
    func stop(wait: Bool = false) {
        guard on || (wait && owes) else { return }
        release(wait: wait)
        on = false; changed()
    }
    private func release(wait: Bool) {
        device.hold(system: false); device.hold(display: false); device.hold(lid: false)
        if owes { device.forbidSleep(false, wait: wait); if wait, !device.sleepForbidden { owes = false } }
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        UserDefaults.standard.removeObject(forKey: "awakeHeld")
    }

    func nextDisplay() {
        display = Self.choices[((Self.choices.firstIndex(of: display) ?? 0) + 1) % Self.choices.count]
        UserDefaults.standard.set(display, forKey: "awakeDisplay")
        dark = false
        if on { updateDisplay() }
    }
    var displayLabel: String { display == 0 ? "Theo máy" : display < 0 ? "Không tắt" : "\(display) phút" }

    /// Gọi mỗi giây.
    func tick() {
        ticks += 1
        // Đã tắt mà máy vẫn chưa ngủ lại được thì trả tiếp cho tới khi xong.
        // Sau 10 lần không được thì báo và thử thưa ra, vì có thể app khác đang giữ.
        if !on, owes, device.settled, ticks % (tries < 10 ? 3 : 60) == 0 {
            if device.sleepForbidden {
                device.forbidSleep(false, wait: false); tries += 1
                if tries == 10 { notify(Toast(symbol: "exclamationmark.triangle.fill", good: false, title: "Máy vẫn chưa ngủ được", text: "App khác có thể đang giữ máy thức")) }
            } else { owes = false; tries = 0 }
        }
        guard on else { return }
        // App khác giữ sẵn lúc ta bật giờ đã thôi, hoặc vừa gạt mất của ta: giữ lại.
        if device.settled {
            if device.sleepForbidden { works = works || owes }
            else if !owes || works { owes = true; device.forbidSleep(true, wait: false) }
        }
        // Dịch vụ nguồn điện của macOS dùng chung công tắc gập nắp này, và gạt nó về như cũ khoảng 1 giây sau khi cắm sạc.
        // Nắp đang mở thì đặt lại là kịp. Nắp đang đóng thì máy ngủ ngay, app thường không chặn được.
        let battery = device.battery
        if plugged != (battery == nil) { plugged.toggle(); renew = 10 }
        if renew > 0 || ticks % 30 == 0 { renew = max(renew - 1, 0); device.hold(lid: true) }
        if slept, !device.locked {
            slept = false
            notify(Toast(symbol: "moon.zzz.fill", good: false, title: "Máy đã ngủ khi gập nắp", text: "Hãy cắm sạc trước khi gập"))
        }
        if ticks % 15 == 0, let b = battery, b <= Self.lowest {
            stop()
            notify(Toast(symbol: "battery.25percent", good: false, title: "Đã tắt giữ máy thức", text: "Pin còn \(b)%"))
            return
        }
        updateDisplay()
    }

    func woke() {
        guard on else { return }
        device.hold(lid: true)
        if device.sleptByLid { slept = true }   // chờ mở khóa rồi mới báo
    }

    private func updateDisplay() {
        guard display > 0 else { device.hold(display: display < 0); return }
        let due = device.idle >= Double(display) * 60
        device.hold(display: !due)
        if !due { dark = false; return }
        // Hẹn giờ của macOS có thể dài hơn, nên tự tắt màn hình, trừ khi app khác đang cần nó sáng.
        if !dark, !device.displayWanted { dark = true; device.displayOff() }
    }
}

/// Chỉ để hiện biểu tượng ở tai thỏ khi đang bật.
struct AwakeModule: NotchModule {
    let on: Bool
    let id = "awake", priority = 1
    var isActive: Bool { on }
    var expandedHeight: CGFloat { 0 }
    var compactView: AnyView { AnyView(Self.icon(12)) }
    var expandedView: AnyView { AnyView(EmptyView()) }
    static func icon(_ size: CGFloat) -> some View {
        Image(systemName: "cup.and.saucer.fill").font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.source("Claude"))
            .accessibilityLabel("Đang giữ máy thức")
    }
}
