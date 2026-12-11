import AppKit
import Carbon

private final class FakeRegistrar: ShortcutBackend {
    var occupied = Set<ShortcutChord>()
    var binding = [UInt32: ShortcutChord]()
    var available = true
    var registerCount = 0
    private var callback: ((UInt32) -> Void)?
    func start(_ pressed: @escaping (UInt32) -> Void) -> Bool { callback = pressed; return available }
    func register(_ chord: ShortcutChord, token: UInt32) -> Bool {
        registerCount += 1
        guard available, !occupied.contains(chord), !binding.values.contains(chord) else { return false }
        binding[token] = chord
        return true
    }
    func unregister(_ token: UInt32) { binding.removeValue(forKey: token) }
    func stop() { binding.removeAll(); callback = nil }
    func press(_ chord: ShortcutChord) {
        if let id = binding.first(where: { $0.value == chord })?.key { callback?(id) }
    }
}

@main
private enum ShortcutTests {
    @MainActor static func main() {
        let name = "pagegap.keytests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let standard = ShortcutProfile.standard
        let hidden = standard.global[.toggle]!, back = standard.global[.previous]!, forward = standard.global[.next]!
        let f = FakeRegistrar()
        var receives: [ReaderKey] = []
        var n = 0
        func check(_ ok: @autoclosure () -> Bool, _ note: String, line: Int = #line) {
            n += 1
            if !ok() { fatalError("Shortcut test \(n) (line \(line)): \(note)") }
        }
        func event(_ code: UInt32, _ flags: NSEvent.ModifierFlags = [], _ type: NSEvent.EventType = .keyDown) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false,
                             keyCode: UInt16(code))!
        }
        let a = ShortcutChord(UInt32(kVK_ANSI_A)), complex = ShortcutChord(UInt32(kVK_F17), ShortcutChord.control | ShortcutChord.shift)
        let m = HotKeys(defaults: defaults, backend: f) { receives.append($0) }
        check(ReaderKey.allCases.count >= 23 && m.active == Set([.toggle, .previous, .next]), "three passive global defaults")
        check(!m.hasUnavailableShortcuts && m.displayLabel(for: .toggle) == "⌃⌥⌘H", "working label")
        check(m.action(for: event(UInt32(kVK_RightArrow))) == .next, "right arrow local")
        check(m.action(for: event(UInt32(kVK_RightArrow), [.command, .numericPad, .function])) == .nextChapter, "local modifiers ignore device-only flags")
        check(m.action(for: event(UInt32(kVK_Space))) == .auto && m.action(for: event(UInt32(kVK_F12))) == .border, "space and border")
        check(m.action(for: event(UInt32(kVK_F11))) == .fullScreen && m.action(for: event(a.code)) == nil, "fullscreen, ordinary typing not a default")
        check(m.action(for: event(UInt32(kVK_ANSI_F), .command, .keyUp)) == nil, "no key-up repeats")
        f.press(hidden); check(receives == [.toggle], "global delivery")
        m.consumeRecorded = { $0 == hidden }; f.press(hidden)
        check(receives == [.toggle], "recording an assigned combination must not trigger its action")
        m.consumeRecorded = nil
        f.occupied.insert(complex)
        let snap = f.binding
        check(m.assign(complex, to: .toggle, in: .global) != nil && f.binding == snap, "OS collision leaves working keys alive")
        check(defaults.object(forKey: ShortcutProfile.storageKey) == nil, "failed edit does not persist")
        check(m.assign(hidden, to: .next, in: .global) != nil, "duplicate global key")
        check(m.assign(standard.local[.find]!, to: .open, in: .global) != nil, "local/global shadow conflict")
        check(m.assign(a, to: .toggle, in: .global) != nil && !a.allowed(in: .global), "don't steal ordinary Word typing")
        check(!ShortcutChord(a.code, ShortcutChord.shift).allowed(in: .global), "shift-letter not safe globally")
        check(ShortcutChord(UInt32(kVK_F16)).allowed(in: .global), "functional bare key supported")
        check(m.assign(a, to: .find, in: .local) == nil && m.action(for: event(a.code)) == .find, "change a local key")
        check(m.action(for: event(UInt32(kVK_ANSI_F), .command)) == nil && f.binding == snap, "editing local keys never registers OS shortcuts")
        check(m.assign(nil, to: .toggle, in: .global) == nil && !m.active.contains(.toggle) && !m.hasUnavailableShortcuts, "intentional clear is not a conflict")
        let restored = ShortcutProfile.load(defaults)
        check(restored.local[.find] == a && restored.global[.toggle] == nil && restored.global[.next] == forward, "including disabled default survives reload")
        let f2 = FakeRegistrar()
        let reload = HotKeys(defaults: defaults, backend: f2) { _ in }
        check(!reload.active.contains(.toggle) && reload.action(for: event(a.code)) == .find, "app relaunch")
        check(m.restoreDefaults() == nil && m.profile.local == standard.local && m.profile.global == standard.global, "reset both scopes")
        check(m.assign(nil, to: .previous, in: .global) == nil && m.assign(back, to: .next, in: .global) == nil, "reassign released key")
        check(m.assign(forward, to: .previous, in: .global) == nil, "swap global keys")
        receives = []
        f.press(back); f.press(forward); check(receives == [.next, .previous], "new action routing")
        let calls = f.registerCount
        check(m.restoreDefaults() == nil && f.registerCount == calls, "atomically reset a permutation using already held OS bindings")
        receives = []
        f.press(back); f.press(forward); check(receives == [.previous, .next], "reset routing")
        check(m.assign(nil, to: .toggle, in: .global) == nil && m.assign(nil, to: .next, in: .global) == nil, "prepare two needed bindings")
        let before = f.binding, bytes = defaults.data(forKey: ShortcutProfile.storageKey)
        f.occupied.insert(forward)
        check(m.restoreDefaults() != nil && f.binding == before, "failed batch reset unregisters its provisional binding")
        check(m.profile.global.count == 1 && defaults.data(forKey: ShortcutProfile.storageKey) == bytes, "rollback profile and disk")
        f.occupied.remove(forward)
        check(m.restoreDefaults() == nil, "restore after system releases key")
        let busy = FakeRegistrar(); busy.occupied.insert(hidden)
        let third = HotKeys(defaults: defaults, backend: busy) { _ in }
        check(third.hasUnavailableShortcuts && !third.active.contains(.toggle) && third.active.contains(.next), "startup conflict isolated")
        check(third.assign(a, to: .find, in: .local) == nil, "unrelated startup conflict does not prevent a local edit")
        busy.occupied.remove(hidden); third.retryUnavailable()
        check(!third.hasUnavailableShortcuts && third.active.contains(.toggle), "recover available OS key")
        check(third.assign(ShortcutChord(9999), to: .settings, in: .local) != nil, "malformed physical keycode")
        defaults.set(Data([255, 128, 0]), forKey: ShortcutProfile.storageKey)
        check(ShortcutProfile.load(defaults).global == standard.global, "damaged preferences fallback")
        print("PageGap: \(n) keyboard shortcut checks passed.")
    }
}
