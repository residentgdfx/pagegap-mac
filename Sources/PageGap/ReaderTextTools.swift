import Foundation

/// A local-only, case-sensitive transformation. No files are opened or changed.
enum ReaderTextFilter {
    struct Output {
        let text: String
        let matchCount: Int
        let firstRemoval: NSRange?
    }

    enum Problem: LocalizedError {
        case empty, tooLong, invalid(String), tooLarge, expensive, tooMany

        var errorDescription: String? {
            switch self {
            case .empty: return "请先输入关键词或表达式。"
            case .tooLong: return "规则过长（最多 512 个 UTF-16 单元）。"
            case .invalid(let detail): return "正则表达式无效：\(detail)"
            case .tooLarge: return "一次过滤最多处理 400 万个 UTF-16 单元。可先复制部分内容到新的工作台，或直接编辑并导出。"
            case .expensive: return "这条规则运行时间太长，已停止，没有修改文本。请缩短规则或缩小范围。"
            case .tooMany: return "匹配数量超过 20 万，已停止，没有修改文本。"
            }
        }
    }

    private static func expression(_ pattern: String, regularExpression: Bool) throws -> NSRegularExpression {
        guard !pattern.isEmpty else { throw Problem.empty }
        guard pattern.utf16.count <= 512 else { throw Problem.tooLong }
        let body = regularExpression ? pattern : NSRegularExpression.escapedPattern(for: pattern)
        do { return try NSRegularExpression(pattern: body) }
        catch { throw Problem.invalid(error.localizedDescription) }
    }

    static func validate(_ pattern: String, regularExpression: Bool) throws {
        _ = try expression(pattern, regularExpression: regularExpression)
    }

    static func apply(_ text: String, pattern: String, regularExpression: Bool) throws -> String {
        try transform(text, pattern: pattern, regularExpression: regularExpression).text
    }

    /// Zero-width matches are ignored. Whole-line mode removes complete matched
    /// lines (including their original terminators), and coalesces overlapping matches.
    static func transform(_ text: String, pattern: String, regularExpression: Bool,
                          wholeLines: Bool = false) throws -> Output {
        let regex = try expression(pattern, regularExpression: regularExpression)
        let source = text as NSString
        guard source.length <= 4_000_000 else { throw Problem.tooLarge }
        guard source.length > 0 else { return Output(text: text, matchCount: 0, firstRemoval: nil) }
        let clock = ProcessInfo.processInfo
        let until = clock.systemUptime + 1.75
        var failure: Problem?
        var groups: [NSRange] = []
        var count = 0
        // Count and merge first; no partial transformation can escape on error.
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: source.length)) { result, _, stop in
            if clock.systemUptime >= until {
                failure = .expensive
                stop.pointee = true
                return
            }
            guard let range = result?.range, range.location != NSNotFound, range.length > 0 else { return }
            count += 1
            if count > 200_000 {
                failure = .tooMany
                stop.pointee = true
                return
            }
            // Non-overlapping regex hits arrive in ascending order. Reusing a
            // line already covered avoids quadratic lineRange scans on long lines.
            if wholeLines, let last = groups.last,
               range.location >= last.location, NSMaxRange(range) <= NSMaxRange(last) { return }
            let toRemove = wholeLines ? source.lineRange(for: range) : range
            if let last = groups.last, toRemove.location <= NSMaxRange(last) {
                groups[groups.count - 1] = NSUnionRange(last, toRemove)
            } else {
                groups.append(toRemove)
            }
        }
        if let failure = failure { throw failure }
        guard !groups.isEmpty else { return Output(text: text, matchCount: 0, firstRemoval: nil) }
        let output = NSMutableString(capacity: source.length)
        var position = 0
        for range in groups {
            if position < range.location {
                output.append(source.substring(with: NSRange(location: position, length: range.location - position)))
            }
            position = NSMaxRange(range)
        }
        if position < source.length { output.append(source.substring(from: position)) }
        return Output(text: output as String, matchCount: count, firstRemoval: groups.first)
    }
}

#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers

/// Each window edits a snapshot. The caller does not supply a writable
/// source URL. Only an explicit Save As panel can write a text document.
@MainActor
enum ReaderTextTools {
    private static var sessions: [UUID: ReaderTextSession] = [:]

    static func show(title: String, text: String) {
        let key = UUID()
        let session = ReaderTextSession(title: title, text: text)
        session.onClose = { sessions.removeValue(forKey: key) }
        sessions[key] = session
        NSApp.activate(ignoringOtherApps: true)
        session.showWindow(nil)
        session.window?.makeKeyAndOrderFront(nil)
    }
}

private struct LocalTextRule: Codable {
    let name: String
    let pattern: String
    let regex: Bool
    let lines: Bool
}

/// The accessory app need not install a global Edit menu in order for a
/// user to copy, paste or undo inside the working copy.
private final class WorkspaceTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        if modifiers == [.command] {
            switch key {
            case "a": selectAll(nil); return true
            case "x": cut(nil); return true
            case "c": copy(nil); return true
            case "v": pasteAsPlainText(nil); return true
            case "z": undoManager?.undo(); return true
            default: break
            }
        } else if modifiers == [.command, .shift], key == "z" {
            undoManager?.redo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ReaderTextSession: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    private let editor = WorkspaceTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 280))
    private let mode = NSPopUpButton(frame: .zero, pullsDown: false)
    private let savedRules = NSPopUpButton(frame: .zero, pullsDown: false)
    private let pattern = NSTextField(string: "")
    private let wholeLines = NSButton(checkboxWithTitle: "删除整行", target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    private let presetKey = "PageGap.textWorkbench.localFilters.v1"
    private let bookTitle: String
    private var savedText: String
    private var rules: [LocalTextRule] = []
    private var busy = false
    private var allowClose = false
    private var closingSheet = false
    private var revision: UInt64 = 0
    var onClose: (() -> Void)?

    init(title: String, text: String) {
        bookTitle = title
        savedText = text
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 570),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = title.isEmpty ? "文本工作台" : "文本工作台 · " + title
        window.minSize = NSSize(width: 640, height: 395)
        window.center()
        setup(text)
        window.initialFirstResponder = editor
    }

    required init?(coder: NSCoder) { fatalError("Unsupported") }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func row(_ items: [NSView]) -> NSStackView {
        let stack = NSStackView(views: items)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func setup(_ text: String) {
        guard let content = window?.contentView else { return }
        let ruleRow = row([
            NSTextField(labelWithString: "过滤规则"), savedRules,
            button("存为规则…", #selector(saveRule)), button("删除规则…", #selector(deleteRule))
        ])
        savedRules.target = self
        savedRules.action = #selector(loadRule)
        savedRules.widthAnchor.constraint(equalToConstant: 160).isActive = true
        refreshRules(selecting: nil)
        mode.addItems(withTitles: ["关键词", "正则"])
        mode.toolTip = "关键词按字面匹配，区分大小写。正则使用 ICU 语法。"
        pattern.placeholderString = "输入要删除的关键词或表达式"
        pattern.toolTip = "例如关键词“广告”或正则“第[0-9]+章”；默认只移除匹配文字。零长度匹配会跳过。"
        pattern.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pattern.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        wholeLines.toolTip = "移除含匹配文字的整行（包括这一行的换行符）。"
        let filterRow = row([mode, pattern, wholeLines, button("预览", #selector(previewRule)), button("应用", #selector(applyRule))])
        let info = NSTextField(labelWithString: "这里是全书的可编辑副本。改动不会写回阅读窗口或原文件。")
        info.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.findBarPosition = .aboveContent
        editor.isEditable = true
        editor.isSelectable = true
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.autoresizingMask = [.width]
        editor.textContainerInset = NSSize(width: 9, height: 8)
        editor.font = .systemFont(ofSize: 15)
        editor.string = text
        editor.delegate = self
        scroll.documentView = editor

        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.lineBreakMode = .byTruncatingTail
        note.setContentHuggingPriority(.defaultLow, for: .horizontal)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status("纯文本 · UTF-8 导出")
        let find = button("查找", #selector(findText))
        find.keyEquivalent = "f"
        find.keyEquivalentModifierMask = .command
        let save = button("另存为 TXT…", #selector(exportText))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        let lastRow = row([note, find, save])

        [ruleRow, filterRow, info, scroll, lastRow].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview($0)
        }
        let left = content.leadingAnchor, right = content.trailingAnchor
        NSLayoutConstraint.activate([
            ruleRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 13),
            ruleRow.leadingAnchor.constraint(equalTo: left, constant: 14),
            ruleRow.trailingAnchor.constraint(lessThanOrEqualTo: right, constant: -14),
            filterRow.topAnchor.constraint(equalTo: ruleRow.bottomAnchor, constant: 7),
            filterRow.leadingAnchor.constraint(equalTo: left, constant: 14),
            filterRow.trailingAnchor.constraint(equalTo: right, constant: -14),
            info.topAnchor.constraint(equalTo: filterRow.bottomAnchor, constant: 7),
            info.leadingAnchor.constraint(equalTo: left, constant: 15),
            info.trailingAnchor.constraint(lessThanOrEqualTo: right, constant: -14),
            scroll.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 7),
            scroll.leadingAnchor.constraint(equalTo: left, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: right, constant: -14),
            lastRow.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            lastRow.leadingAnchor.constraint(equalTo: left, constant: 14),
            lastRow.trailingAnchor.constraint(equalTo: right, constant: -14),
            lastRow.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
    }

    private func status(_ message: String) {
        note.stringValue = message
        note.toolTip = message
    }

    private func readRules() -> [LocalTextRule] {
        guard let data = UserDefaults.standard.data(forKey: presetKey),
              let saved = try? JSONDecoder().decode([LocalTextRule].self, from: data) else { return [] }
        return saved
    }

    private func persist(_ items: [LocalTextRule]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: presetKey)
    }

    private func refreshRules(selecting name: String?) {
        rules = readRules()
        savedRules.removeAllItems()
        savedRules.addItem(withTitle: "已存规则…")
        for rule in rules { savedRules.addItem(withTitle: rule.name) }
        if let name = name, let i = rules.firstIndex(where: { $0.name == name }) {
            savedRules.selectItem(at: i + 1)
        } else {
            savedRules.selectItem(at: 0)
        }
    }

    @objc private func loadRule() {
        let index = savedRules.indexOfSelectedItem - 1
        guard rules.indices.contains(index) else { return }
        let rule = rules[index]
        pattern.stringValue = rule.pattern
        mode.selectItem(at: rule.regex ? 1 : 0)
        wholeLines.state = rule.lines ? .on : .off
        status("已载入「\(rule.name)」，点“预览”或“应用”才会执行。")
    }

    @objc private func saveRule() {
        guard let w = window, w.attachedSheet == nil else { return }
        let p = pattern.stringValue, regex = mode.indexOfSelectedItem == 1, lines = wholeLines.state == .on
        do { try ReaderTextFilter.validate(p, regularExpression: regex) }
        catch { status(error.localizedDescription); return }
        let alert = NSAlert()
        alert.messageText = "保存当前过滤规则"
        alert.informativeText = "给规则起一个名称（最多 40 个字符）。只保存规则，不保存正文。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 24))
        field.placeholderString = "例如：清除章节广告"
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: w) { [weak self] answer in
            guard let self = self, answer == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...40).contains(name.count) else { self.status("规则名称需要 1 到 40 个字符。"); return }
            var items = self.readRules()
            guard !items.contains(where: { $0.name == name }) else { self.status("这个名称已存在。请换个名字，或先删除旧规则。"); return }
            guard items.count < 100 else { self.status("最多可保存 100 条规则。请先删除不再使用的规则。"); return }
            items.append(LocalTextRule(name: name, pattern: p, regex: regex, lines: lines))
            self.persist(items)
            self.refreshRules(selecting: name)
            self.status("已保存「\(name)」。")
        }
    }

    @objc private func deleteRule() {
        let index = savedRules.indexOfSelectedItem - 1
        guard rules.indices.contains(index) else { status("请先选择要删除的已存规则。"); return }
        guard let w = window, w.attachedSheet == nil else { return }
        let name = rules[index].name
        let alert = NSAlert()
        alert.messageText = "删除规则「\(name)」？"
        alert.informativeText = "正文不会改变。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        alert.beginSheetModal(for: w) { [weak self] answer in
            guard let self = self, answer == .alertSecondButtonReturn else { return }
            self.persist(self.readRules().filter { $0.name != name })
            self.refreshRules(selecting: nil)
            self.status("已删除规则「\(name)」。")
        }
    }

    @objc private func previewRule() { runRule(apply: false) }
    @objc private func applyRule() { runRule(apply: true) }

    private func runRule(apply: Bool) {
        guard !busy else { status("已有规则在计算中。"); return }
        let old = editor.string
        let inputRevision = revision
        let p = pattern.stringValue, regex = mode.indexOfSelectedItem == 1, lines = wholeLines.state == .on
        // Read all controls on the main thread; expensive filtering runs away
        // from AppKit. Never mutate a document edited while the worker ran.
        do { try ReaderTextFilter.validate(p, regularExpression: regex) }
        catch { status(error.localizedDescription); return }
        busy = true
        status("正在检查匹配…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ReaderTextFilter.transform(old, pattern: p, regularExpression: regex, wholeLines: lines) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.busy = false
                guard self.revision == inputRevision, self.pattern.stringValue == p,
                      (self.mode.indexOfSelectedItem == 1) == regex,
                      (self.wholeLines.state == .on) == lines else {
                    self.status("文本或规则已经改变。未应用旧结果，请重新运行。")
                    return
                }
                switch result {
                case .failure(let error): self.status(error.localizedDescription)
                case .success(let output):
                    guard output.matchCount != 0 else { self.status("没有匹配文字；文本未改变。"); return }
                    if apply {
                        let n = (self.editor.string as NSString).length
                        let selection = self.editor.selectedRange()
                        self.editor.insertText(output.text, replacementRange: NSRange(location: 0, length: n))
                        self.editor.setSelectedRange(NSRange(location: min(selection.location, (output.text as NSString).length), length: 0))
                        self.status("已过滤 \(output.matchCount) 处匹配。⌘Z 可撤销。")
                    } else {
                        if let mark = output.firstRemoval {
                            self.window?.makeFirstResponder(self.editor)
                            self.editor.setSelectedRange(mark)
                            self.editor.scrollRangeToVisible(NSRange(location: mark.location, length: 0))
                        }
                        self.status("预览：首处已选中，共\(output.matchCount) 处匹配；将删去 \(old.utf16.count - output.text.utf16.count) 个 UTF-16 单元。尚未修改。")
                    }
                }
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        revision &+= 1
        window?.isDocumentEdited = true
    }

    @objc private func findText() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        window?.makeFirstResponder(editor)
        editor.performTextFinderAction(item)
    }

    @objc private func exportText() { saveCopy { _ in } }

    private func saveCopy(_ completion: @escaping (Bool) -> Void) {
        guard let w = window, w.attachedSheet == nil else { completion(false); return }
        let panel = NSSavePanel()
        panel.title = "导出文本副本"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        let rawName = (bookTitle as NSString).lastPathComponent
        let base = (rawName as NSString).deletingPathExtension.replacingOccurrences(of: ":", with: " ")
        let stem = String(base.prefix(90)).trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = (stem.isEmpty ? "笔记" : stem) + " - 副本.txt"
        panel.beginSheetModal(for: w) { [weak self] reply in
            guard let self = self, reply == .OK, let url = panel.url else { completion(false); return }
            let snapshot = self.editor.string
            do {
                try snapshot.write(to: url, atomically: true, encoding: .utf8)
                self.savedText = snapshot
                self.window?.isDocumentEdited = false
                self.status("已导出：\(url.lastPathComponent)")
                completion(true)
            } catch {
                self.status("未能保存：\(error.localizedDescription)")
                completion(false)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose || editor.string == savedText { return true }
        guard !closingSheet, sender.attachedSheet == nil else { return false }
        closingSheet = true
        let alert = NSAlert()
        alert.messageText = "要保存这份文本副本吗？"
        alert.informativeText = "关闭后，未导出的修改将丢失。"
        alert.addButton(withTitle: "另存为…")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存")
        alert.beginSheetModal(for: sender) { [weak self] answer in
            guard let self = self else { return }
            self.closingSheet = false
            if answer == .alertFirstButtonReturn {
                // AppKit must detach the confirmation sheet before showing Save As.
                DispatchQueue.main.async {
                    self.saveCopy { saved in
                        if saved { self.allowClose = true; self.window?.performClose(nil) }
                    }
                }
            } else if answer == .alertThirdButtonReturn {
                self.allowClose = true
                self.window?.performClose(nil)
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }
}
#endif
