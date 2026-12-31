import Foundation
import AppKit
import Carbon.HIToolbox

/// A keyboard shortcut stored as a Carbon key code + modifiers.
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon modifier mask

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    static func from(event: NSEvent) -> Shortcut? {
        var mods: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.control) { mods |= UInt32(controlKey) }
        if f.contains(.option) { mods |= UInt32(optionKey) }
        if f.contains(.shift) { mods |= UInt32(shiftKey) }
        if f.contains(.command) { mods |= UInt32(cmdKey) }
        let code = UInt32(event.keyCode)
        let isFunctionKey = (96...122).contains(Int(code))
        guard mods != 0 || isFunctionKey else { return nil }
        return Shortcut(keyCode: code, modifiers: mods)
    }

    static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 53: "Esc",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L",
            46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W",
            7: "X", 16: "Y", 6: "Z", 29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7",
            28: "8", 25: "9", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`", 27: "-", 24: "=",
        ]
        return names[code] ?? "Key \(code)"
    }

    static let dictateDefault = Shortcut(keyCode: 49, modifiers: UInt32(optionKey))                       // ⌥Space
    static let rewriteDefault = Shortcut(keyCode: 15, modifiers: UInt32(optionKey) | UInt32(cmdKey))      // ⌥⌘R
    static let captureDefault = Shortcut(keyCode: 45, modifiers: UInt32(controlKey) | UInt32(optionKey))  // ⌃⌥N
    static let meetingDefault = Shortcut(keyCode: 46, modifiers: UInt32(controlKey) | UInt32(optionKey))  // ⌃⌥M
    static let writingDefault = Shortcut(keyCode: 13, modifiers: UInt32(optionKey) | UInt32(cmdKey))      // ⌥⌘W

    static func load(_ key: String, default value: Shortcut) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return value }
        if data.isEmpty { return nil }
        return (try? JSONDecoder().decode(Shortcut.self, from: data)) ?? value
    }

    static func save(_ shortcut: Shortcut?, key: String) {
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.set(Data(), forKey: key)
        }
    }
}

/// Global shortcuts that work in any app (Carbon hot keys; no Accessibility permission needed).
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    enum Action: UInt32, CaseIterable {
        case dictate = 1, rewrite, capture, meeting, cancel, writingBar
        var defaultsKey: String { "hotkey.\(rawValue)" }
    }

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: (Bool) -> Void] = [:]
    private var installed = false

    func install() {
        guard !installed else { return }
        installed = true
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return noErr }
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotKey.id
            DispatchQueue.main.async { HotKeyCenter.shared.fire(id, pressed: pressed) }
            return noErr
        }, 2, &specs, nil, nil)
    }

    func register(_ action: Action, shortcut: Shortcut?, handler: @escaping (Bool) -> Void) {
        install()
        unregister(action)
        handlers[action.rawValue] = handler
        guard let shortcut else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x5348_4457), id: action.rawValue)  // 'SHDW'
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs[action.rawValue] = ref }
    }

    func unregister(_ action: Action) {
        if let ref = refs[action.rawValue] { UnregisterEventHotKey(ref) }
        refs[action.rawValue] = nil
    }

    private func fire(_ id: UInt32, pressed: Bool) {
        handlers[id]?(pressed)
    }
}

/// Types text into whichever app is in front (clipboard + ⌘V), then restores the clipboard.
enum TextInserter {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Returns false when Accessibility isn't allowed (text is left on the clipboard instead).
    @discardableResult
    static func insert(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.pasteboardItems?.map { item -> [NSPasteboard.PasteboardType: Data] in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { if let data = item.data(forType: type) { copy[type] = data } }
            return copy
        } ?? []
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        guard isTrusted else { return false }
        postKey(9, flags: .maskCommand)   // V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            pasteboard.clearContents()
            let items = saved.map { dict -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in dict { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        return true
    }

    /// Types text straight into the front app (no clipboard), in small pieces.
    static func type(_ text: String) {
        guard isTrusted, !text.isEmpty else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            var end = min(i + 18, units.count)
            // Don't split a surrogate pair.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            var chunk = Array(units[i..<end])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.flags = []   // don't pick up ⌥ / ⌘ still held from the dictation shortcut
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                e?.post(tap: .cghidEventTap)
            }
            i = end
        }
    }

    /// Copies the current selection in the front app (⌘C) and returns it.
    static func copySelection() async -> String? {
        guard isTrusted else { return nil }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        postKey(8, flags: .maskCommand)   // C
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if pasteboard.changeCount != before { return pasteboard.string(forType: .string) }
        }
        return nil
    }

    static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        down?.flags = flags
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    static var frontAppName: String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    private static func selectedRange(_ el: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    /// Selects the `count` characters just before the cursor (the text Shadow just typed).
    static func selectBackward(_ count: Int) {
        guard count > 0 else { return }
        if let el = focusedElement(), let r = selectedRange(el), r.location >= count {
            var range = CFRange(location: r.location - count, length: count)
            if let v = AXValueCreate(.cfRange, &range),
               AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) == .success {
                return
            }
        }
        // Fallback for apps without text accessibility (some browsers): Shift + Left arrow.
        for _ in 0..<min(count, 4000) { postKey(123, flags: .maskShift) }
    }

    /// Where the cursor or selection is on screen (Cocoa coordinates), when the app tells us.
    static func caretRect() -> NSRect? {
        guard let el = focusedElement(), let r = selectedRange(el) else { return nil }
        var range = CFRange(location: max(0, r.location), length: max(1, r.length))
        guard let rv = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &rect), rect.width >= 0, rect.height > 0 else { return nil }
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
