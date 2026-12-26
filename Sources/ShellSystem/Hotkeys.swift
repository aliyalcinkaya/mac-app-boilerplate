import Carbon
import ShellCore

/// Shortcuts that work from any app. Uses Carbon's hot keys, which need no Accessibility permission.
@MainActor public final class SystemHotkeys: HotkeyRegistering {
    private struct Entry { var number: UInt32; var ref: EventHotKeyRef; var keys: Keys; var action: @MainActor () -> Void }
    struct Keys: Equatable { var code: UInt32; var modifiers: UInt32 }
    private var entries: [String: Entry] = [:]
    private var nextNumber: UInt32 = 1
    private var handler: EventHandlerRef?
    private static let signature = OSType(0x5348_4C4C) // "SHLL"

    public init() {}

    isolated deinit {
        for entry in entries.values { UnregisterEventHotKey(entry.ref) }
        if let handler { RemoveEventHandler(handler) }
    }

    public func register(_ shortcut: KeyShortcut?, id: String, action: @escaping @MainActor () -> Void) throws {
        guard let shortcut else { remove(id); return }
        guard shortcut.command || shortcut.control || shortcut.option, let code = Self.keyCode(for: shortcut.key) else {
            throw ShellError(.invalid, String(localized: "\(shortcut.display) can’t be used from other apps."),
                             recovery: String(localized: "Use a key together with ⌘, ⌥ or ⌃."))
        }
        let keys = Keys(code: code, modifiers: Self.modifiers(shortcut))
        if let old = entries[id], old.keys == keys { entries[id]?.action = action; return }
        guard !entries.contains(where: { $0.value.keys == keys }), !Self.systemUses(keys) else { throw taken(shortcut) }
        try installHandler()
        var ref: EventHotKeyRef?
        // Exclusive, because without it macOS reports no conflict at all.
        let status = RegisterEventHotKey(keys.code, keys.modifiers, EventHotKeyID(signature: Self.signature, id: nextNumber),
                                         GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else { throw taken(shortcut) }
        // Only now, so a failed change leaves the old shortcut working.
        remove(id)
        entries[id] = Entry(number: nextNumber, ref: ref, keys: keys, action: action)
        nextNumber += 1
    }

    private func remove(_ id: String) { if let entry = entries.removeValue(forKey: id) { UnregisterEventHotKey(entry.ref) } }

    private func taken(_ shortcut: KeyShortcut) -> ShellError {
        ShellError(.notAllowed, String(localized: "\(shortcut.display) is already used."),
                   recovery: String(localized: "Choose another shortcut."))
    }

    fileprivate func pressed(_ number: UInt32) { entries.values.first { $0.number == number }?.action() }

    private func installHandler() throws {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                 MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == SystemHotkeys.signature else { return OSStatus(eventNotHandledErr) }
            let number = id.id, address = UInt(bitPattern: context)
            // Carbon delivers events on the main thread.
            MainActor.assumeIsolated {
                Unmanaged<SystemHotkeys>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue().pressed(number)
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw ShellError(.failed, String(localized: "macOS refused the shortcut.")) }
    }

    static func modifiers(_ shortcut: KeyShortcut) -> UInt32 {
        UInt32((shortcut.command ? cmdKey : 0) | (shortcut.option ? optionKey : 0) | (shortcut.control ? controlKey : 0) | (shortcut.shift ? shiftKey : 0))
    }

    /// Spotlight, input sources, screenshots: macOS takes these keys before any app sees them.
    private static func systemUses(_ keys: Keys) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && ($0[kHISymbolicHotKeyCode as String] as? Int).map { $0 == Int(keys.code) } == true
                && ($0[kHISymbolicHotKeyModifiers as String] as? Int).map { UInt32(truncatingIfNeeded: $0) } == keys.modifiers
        }
    }

    private static let namedKeys: [String: Int] = [
        "space": kVK_Space, "return": kVK_Return, "delete": kVK_Delete, "escape": kVK_Escape, "tab": kVK_Tab,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
    ]

    /// The physical key that types `key` on the current keyboard layout.
    static func keyCode(for key: String) -> UInt32? {
        if let named = namedKeys[key] { return UInt32(named) }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return layout.withUnsafeBytes { bytes in
            guard let table = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            // Keypad keys type the same characters, so prefer the lower codes of the main block.
            return (UInt16(0)..<128).first { code in
                var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(table, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                return status == noErr && String(utf16CodeUnits: characters, count: length).lowercased() == key
            }.map(UInt32.init)
        }
    }
}
