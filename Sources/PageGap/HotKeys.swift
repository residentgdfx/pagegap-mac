import AppKit
import Carbon

// Stable identifiers also keep existing settings readable when actions are added.
enum ReaderKey: UInt32, CaseIterable {
    case toggle = 1, previous, next, open, pin, border, auto, find, goTo, bookmark,
         top, bottom, nextChapter, previousChapter, mouse, copy, settings,
         fullScreen, lineUp, lineDown, fontLarger, fontSmaller, hoverHide

    var title: String {
        switch self {
        case .toggle: return "显示 / 隐藏"
        case .previous: return "上一页"
        case .next: return "下一页"
        case .open: return "打开小说"
        case .pin: return "窗口置顶"
        case .border: return "切换边框"
        case .auto: return "自动翻页 / 暂停"
        case .find: return "查找文字"
        case .goTo: return "跳转进度"
        case .bookmark: return "添加 / 移除书签"
        case .top: return "跳到书首"
        case .bottom: return "跳到书末"
        case .nextChapter: return "下一章"
        case .previousChapter: return "上一章"
        case .mouse: return "切换鼠标穿透"
        case .copy: return "文本编辑与复制"
        case .settings: return "快捷键设置"
        case .fullScreen: return "切换全屏"
        case .lineUp: return "向上滚动"
        case .lineDown: return "向下滚动"
        case .fontLarger: return "放大字体"
        case .fontSmaller: return "缩小字体"
        case .hoverHide: return "移出后自动隐藏"
        }
    }
}

enum ShortcutScope: Int, CaseIterable { case local, global }

struct ShortcutChord: Hashable, Codable {
    let code: UInt32
    let flags: UInt32
    init(_ code: UInt32, _ flags: UInt32 = 0) { self.code = code; self.flags = flags }
    static let control = UInt32(controlKey), option = UInt32(optionKey)
    static let shift = UInt32(shiftKey), command = UInt32(cmdKey)
    static let ordinaryModifiers = control | option | shift | command

    static let keys: [(code: UInt32, name: String)] = [
        (UInt32(kVK_ANSI_A), "A"),
        (UInt32(kVK_ANSI_B), "B"),
        (UInt32(kVK_ANSI_C), "C"),
        (UInt32(kVK_ANSI_D), "D"),
        (UInt32(kVK_ANSI_E), "E"),
        (UInt32(kVK_ANSI_F), "F"),
        (UInt32(kVK_ANSI_G), "G"),
        (UInt32(kVK_ANSI_H), "H"),
        (UInt32(kVK_ANSI_I), "I"),
        (UInt32(kVK_ANSI_J), "J"),
        (UInt32(kVK_ANSI_K), "K"),
        (UInt32(kVK_ANSI_L), "L"),
        (UInt32(kVK_ANSI_M), "M"),
        (UInt32(kVK_ANSI_N), "N"),
        (UInt32(kVK_ANSI_O), "O"),
        (UInt32(kVK_ANSI_P), "P"),
        (UInt32(kVK_ANSI_Q), "Q"),
        (UInt32(kVK_ANSI_R), "R"),
        (UInt32(kVK_ANSI_S), "S"),
        (UInt32(kVK_ANSI_T), "T"),
        (UInt32(kVK_ANSI_U), "U"),
        (UInt32(kVK_ANSI_V), "V"),
        (UInt32(kVK_ANSI_W), "W"),
        (UInt32(kVK_ANSI_X), "X"),
        (UInt32(kVK_ANSI_Y), "Y"),
        (UInt32(kVK_ANSI_Z), "Z"),
        (UInt32(kVK_ANSI_0), "0"),
        (UInt32(kVK_ANSI_1), "1"),
        (UInt32(kVK_ANSI_2), "2"),
        (UInt32(kVK_ANSI_3), "3"),
        (UInt32(kVK_ANSI_4), "4"),
        (UInt32(kVK_ANSI_5), "5"),
        (UInt32(kVK_ANSI_6), "6"),
        (UInt32(kVK_ANSI_7), "7"),
        (UInt32(kVK_ANSI_8), "8"),
        (UInt32(kVK_ANSI_9), "9"),
        (UInt32(kVK_LeftArrow), "←"),
        (UInt32(kVK_RightArrow), "→"),
        (UInt32(kVK_UpArrow), "↑"),
        (UInt32(kVK_DownArrow), "↓"),
        (UInt32(kVK_Space), "空格"),
        (UInt32(kVK_Return), "Return"),
        (UInt32(kVK_Tab), "Tab"),
        (UInt32(kVK_Escape), "Esc"),
        (UInt32(kVK_Delete), "退格"),
        (UInt32(kVK_ForwardDelete), "向前删除"),
        (UInt32(kVK_Home), "Home"),
        (UInt32(kVK_End), "End"),
        (UInt32(kVK_PageUp), "Page Up"),
        (UInt32(kVK_PageDown), "Page Down"),
        (UInt32(kVK_ANSI_Equal), "="),
        (UInt32(kVK_ANSI_Minus), "-"),
        (UInt32(kVK_ANSI_LeftBracket), "["),
        (UInt32(kVK_ANSI_RightBracket), "]"),
        (UInt32(kVK_ANSI_Backslash), "\\"),
        (UInt32(kVK_ANSI_Semicolon), ";"),
        (UInt32(kVK_ANSI_Quote), "'"),
        (UInt32(kVK_ANSI_Comma), ","),
        (UInt32(kVK_ANSI_Period), "."),
        (UInt32(kVK_ANSI_Slash), "/"),
        (UInt32(kVK_ANSI_Grave), "`"),
        (UInt32(kVK_F1), "F1"),
        (UInt32(kVK_F2), "F2"),
        (UInt32(kVK_F3), "F3"),
        (UInt32(kVK_F4), "F4"),
        (UInt32(kVK_F5), "F5"),
        (UInt32(kVK_F6), "F6"),
        (UInt32(kVK_F7), "F7"),
        (UInt32(kVK_F8), "F8"),
        (UInt32(kVK_F9), "F9"),
        (UInt32(kVK_F10), "F10"),
        (UInt32(kVK_F11), "F11"),
        (UInt32(kVK_F12), "F12"),
        (UInt32(kVK_F13), "F13"),
        (UInt32(kVK_F14), "F14"),
        (UInt32(kVK_F15), "F15"),
        (UInt32(kVK_F16), "F16"),
        (UInt32(kVK_F17), "F17"),
        (UInt32(kVK_F18), "F18"),
        (UInt32(kVK_F19), "F19"),
        (UInt32(kVK_F20), "F20"),
        (UInt32(kVK_ANSI_Keypad0), "数字键盘 0"),
        (UInt32(kVK_ANSI_Keypad1), "数字键盘 1"),
        (UInt32(kVK_ANSI_Keypad2), "数字键盘 2"),
        (UInt32(kVK_ANSI_Keypad3), "数字键盘 3"),
        (UInt32(kVK_ANSI_Keypad4), "数字键盘 4"),
        (UInt32(kVK_ANSI_Keypad5), "数字键盘 5"),
        (UInt32(kVK_ANSI_Keypad6), "数字键盘 6"),
        (UInt32(kVK_ANSI_Keypad7), "数字键盘 7"),
        (UInt32(kVK_ANSI_Keypad8), "数字键盘 8"),
        (UInt32(kVK_ANSI_Keypad9), "数字键盘 9"),
        (UInt32(kVK_ANSI_KeypadDecimal), "数字键盘 ."),
        (UInt32(kVK_ANSI_KeypadPlus), "数字键盘 +"),
        (UInt32(kVK_ANSI_KeypadMinus), "数字键盘 -"),
        (UInt32(kVK_ANSI_KeypadMultiply), "数字键盘 ×"),
        (UInt32(kVK_ANSI_KeypadDivide), "数字键盘 ÷"),
        (UInt32(kVK_ANSI_KeypadEnter), "数字键盘 ↩")
    ]
    private static let names = Dictionary(uniqueKeysWithValues: keys.map { ($0.code, $0.name) })
    private static let functionKeys = Set(keys.filter { $0.name.first == "F" && Int($0.name.dropFirst()) != nil }.map(\.code))
    var label: String {
        var s = ""
        if flags & Self.control != 0 { s += "⌃" }; if flags & Self.option != 0 { s += "⌥" }
        if flags & Self.shift != 0 { s += "⇧" }; if flags & Self.command != 0 { s += "⌘" }
        return s + (Self.names[code] ?? "?")
    }
    func allowed(in scope: ShortcutScope) -> Bool {
        guard Self.names[code] != nil, flags & ~Self.ordinaryModifiers == 0 else { return false }
        if scope == .local { return true }
        // Do not swallow a user's ordinary typing or bare navigation in other apps.
        return flags & (Self.control | Self.option | Self.command) != 0 || Self.functionKeys.contains(code)
    }
    init(event: NSEvent) {
        var flags: UInt32 = 0
        if event.modifierFlags.contains(.control) { flags |= Self.control }
        if event.modifierFlags.contains(.option) { flags |= Self.option }
        if event.modifierFlags.contains(.shift) { flags |= Self.shift }
        if event.modifierFlags.contains(.command) { flags |= Self.command }
        self.init(UInt32(event.keyCode), flags)
    }
}

struct ShortcutProfile {
    typealias Map = [ReaderKey: ShortcutChord]
    var local: Map
    var global: Map
    subscript(_ scope: ShortcutScope) -> Map {
        get { scope == .local ? local : global }
        set { if scope == .local { local = newValue } else { global = newValue } }
    }
    static let standard: ShortcutProfile = {
        let c = ShortcutChord.command, g = ShortcutChord.command | ShortcutChord.option | ShortcutChord.control
        return ShortcutProfile(local: [
            .toggle: .init(UInt32(kVK_ANSI_H), ShortcutChord.option),
            .previous: .init(UInt32(kVK_LeftArrow)), .next: .init(UInt32(kVK_RightArrow)),
            .open: .init(UInt32(kVK_ANSI_O), c), .pin: .init(UInt32(kVK_ANSI_T), c),
            .border: .init(UInt32(kVK_F12)), .fullScreen: .init(UInt32(kVK_F11)),
            .auto: .init(UInt32(kVK_Space)), .find: .init(UInt32(kVK_ANSI_F), c),
            .goTo: .init(UInt32(kVK_ANSI_G), c), .bookmark: .init(UInt32(kVK_ANSI_M), c),
            .top: .init(UInt32(kVK_Home)), .bottom: .init(UInt32(kVK_End)),
            .nextChapter: .init(UInt32(kVK_RightArrow), c),
            .previousChapter: .init(UInt32(kVK_LeftArrow), c),
            .copy: .init(UInt32(kVK_ANSI_E), c), .settings: .init(UInt32(kVK_ANSI_Comma), c),
            .lineUp: .init(UInt32(kVK_UpArrow)), .lineDown: .init(UInt32(kVK_DownArrow)),
            .fontLarger: .init(UInt32(kVK_ANSI_Equal), c),
            .fontSmaller: .init(UInt32(kVK_ANSI_Minus), c),
            .hoverHide: .init(UInt32(kVK_ANSI_P), ShortcutChord.control | ShortcutChord.option | ShortcutChord.shift)
        ], global: [.toggle: .init(UInt32(kVK_ANSI_H), g),
                    .previous: .init(UInt32(kVK_LeftArrow), g), .next: .init(UInt32(kVK_RightArrow), g)])
    }()
    static let storageKey = "PageGap.shortcuts.v1"
    private struct File: Codable {
        let version: Int
        let slots: [Slot]
    }
    private struct Slot: Codable {
        let id: UInt32
        let local: ShortcutChord?
        let global: ShortcutChord?
    }
    func save(_ defaults: UserDefaults) {
        let file = File(version: 1, slots: ReaderKey.allCases.map {
            Slot(id: $0.rawValue, local: local[$0], global: global[$0])
        })
        if let bytes = try? JSONEncoder().encode(file) { defaults.set(bytes, forKey: Self.storageKey) }
    }
    static func load(_ defaults: UserDefaults) -> ShortcutProfile {
        guard let data = defaults.data(forKey: storageKey),
              let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { return standard }
        var candidate = standard
        for s in file.slots {
            guard let action = ReaderKey(rawValue: s.id) else { continue }
            candidate.local[action] = s.local
            candidate.global[action] = s.global
        }
        var seen: [ShortcutChord: ReaderKey] = [:]
        var clean = ShortcutProfile(local: [:], global: [:])
        for scope: ShortcutScope in [.global, .local] {
            for action in ReaderKey.allCases {
                guard let v = candidate[scope][action], v.allowed(in: scope),
                      seen[v] == nil || seen[v] == action else { continue }
                seen[v] = action
                clean[scope][action] = v
            }
        }
        return clean
    }
}

// The registration layer only receives the explicitly registered combinations.
protocol ShortcutBackend: AnyObject {
    func start(_ pressed: @escaping (UInt32) -> Void) -> Bool
    func register(_ chord: ShortcutChord, token: UInt32) -> Bool
    func unregister(_ token: UInt32)
    func stop()
}

final class CarbonShortcutBackend: ShortcutBackend {
    private static let signature: OSType = 0x50414745
    private var handler: EventHandlerRef?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var pressed: ((UInt32) -> Void)?

    func start(_ pressed: @escaping (UInt32) -> Void) -> Bool {
        self.pressed = pressed
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, ptr in
            guard let event = event, let ptr = ptr else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID(signature: 0, id: 0)
            let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == CarbonShortcutBackend.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<CarbonShortcutBackend>.fromOpaque(ptr).takeUnretainedValue().pressed?(key.id)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }
    func register(_ chord: ShortcutChord, token: UInt32) -> Bool {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(chord.code, chord.flags, EventHotKeyID(signature: Self.signature, id: token),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref = ref else { return false }
        refs[token] = ref
        return true
    }
    func unregister(_ token: UInt32) {
        if let ref = refs.removeValue(forKey: token) { UnregisterEventHotKey(ref) }
    }
    func stop() {
        for token in Array(refs.keys) { unregister(token) }
        if let h = handler { RemoveEventHandler(h); handler = nil }
        pressed = nil
    }
    deinit { stop() }
}

final class HotKeys {
    private let defaults: UserDefaults
    private let backend: ShortcutBackend
    private let receive: (ReaderKey) -> Void
    private var ready = false
    private var token: UInt32 = 0
    private var held: [ShortcutChord: UInt32] = [:]
    private var routes: [UInt32: (ReaderKey, ShortcutChord)] = [:]
    private(set) var profile: ShortcutProfile
    private var editor: ShortcutSettingsController?
    var consumeRecorded: ((ShortcutChord) -> Bool)?

    init(defaults: UserDefaults = .standard, backend: ShortcutBackend = CarbonShortcutBackend(),
         receive: @escaping (ReaderKey) -> Void) {
        self.defaults = defaults; self.backend = backend; self.receive = receive
        self.profile = .load(defaults)
        ready = backend.start { [weak self] id in
            guard let self = self, let (action, chord) = self.routes[id] else { return }
            if self.consumeRecorded?(chord) != true { self.receive(action) }
        }
        retryUnavailable()
    }
    deinit { backend.stop() }
    var active: Set<ReaderKey> { Set(routes.values.map { $0.0 }) }
    var hasUnavailableShortcuts: Bool { active.count != profile.global.count }
    func displayLabel(for key: ReaderKey) -> String {
        guard let v = profile.global[key], held[v] != nil else { return "" }
        return v.label
    }
    // Invoke only from the reader's own focused window; never install a key event tap.
    func action(for event: NSEvent) -> ReaderKey? {
        guard event.type == .keyDown else { return nil }
        let chord = ShortcutChord(event: event)
        return profile.local.first(where: { $0.value == chord })?.key
    }
    private func acquire(_ chord: ShortcutChord) -> UInt32? {
        guard ready else { return nil }
        token &+= 1; if token == 0 { token = 1 }
        return backend.register(chord, token: token) ? token : nil
    }
    private func mapRoutes() {
        routes.removeAll(keepingCapacity: true)
        for (action, chord) in profile.global {
            if let id = held[chord] { routes[id] = (action, chord) }
        }
    }
    func retryUnavailable() {
        for action in ReaderKey.allCases {
            guard let chord = profile.global[action], held[chord] == nil else { continue }
            if let id = acquire(chord) { held[chord] = id }
        }
        mapRoutes()
    }
    func assign(_ chord: ShortcutChord?, to action: ReaderKey, in scope: ShortcutScope) -> String? {
        if let v = chord {
            guard v.allowed(in: scope) else {
                return scope == .global ? "全局快捷键请加 ⌃、⌥ 或 ⌘，或者单用 F 功能键。原设置未改。" : "这个按键暂不支持。"
            }
            for s in ShortcutScope.allCases {
                if let other = profile[s].first(where: { $0.value == v && $0.key != action }) {
                    return "这个组合已用于「\(other.key.title)」的\(s == .global ? "全局快捷键" : "窗口按键")。原设置未改。"
                }
            }
        }
        var next = profile
        next[scope][action] = chord
        return apply(next, require: scope == .global ? [action] : [])
    }
    func restoreDefaults() -> String? {
        apply(.standard, require: Set(ShortcutProfile.standard.global.keys))
    }
    private func apply(_ next: ShortcutProfile, require: Set<ReaderKey>) -> String? {
        // Bind the new keys before releasing any working keys. A failed change (including a
        // whole-profile reset) leaves live bindings and saved preferences exactly as they were.
        var reserved: [ShortcutChord: UInt32] = [:]
        for action in ReaderKey.allCases where require.contains(action) {
            guard let v = next.global[action], held[v] == nil, reserved[v] == nil else { continue }
            guard let id = acquire(v) else {
                for id in reserved.values { backend.unregister(id) }
                return "无法注册 \(v.label)，可能已被系统或其他 App 占用。原设置未改。"
            }
            reserved[v] = id
        }
        let needed = Set(next.global.values)
        for (chord, id) in held.filter({ !needed.contains($0.key) }) {
            backend.unregister(id); held.removeValue(forKey: chord)
        }
        held.merge(reserved) { old, _ in old }
        profile = next; mapRoutes(); profile.save(defaults)
        return nil
    }
    @MainActor func showSettings() {
        retryUnavailable()
        if editor == nil { editor = ShortcutSettingsController(registrar: self) }
        editor?.present()
    }
}
