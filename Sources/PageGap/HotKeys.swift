import Carbon
import Foundation

enum ReaderKey: UInt32, CaseIterable {
    case toggle = 1, previous, next
    var keyCode: UInt32 {
        switch self {
        case .toggle: return UInt32(kVK_ANSI_H)
        case .previous: return UInt32(kVK_LeftArrow)
        case .next: return UInt32(kVK_RightArrow)
        }
    }
    var label: String {
        switch self {
        case .toggle: return "⌃⌥⌘H"
        case .previous: return "⌃⌥⌘←"
        case .next: return "⌃⌥⌘→"
        }
    }
}

/// Registers three explicit system shortcuts. It never monitors arbitrary typing.
final class HotKeys {
    private static let signature: OSType = 0x50414745 // PAGE
    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    private(set) var active: Set<ReaderKey> = []
    private let receive: (ReaderKey) -> Void

    init(receive: @escaping (ReaderKey) -> Void) {
        self.receive = receive
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(GetApplicationEventTarget(), { _, event, ptr in
            guard let event = event, let ptr = ptr else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID(signature: 0, id: 0)
            let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == HotKeys.signature,
                  let action = ReaderKey(rawValue: key.id) else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKeys>.fromOpaque(ptr).takeUnretainedValue()
            owner.receive(action)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        for action in ReaderKey.allCases {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(action.keyCode, UInt32(controlKey | optionKey | cmdKey),
                                             EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref {
                refs.append(ref)
                active.insert(action)
            }
        }
    }

    deinit {
        for ref in refs { UnregisterEventHotKey(ref) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}
