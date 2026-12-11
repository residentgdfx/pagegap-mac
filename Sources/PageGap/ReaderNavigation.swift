import Foundation

// A compact occurrence index. Stream over extended grapheme clusters, not UTF-16
// units, so a position is directly usable by the text overlay. Store at most
// one block per 64 characters, including when a small word occurs millions of times.
enum ReaderLookup {
    struct Hit: Equatable {
        let offset: Int
        let ordinal: Int  // one-based within all occurrences, including overlaps
        let wrapped: Bool
    }

    struct Occurrences {
        private struct Block {
            let number: Int
            let before: Int
            var bits: UInt64
        }
        private var blocks: [Block] = []
        private(set) var count = 0

        init?(text: String, term: String, cancelled: () -> Bool = { false }) {
            guard !term.isEmpty, !cancelled() else { return nil }
            let needle = Array(term)
            var prefix = [Int](repeating: 0, count: needle.count)
            var matched = 0
            if needle.count > 1 {
                for i in 1..<needle.count {
                    if i & 4095 == 0 && cancelled() { return nil }
                    while matched > 0 && needle[i] != needle[matched] { matched = prefix[matched - 1] }
                    if needle[i] == needle[matched] { matched += 1 }
                    prefix[i] = matched
                }
            }
            matched = 0
            for (i, c) in text.enumerated() {
                if i & 4095 == 0 && cancelled() { return nil }
                while matched > 0 && c != needle[matched] { matched = prefix[matched - 1] }
                if c == needle[matched] { matched += 1 }
                if matched == needle.count {
                    let pos = i + 1 - matched
                    let block = pos >> 6
                    if blocks.last?.number != block {
                        blocks.append(Block(number: block, before: count, bits: 0))
                    }
                    blocks[blocks.count - 1].bits |= UInt64(1) << (pos & 63)
                    count += 1
                    matched = prefix[matched - 1] // keep overlapping matches
                }
            }
            if cancelled() { return nil }
        }

        private func lowerBound(_ number: Int) -> Int {
            var low = 0, high = blocks.count
            while low < high {
                let mid = low + (high - low) / 2
                if blocks[mid].number < number { low = mid + 1 } else { high = mid }
            }
            return low
        }
        private func hit(_ block: Block, _ bit: Int, wrapped: Bool) -> Hit {
            let earlier = block.bits & ((UInt64(1) << bit) - 1)
            return Hit(offset: block.number * 64 + bit,
                       ordinal: block.before + earlier.nonzeroBitCount + 1, wrapped: wrapped)
        }

        /// Starts strictly after/before the current position, even for overlapping matches.
        /// When wrapping is off a boundary leaves the book untouched.
        func adjacent(to anchor: Int, forward: Bool, wrap: Bool = false) -> Hit? {
            guard let first = blocks.first, let last = blocks.last else { return nil }
            let number = max(0, anchor) >> 6, bit = max(0, anchor) & 63
            let i = lowerBound(number)
            if forward {
                if anchor < 0 { return hit(first, first.bits.trailingZeroBitCount, wrapped: false) }
                var j = i
                if j < blocks.count && blocks[j].number == number {
                    let mask = bit == 63 ? UInt64(0) : UInt64.max << (bit + 1)
                    let bits = blocks[j].bits & mask
                    if bits != 0 { return hit(blocks[j], bits.trailingZeroBitCount, wrapped: false) }
                    j += 1
                }
                if j < blocks.count { return hit(blocks[j], blocks[j].bits.trailingZeroBitCount, wrapped: false) }
                return wrap ? hit(first, first.bits.trailingZeroBitCount, wrapped: true) : nil
            } else {
                if anchor > 0 && i < blocks.count && blocks[i].number == number {
                    let bits = blocks[i].bits & ((UInt64(1) << bit) - 1)
                    if bits != 0 { return hit(blocks[i], 63 - bits.leadingZeroBitCount, wrapped: false) }
                }
                if anchor > 0 && i > 0 {
                    let prior = blocks[i - 1]
                    return hit(prior, 63 - prior.bits.leadingZeroBitCount, wrapped: false)
                }
                return wrap ? hit(last, 63 - last.bits.leadingZeroBitCount, wrapped: true) : nil
            }
        }
    }

    enum Unit: Equatable { case percent, character }
    static func offset(_ entry: String, unit: Unit, count: Int) -> Int? {
        guard count > 0 else { return nil }
        var value = entry.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        switch unit {
        case .percent:
            if value.last == "%" { value.removeLast(); value = value.trimmingCharacters(in: .whitespaces) }
            guard let number = Double(value), number.isFinite else { return nil }
            if number <= 0 { return 0 }
            if number >= 100 { return count - 1 }
            return min(count - 1, Int(number * Double(count) / 100))
        case .character:
            guard let number = Int(value), (1...count).contains(number) else { return nil }
            return number - 1
        }
    }
}

#if canImport(AppKit)
import AppKit

private final class ReaderSearchTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

// LSUIElement apps need not have an Edit menu. Keep normal input editing shortcuts
// available in our own fields without installing a keyboard monitor for other apps.
@MainActor
private final class ReaderNavigationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 && mods.isEmpty { performClose(nil); return true }
        if mods == .command, let editor = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil); return true
            case "c": editor.copy(nil); return true
            case "x": editor.cut(nil); return true
            case "v": editor.paste(nil); return true
            case "z": editor.undoManager?.undo(); return true
            default: break
            }
        } else if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z",
                  let editor = firstResponder as? NSTextView {
            editor.undoManager?.redo(); return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class ReaderNavigation: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    struct Context {
        let id: String
        let text: String
        let anchor: Int
        let count: Int
        let pageEnd: Int
        init(id: String, text: String, anchor: Int, count: Int? = nil, pageEnd: Int? = nil) {
            self.id = id
            self.text = text
            self.anchor = anchor
            self.count = count ?? text.count
            self.pageEnd = pageEnd ?? anchor
        }
    }

    private let context: () -> Context?
    private let jump: (Int) -> Void
    private let queue = DispatchQueue(label: "io.pagegap.book-search", qos: .userInitiated)
    private var ticket: ReaderSearchTicket?
    private var cache: (id: String, text: String, term: String, matches: ReaderLookup.Occurrences)?
    private var jumpSnapshot: Context?
    private var findPanel: NSPanel?
    private var jumpPanel: NSPanel?
    private let queryField = NSTextField(string: "")
    private let goField = NSTextField(string: "")
    private let searchStatus = NSTextField(labelWithString: "")
    private let goStatus = NSTextField(labelWithString: "")
    private let wrapping = NSButton(checkboxWithTitle: "到边界后循环", target: nil, action: nil)
    private let unit = NSPopUpButton(frame: .zero, pullsDown: false)

    init(context: @escaping () -> Context?, jump: @escaping (Int) -> Void) {
        self.context = context
        self.jump = jump
        super.init()
    }

    private func panel(_ title: String, _ size: NSSize) -> NSPanel {
        let p = ReaderNavigationPanel(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.titled, .closable],
                                      backing: .buffered, defer: false)
        p.title = title; p.isReleasedWhenClosed = false; p.isFloatingPanel = true
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.delegate = self; p.center()
        return p
    }
    private func add(_ view: NSView, to p: NSPanel, _ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        view.frame = NSRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
        p.contentView?.addSubview(view)
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }
    private func note(_ label: NSTextField) {
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
    }
    private func present(_ p: NSPanel, field: NSTextField) {
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil); p.makeFirstResponder(field); field.selectText(nil)
    }
    func showFind() {
        if findPanel == nil {
            let p = panel("全文查找", NSSize(width: 424, height: 144))
            queryField.placeholderString = "输入书中的文字"
            queryField.setAccessibilityLabel("查找文字")
            queryField.delegate = self; queryField.target = self; queryField.action = #selector(performNext)
            add(queryField, to: p, 18, 98, 388, 26)
            wrapping.toolTip = "默认到达书首或书末时停下，不改变当前位置"
            add(wrapping, to: p, 18, 56, 148, 25)
            let prev = button("上一处", #selector(performPrevious))
            let next = button("下一处", #selector(performNext))
            next.keyEquivalent = "\r"
            add(prev, to: p, 237, 51, 83, 32); add(next, to: p, 323, 51, 83, 32)
            note(searchStatus)
            searchStatus.stringValue = "从当前位置向前或向后查找，区分大小写。"
            add(searchStatus, to: p, 18, 17, 388, 20)
            findPanel = p
        }
        if let p = findPanel { present(p, field: queryField) }
    }
    func findNext() { perform(forward: true) }
    func findPrevious() { perform(forward: false) }
    @objc private func performNext() { findNext() }
    @objc private func performPrevious() { findPrevious() }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === queryField else { return }
        cancelPending()
        searchStatus.stringValue = "按回车查下一处，Shift + 回车查上一处。"
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === queryField &&
            (commandSelector == #selector(NSResponder.insertNewline(_:))
             || commandSelector == #selector(NSResponder.insertLineBreak(_:))) {
            perform(forward: !NSEvent.modifierFlags.contains(.shift)); return true
        }
        return false
    }

    private func cancelPending() { ticket?.cancel(); ticket = nil }
    private func perform(forward: Bool) {
        let term = queryField.stringValue
        guard !term.isEmpty else { showFind(); return }
        // Bound pasted input before allocating the search prefix table.
        guard term.utf8.prefix(16_385).count <= 16_384 else {
            cancelPending(); searchStatus.stringValue = "查找内容过长，请缩短到一个词或一句话。"; return
        }
        guard let snapshot = context() else { return }
        // The second check also invalidates an index for a changed file reopened at the same path.
        if let existing = cache, existing.id == snapshot.id && existing.term == term && existing.text == snapshot.text {
            cancelPending(); select(existing.matches, anchor: snapshot.anchor, forward: forward); return
        }
        cancelPending()
        let job = ReaderSearchTicket(); ticket = job
        searchStatus.stringValue = "正在查找…"
        queue.async { [weak self] in
            guard let index = ReaderLookup.Occurrences(text: snapshot.text, term: term, cancelled: { job.isCancelled }),
                  !job.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.ticket === job, !job.isCancelled,
                      self.queryField.stringValue == term, let now = self.context(),
                      now.id == snapshot.id, now.text == snapshot.text else { return }
                self.ticket = nil
                self.cache = (snapshot.id, snapshot.text, term, index)
                self.select(index, anchor: now.anchor, forward: forward)
            }
        }
    }
    private func select(_ index: ReaderLookup.Occurrences, anchor: Int, forward: Bool) {
        if let hit = index.adjacent(to: anchor, forward: forward, wrap: wrapping.state == .on) {
            jump(hit.offset)
            var msg = "第 \(hit.ordinal) / \(index.count) 处 · 第 \(hit.offset + 1) 字"
            if hit.wrapped { msg += forward ? " · 已从书首继续" : " · 已从书末继续" }
            searchStatus.stringValue = msg
            if findPanel?.isKeyWindow == true { findPanel?.orderFront(nil) }
        } else {
            searchStatus.stringValue = index.count == 0 ? "全书没有找到这段文字。"
                : (forward ? "当前位置之后没有匹配。可向前查找或勾选循环。" : "当前位置之前没有匹配。可向后查找或勾选循环。")
            if findPanel?.isVisible != true { NSSound.beep() }
        }
    }

    func showJump() {
        guard let snapshot = context() else { return }
        if jumpPanel == nil {
            let p = panel("跳转到阅读位置", NSSize(width: 382, height: 143))
            unit.addItems(withTitles: ["进度百分比", "字符位置"])
            unit.target = self; unit.action = #selector(unitChanged)
            unit.setAccessibilityLabel("位置单位")
            goField.setAccessibilityLabel("目标位置")
            goField.target = self; goField.action = #selector(commitJump)
            add(unit, to: p, 15, 92, 129, 30)
            add(goField, to: p, 153, 95, 210, 26)
            note(goStatus); add(goStatus, to: p, 18, 63, 345, 20)
            let go = button("跳转", #selector(commitJump)); go.keyEquivalent = "\r"
            add(go, to: p, 284, 15, 81, 32)
            jumpPanel = p
        }
        jumpSnapshot = snapshot
        refreshJump(snapshot)
        if let p = jumpPanel { present(p, field: goField) }
    }
    private func refreshJump(_ snapshot: Context) {
        let n = max(1, snapshot.count)
        if unit.indexOfSelectedItem == 0 {
            let percent = 100.0 * Double(min(n, max(0, snapshot.pageEnd))) / Double(n)
            goField.stringValue = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), percent)
            goStatus.stringValue = "输入 0–100；0 为书首，100 为最后一个字。"
        } else {
            goField.stringValue = String(min(n, max(0, snapshot.anchor) + 1))
            goStatus.stringValue = "输入 1–\(n)；换行及表情符号各算一个字符。"
        }
    }
    @objc private func unitChanged() {
        guard let snapshot = context() else { return }
        jumpSnapshot = snapshot; refreshJump(snapshot)
        jumpPanel?.makeFirstResponder(goField); goField.selectText(nil)
    }
    @objc private func commitJump() {
        guard let now = context() else { return }
        guard let prior = jumpSnapshot, prior.id == now.id, prior.text == now.text else {
            jumpSnapshot = now; refreshJump(now); goStatus.stringValue = "已换书，请确认新书的位置后再跳转。"; return
        }
        let mode: ReaderLookup.Unit = unit.indexOfSelectedItem == 0 ? .percent : .character
        guard let target = ReaderLookup.offset(goField.stringValue, unit: mode, count: now.count) else {
            goStatus.stringValue = mode == .percent ? "请输入有效的百分数，例如 32.50。" : "请输入 1–\(now.count) 之间的整数。"
            goField.selectText(nil); return
        }
        jumpPanel?.orderOut(nil); jumpSnapshot = nil; jump(target)
    }
    func windowWillClose(_ notification: Notification) {
        guard let p = notification.object as? NSWindow else { return }
        if p === findPanel { cancelPending() }
        if p === jumpPanel { jumpSnapshot = nil }
    }
    /// Call when hiding the reader so an explicitly opened tool never stays on-screen.
    func dismiss() {
        cancelPending(); findPanel?.orderOut(nil); jumpPanel?.orderOut(nil); jumpSnapshot = nil
    }
}
#endif
