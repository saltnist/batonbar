import Carbon.HIToolbox

/// Phím tắt toàn cục Option + N. Dùng Carbon vì cách này không cần quyền Trợ năng.
@MainActor
enum HotKey {
    private static var action: () -> Void = {}
    private static var ref: EventHotKeyRef?

    /// Trả false nếu app khác đã giữ phím này.
    static func register(_ run: @escaping () -> Void) -> Bool {
        action = run
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { HotKey.action() }
            return noErr
        }, 1, &type, nil, nil)
        let id = EventHotKeyID(signature: 0x4E74_6368, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
