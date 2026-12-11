import AppKit

private final class ShortcutEditorWindow: NSWindow {
    var readNextKey: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        // Only this foreground window can feed recording. Other apps' events never arrive here.
        if event.type == .keyDown, readNextKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class ShortcutSettingsController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private weak var registrar: HotKeys?
    private let window: ShortcutEditorWindow
    private let table = NSTableView()
    private let selector = NSSegmentedControl(labels: ["窗口按键", "全局快捷键"], trackingMode: .selectOne, target: nil, action: nil)
    private let keyMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let control = NSButton(checkboxWithTitle: "⌃ Control", target: nil, action: nil)
    private let option = NSButton(checkboxWithTitle: "⌥ Option", target: nil, action: nil)
    private let shift = NSButton(checkboxWithTitle: "⇧ Shift", target: nil, action: nil)
    private let command = NSButton(checkboxWithTitle: "⌘ Command", target: nil, action: nil)
    private let editing = NSTextField(labelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let record = NSButton(title: "录入组合…", target: nil, action: nil)
    private var recording = false
    private var actions: [ReaderKey] { ReaderKey.allCases }
    private var selected: ReaderKey? { actions.indices.contains(table.selectedRow) ? actions[table.selectedRow] : nil }
    private var scope: ShortcutScope { selector.selectedSegment == 1 ? .global : .local }
    private var boxes: [(NSButton, UInt32)] { [(control, ShortcutChord.control), (option, ShortcutChord.option),
                                              (shift, ShortcutChord.shift), (command, ShortcutChord.command)] }

    init(registrar: HotKeys) {
        self.registrar = registrar
        window = ShortcutEditorWindow(contentRect: NSRect(x: 0, y: 0, width: 716, height: 632),
                                      styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                      backing: .buffered, defer: false)
        super.init()
        window.title = "页隙 · 快捷键设置"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 654, height: 525)
        window.delegate = self
        configure()
        window.readNextKey = { [weak self] event in
            guard let me = self, me.recording else { return false }
            if event.isARepeat { return true }
            let chord = ShortcutChord(event: event)
            if chord.code == 53 && chord.flags == 0 {  // Escape cancels recording.
                me.cancelRecording()
                me.message("已取消录入，设置没有改变。")
                return true
            }
            me.capture(chord)
            return true
        }
        registrar.consumeRecorded = { [weak self] chord in
            guard let me = self, me.recording, me.window.isKeyWindow else { return false }
            me.capture(chord)
            return true
        }
        window.center()
    }

    private func configure() {
        guard let content = window.contentView else { return }
        let title = NSTextField(labelWithString: "快捷键")
        title.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
        let explanation = NSTextField(wrappingLabelWithString: "窗口按键只在阅读窗口获得焦点时生效。全局快捷键在 Word 等其他 App 中也生效。")
        explanation.textColor = .secondaryLabelColor
        table.delegate = self; table.dataSource = self
        table.allowsEmptySelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (identifier, title, width) in [("action", "操作", 190.0), ("local", "窗口按键", 214.0), ("global", "全局快捷键", 208.0)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            col.title = title; col.width = CGFloat(width); col.minWidth = 110
            table.addTableColumn(col)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .bezelBorder
        scroll.documentView = table
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        editing.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        selector.selectedSegment = 0
        selector.target = self; selector.action = #selector(selectionChanged)
        selector.setAccessibilityLabel("快捷键生效范围")
        let scopeRow = line([selector, editing], spacing: 14)

        keyMenu.addItem(withTitle: "请选择主键"); keyMenu.lastItem?.tag = -1
        for key in ShortcutChord.keys {
            keyMenu.addItem(withTitle: key.name); keyMenu.lastItem?.tag = Int(key.code)
        }
        keyMenu.target = self; keyMenu.action = #selector(draftChanged)
        keyMenu.setAccessibilityLabel("主键，美式键盘物理位置")
        for (box, _) in boxes { box.target = self; box.action = #selector(draftChanged) }
        let input = line([keyMenu, control, option, shift, command], spacing: 12)
        record.target = self; record.action = #selector(toggleRecording)
        let apply = NSButton(title: "应用", target: self, action: #selector(applyClicked))
        let clear = NSButton(title: "清除此项", target: self, action: #selector(clearClicked))
        let reset = NSButton(title: "全部恢复默认…", target: self, action: #selector(resetClicked))
        let buttons = line([record, apply, clear, reset], spacing: 10)
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        notice.maximumNumberOfLines = 2

        let stack = NSStackView(views: [title, explanation, scroll, scopeRow, input, buttons, notice])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 11
        stack.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -15),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            explanation.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 165),
            notice.widthAnchor.constraint(equalTo: stack.widthAnchor),
            notice.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
        ])
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        syncEditor()
    }

    private func line(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .horizontal; s.alignment = .centerY; s.spacing = spacing
        return s
    }
    func present() {
        cancelRecording(); reload()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { actions.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, actions.indices.contains(row), let manager = registrar else { return nil }
        let id = col.identifier
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView { cell = reused }
        else {
            cell = NSTableCellView(); cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail; cell.addSubview(label); cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
                label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -3),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        let action = actions[row], label = cell.textField
        if id.rawValue == "action" {
            label?.stringValue = action.title; label?.textColor = .labelColor
        } else {
            let area: ShortcutScope = id.rawValue == "global" ? .global : .local
            let v = manager.profile[area][action]
            let failed = area == .global && v != nil && !manager.active.contains(action)
            label?.stringValue = v.map { $0.label + (failed ? "（未注册）" : "") } ?? "未设置"
            label?.textColor = failed ? .systemOrange : (v == nil ? .tertiaryLabelColor : .labelColor)
        }
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { syncEditor() }
    @objc private func selectionChanged() { syncEditor() }
    @objc private func draftChanged() {
        cancelRecording(); message("点击「应用」保存当前组合。")
    }
    private func setDraft(_ v: ShortcutChord?) {
        keyMenu.selectItem(withTag: v.map { Int($0.code) } ?? -1)
        for (box, bit) in boxes { box.state = ((v?.flags ?? 0) & bit) != 0 ? .on : .off }
    }
    private func syncEditor() {
        cancelRecording()
        guard let action = selected, let manager = registrar else { return }
        editing.stringValue = "当前操作：" + action.title
        setDraft(manager.profile[scope][action])
        let globalHint = "全局组合请带 ⌃、⌥ 或 ⌘，或选择 F 功能键；已被系统占用的组合可能无法注册。"
        message(scope == .global ? globalHint : "可直接录入，也可选择美式物理键位和修饰键，再点「应用」。穿透模式下请使用全局快捷键。")
    }
    private func message(_ text: String, error: Bool = false) {
        notice.textColor = error ? .systemRed : .secondaryLabelColor
        notice.stringValue = text
    }
    @objc private func toggleRecording() {
        if recording { cancelRecording(); message("已取消录入。"); return }
        recording = true; record.title = "取消录入"
        message("请在此窗口按一次想用的组合，Esc 取消。系统若抢先响应，可改用上方的主键和勾选框。")
    }
    private func capture(_ chord: ShortcutChord) {
        cancelRecording()
        guard chord.allowed(in: scope) else {
            message(scope == .global ? "普通全局快捷键至少需要 ⌃、⌥ 或 ⌘；请换一个组合。" : "这个键暂不支持。", error: true)
            return
        }
        setDraft(chord)
        message("录入了 \(chord.label)。点击「应用」后生效。")
    }
    private func cancelRecording() { recording = false; record.title = "录入组合…" }
    private func reload() {
        let row = max(0, table.selectedRow)
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: min(row, actions.count - 1)), byExtendingSelection: false)
        syncEditor()
    }
    @objc private func applyClicked() {
        cancelRecording()
        guard let manager = registrar, let action = selected else { return }
        let code = keyMenu.selectedTag()
        guard code >= 0 else { message("请先选择或录入主键；要停用请选择「清除此项」。", error: true); return }
        let flags: UInt32 = boxes.reduce(0) { $0 | ($1.0.state == .on ? $1.1 : 0) }
        let chord = ShortcutChord(UInt32(code), flags)
        if let error = manager.assign(chord, to: action, in: scope) { message(error, error: true) }
        else { reload(); message("已保存「\(action.title)」：\(chord.label)。") }
    }
    @objc private func clearClicked() {
        cancelRecording()
        guard let manager = registrar, let action = selected else { return }
        if let error = manager.assign(nil, to: action, in: scope) { message(error, error: true) }
        else { reload(); message("已清除「\(action.title)」的\(scope == .local ? "窗口按键" : "全局快捷键")，仍可从菜单操作。") }
    }
    @objc private func resetClicked() {
        cancelRecording()
        let alert = NSAlert()
        alert.messageText = "恢复全部默认快捷键？"
        alert.informativeText = "窗口按键和全局快捷键都会恢复。其他阅读设置不会改变。"
        alert.addButton(withTitle: "恢复默认"); alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let me = self, let manager = me.registrar, result == .alertFirstButtonReturn else { return }
            if let error = manager.restoreDefaults() { me.message(error, error: true) }
            else { me.reload(); me.message("窗口按键和全局快捷键已恢复默认。") }
        }
    }
    func windowDidResignKey(_ notification: Notification) {
        if recording { cancelRecording(); message("切换了窗口，录入已停止。") }
    }
    func windowWillClose(_ notification: Notification) { cancelRecording() }
}
