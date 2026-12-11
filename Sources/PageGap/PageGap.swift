import AppKit
import UniformTypeIdentifiers
import ImageIO
import ReaderCore

@MainActor
final class PageGap: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let overlay = OverlayPanel()
    let surface = OverlayView()
    private var item: NSStatusItem?
    private var hotKeys: HotKeys?
    private let settings: UserDefaults
    private var book = Book.sample
    private var start = 0
    private var end = 0
    private var pageStack: [Int] = []
    private var moveTimer: Timer?
    private var picker: NSOpenPanel?
    private var pendingRestoreURL: URL?
    private var width: CGFloat = 580
    private var height: CGFloat = 146
    private let automated: Bool
    private var readingAppearance = ReaderAppearance.standard
    private var autoTimer: Timer?
    private var hoverTimer: Timer?
    private var animationTimer: Timer?
    private var interval = 5.0
    private var hoverEnabled = false
    private var hoverRestore = 1
    private var hoverSuppressed = false
    private var pointerArmed = false
    private var manuallyHidden = false
    private var pinned = true
    private var framed = false
    private var passThrough = true
    private var fullScreen = false
    private var wheelBuffer: CGFloat = 0
    private var autoScroll = false
    private var compressBlank = false
    private var chapterOverride: [Chapter]?
    private var chapters: [Chapter] { chapterOverride ?? book.chapters }
    private lazy var navigation = ReaderNavigation(context: { [weak self] in
        self.map { ReaderNavigation.Context(id: $0.book.path ?? "sample", text: $0.book.text, anchor: $0.start, count: $0.book.count, pageEnd: $0.end) }
    }, jump: { [weak self] pos in self?.jump(to: pos) })

    init(automated: Bool) {
        self.automated = automated
        self.settings = automated ? UserDefaults(suiteName: "pagegap.selftest." + UUID().uuidString)! : .standard
        super.init()
    }

    func applicationDidFinishLaunching(_ notice: Notification) {
        settings.register(defaults: ["width": 580, "height": 146, "interval": 5.0,
                                    "pinsReading": true, "passThrough": true, "wrapEnglish": true, "hoverRestore": 1])
        width = CGFloat(settings.double(forKey: "width")).clamped(260, 1700)
        height = CGFloat(settings.double(forKey: "height")).clamped(70, 1100)
        if let data = settings.data(forKey: "readerAppearance"),
           let value = try? JSONDecoder().decode(ReaderAppearance.self, from: data) { readingAppearance = value.sanitized() }
        surface.layoutStyle = readingAppearance
        surface.backgroundOpacity = CGFloat(readingAppearance.backgroundOpacity)
        surface.fontSize = CGFloat(readingAppearance.fontSize)
        surface.dark = settings.bool(forKey: "dark")
        surface.textOpacity = CGFloat(readingAppearance.textOpacity).clamped(0.05,1)
        surface.paragraphGap = CGFloat(settings.double(forKey: "paragraphGap")).clamped(0,30)
        surface.indent = CGFloat(settings.double(forKey: "indent")).clamped(0,60)
        surface.englishWrap = settings.bool(forKey: "wrapEnglish")
        interval = max(0.5, min(settings.double(forKey: "interval"), 120))
        pinned = settings.bool(forKey: "pinsReading")
        passThrough = settings.bool(forKey: "passThrough")
        framed = settings.bool(forKey: "framed")
        if framed { overlay.styleMask = [.titled, .resizable, .closable, .nonactivatingPanel] }
        surface.centerText = settings.bool(forKey: "centerText")
        surface.inkShadow = settings.bool(forKey: "inkShadow")
        manuallyHidden = settings.bool(forKey: "hidden")
        autoScroll = settings.bool(forKey: "autoScroll")
        hoverEnabled = settings.bool(forKey: "hoverEnabled")
        hoverRestore = settings.integer(forKey: "hoverRestore")
        compressBlank = settings.bool(forKey: "compressBlank")
        surface.compressBlank = compressBlank
        surface.backgroundMode = settings.integer(forKey: "imageFill")
        if let path = settings.string(forKey: "imageFile") { surface.backgroundImage = loadBackdrop(URL(fileURLWithPath: path)) }
        overlay.contentView = surface
        overlay.delegate = self
        surface.finishMove = { [weak self] in self?.stopMove() }
        surface.clickSide = { [weak self] forward in
            if forward { self?.pageForward() } else { self?.pageBack() }
        }
        surface.wheel = { [weak self] in self?.wheel($0) }
        surface.hideChord = { [weak self] in self?.toggle() }
        surface.localKey = { [weak self] in self?.localKey($0) ?? false }
        surface.importDrop = { [weak self] in self?.open($0, reportFailure: true) ?? false }
        restoreFrame()
        configureWindow()
        if let url = pendingRestoreURL ?? settings.string(forKey: "path").map({ URL(fileURLWithPath: $0) }) {
            _ = open(url, reportFailure: false)
        }
        updateChapters()
        render()
        if !automated {
            if !manuallyHidden { show() }
            ensureHoverTimer()
            hotKeys = HotKeys { [weak self] in self?.handle($0) }
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status.button?.image = NSImage(systemSymbolName: "book.closed", accessibilityDescription: "页隙小说阅读器")
            status.button?.toolTip = "页隙 · 摸鱼小说阅读器"
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            status.menu = menu
            item = status
            NotificationCenter.default.addObserver(self, selector: #selector(repositionAfterScreenChange),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if surface.window == nil { pendingRestoreURL = url; return true }
        return open(url, reportFailure: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveProgress()
    }

    private func currentScreen(for point: NSPoint?) -> NSScreen? {
        point.flatMap { p in NSScreen.screens.first(where: { $0.frame.contains(p) }) }
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func restoreFrame(_ reset: Bool = false) {
        var p: NSPoint?
        if !reset, settings.object(forKey: "left") != nil {
            p = NSPoint(x: settings.double(forKey: "left"), y: settings.double(forKey: "bottom"))
        }
        let area = currentScreen(for: p)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = min(width, max(150, area.width - 16))
        let h = min(max(height, CGFloat(readingAppearance.fontSize * 1.5 + readingAppearance.verticalPadding * 2 + 8)), max(65, area.height - 18))
        let origin = p ?? NSPoint(x: area.midX - w / 2, y: area.minY + 46)
        let pane = NSRect(x: origin.x.clamped(area.minX + 6, area.maxX - w - 6),
                           y: origin.y.clamped(area.minY + 6, area.maxY - h - 6),
                           width: w, height: h)
        let frame = fullScreen ? (currentScreen(for: p)?.frame ?? area) : pane
        overlay.setFrame(frame, display: true)
    }

    @objc private func repositionAfterScreenChange() {
        restoreFrame()
        render()
    }

    private func render() {
        start = min(max(start, 0), max(0, book.count - 1))
        end = surface.end(in: book, from: start)
        surface.body = String(book.slice(start, end))
        let chapter = chapters.last(where: { $0.offset <= start })?.title
        overlay.title = "页隙 - " + book.name + (chapter.map { " - " + $0 } ?? "")
        item?.button?.toolTip = "页隙 · " + book.name + " · " + progress
    }

    private var progress: String { String(format: "%.2f%%", 100 * Double(end) / Double(max(1, book.count))) }

    private func saveProgress() {
        guard let path = book.path else { return }
        var positions = settings.dictionary(forKey: "positions") as? [String: Int] ?? [:]
        var recent = settings.stringArray(forKey: "recent") ?? []
        recent.removeAll { $0 == path }
        recent.append(path)
        if recent.count > 50 {
            for old in recent.prefix(recent.count - 50) { positions.removeValue(forKey: old) }
            recent = Array(recent.suffix(50))
        }
        positions[path] = start
        settings.set(positions, forKey: "positions")
        settings.set(recent, forKey: "recent")
    }

    private func open(_ url: URL, reportFailure: Bool) -> Bool {
        do {
            let next = try Book.load(url)
            saveProgress()
            book = next
            updateChapters()
            settings.set(url.path, forKey: "path")
            let positions = settings.dictionary(forKey: "positions") as? [String: Int] ?? [:]
            start = positions[url.path] ?? 0
            pageStack.removeAll()
            render()
            if reportFailure { show() }
            return true
        } catch {
            if reportFailure {
                let alert = NSAlert()
                alert.messageText = "没能打开这本书"
                alert.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
            return false
        }
    }

    private func show() {
        manuallyHidden = false
        hoverSuppressed = false
        pointerArmed = overlay.frame.contains(NSEvent.mouseLocation)
        overlay.orderFrontRegardless()
        settings.set(false, forKey: "hidden")
    }

    private func focusReader() {
        show()
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(surface)
    }

    @objc private func toggle() {
        if overlay.isVisible && !manuallyHidden {
            stopMove()
            navigation.dismiss()
            manuallyHidden = true
            hoverSuppressed = false
            pointerArmed = false
            overlay.orderOut(nil)
            settings.set(true, forKey: "hidden")
            stopAuto()
        } else {
            show()
        }
    }

    private func configureWindow() {
        overlay.level = (pinned || fullScreen) ? .floating : .normal
        overlay.acceptsKeyReading = framed || fullScreen || !passThrough
        overlay.ignoresMouseEvents = !surface.moving && passThrough && !framed && !fullScreen
        surface.readingFrame = framed || fullScreen
    }

    @objc private func togglePin() {
        pinned.toggle()
        settings.set(pinned, forKey: "pinsReading")
        configureWindow()
        if !manuallyHidden && !hoverSuppressed { overlay.orderFrontRegardless() }
    }

    @objc private func toggleFrame() {
        if fullScreen { toggleFullScreen() }
        framed.toggle()
        settings.set(framed, forKey: "framed")
        overlay.styleMask = framed ? [.titled, .resizable, .closable, .nonactivatingPanel]
                                   : [.borderless, .nonactivatingPanel]
        restoreFrame()
        configureWindow()
        render()
        if framed { focusReader() } else { show() }
    }

    @objc private func toggleFullScreen() {
        fullScreen.toggle()
        if fullScreen { overlay.styleMask = [.borderless, .nonactivatingPanel] }
        else if framed { overlay.styleMask = [.titled, .resizable, .closable, .nonactivatingPanel] }
        restoreFrame()
        configureWindow()
        render()
        if fullScreen || framed { focusReader() } else { show() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if overlay.isVisible { toggle() }
        return false
    }

    func windowDidResize(_ notification: Notification) {
        guard !fullScreen, framed, overlay.inLiveResize else { return }
        width = overlay.frame.width
        height = overlay.frame.height
        settings.set(Double(width), forKey: "width")
        settings.set(Double(height), forKey: "height")
        pageStack.removeAll()
        render()
    }

    @objc private func toggleMouse() {
        if framed || fullScreen { return }
        passThrough.toggle()
        settings.set(passThrough, forKey: "passThrough")
        configureWindow()
        if !passThrough { focusReader() }
    }

    @objc private func toggleHover() {
        hoverEnabled.toggle()
        settings.set(hoverEnabled, forKey: "hoverEnabled")
        if hoverSuppressed && !hoverEnabled && !manuallyHidden { show() }
        ensureHoverTimer()
    }

    private func ensureHoverTimer() {
        hoverTimer?.invalidate()
        pointerArmed = overlay.frame.contains(NSEvent.mouseLocation)
        if hoverEnabled {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { self?.checkPointer() }
            }
        } else {
            hoverTimer = nil
        }
    }

    private func checkPointer() {
        guard hoverEnabled, !manuallyHidden, !fullScreen, !surface.moving else { return }
        let inside = overlay.frame.contains(NSEvent.mouseLocation)
        if inside {
            pointerArmed = true
            if hoverSuppressed && (hoverRestore == 1 ||
                    (hoverRestore == 2 && NSEvent.modifierFlags.contains(.control))) {
                hoverSuppressed = false
                overlay.orderFrontRegardless()
            }
        } else if pointerArmed && !hoverSuppressed && overlay.isVisible {
            hoverSuppressed = true
            overlay.orderOut(nil)
            stopAuto()
        }
    }

    @objc private func hoverPolicy(_ item: NSMenuItem) {
        hoverRestore = item.tag
        settings.set(hoverRestore, forKey: "hoverRestore")
    }

    private func stopAuto() { autoTimer?.invalidate(); autoTimer = nil }

    @objc private func toggleAuto() {
        if autoTimer != nil { stopAuto(); return }
        autoTimer = Timer.scheduledTimer(withTimeInterval: autoScroll ? interval / 7 : interval,
                                        repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.automaticTurn() }
        }
    }

    private func automaticTurn() {
        guard overlay.isVisible else { return }
        guard end < book.count else { autoTimer?.invalidate(); autoTimer = nil; return }
        if autoScroll { stepLine(true) } else { pageForward() }
    }

    @objc private func autoStyle(_ item: NSMenuItem) {
        autoScroll = item.tag == 1
        settings.set(autoScroll, forKey: "autoScroll")
        if autoTimer != nil { toggleAuto(); toggleAuto() }
    }

    @objc private func autoInterval(_ item: NSMenuItem) {
        interval = Double(item.tag)
        settings.set(interval, forKey: "interval")
        if autoTimer != nil { toggleAuto(); toggleAuto() }
    }

    private func wheel(_ event: NSEvent) {
        let forward = event.scrollingDeltaY < 0
        if event.modifierFlags.contains(.control) {
            setBackground(event.modifierFlags.contains(.shift) ? (forward ? 0 : 1)
                          : readingAppearance.backgroundOpacity + (forward ? -0.04 : 0.04))
        } else if event.modifierFlags.contains(.option) {
            let n = event.modifierFlags.contains(.shift) ? (forward ? 0.09 : 1)
                    : (Double(surface.textOpacity) + (forward ? -0.04 : 0.04))
            setTextOpacity(n)
        } else {
            wheelBuffer += event.scrollingDeltaY
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 14 : 0.75
            if abs(wheelBuffer) >= threshold {
                stepLine(wheelBuffer < 0)
                wheelBuffer = 0
            }
        }
    }

    private func stepLine(_ forward: Bool) {
        guard overlay.isVisible else { return }
        if forward {
            guard end < book.count else { return }
            pageStack.append(start)
            start = surface.end(in: book, from: start, height: surface.lineHeight)
        } else {
            guard start > 0 else { return }
            start = surface.previous(in: book, before: start, height: surface.lineHeight)
            pageStack.removeAll()
        }
        render()
        saveProgress()
        animationTimer?.invalidate()
        surface.slideOffset = forward ? min(18, surface.lineHeight) : -min(18, surface.lineHeight)
        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.018, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.easeVisualScroll() }
        }
    }

    private func easeVisualScroll() {
        surface.slideOffset *= 0.46
        if abs(surface.slideOffset) < 0.9 {
            surface.slideOffset = 0
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    private func localKey(_ event: NSEvent) -> Bool {
        if let action = hotKeys?.action(for: event) { handle(action); return true }
        if event.keyCode == 53, event.modifierFlags.intersection([.command,.shift,.control,.option]).isEmpty {
            if fullScreen { toggleFullScreen() } else { toggle() }
            return true
        }
        return false
    }

    @objc private func pageForward() {
        guard overlay.isVisible, end < book.count else { return }
        pageStack.append(start)
        start = end
        render()
        saveProgress()
    }

    @objc private func pageBack() {
        guard overlay.isVisible, start > 0 else { return }
        start = pageStack.popLast() ?? surface.previous(in: book, before: start)
        render()
        saveProgress()
    }

    @objc private func openText() {
        if let picker = picker { picker.makeKeyAndOrderFront(nil); return }
        let pick = NSOpenPanel()
        pick.canChooseDirectories = false
        pick.canChooseFiles = true
        pick.allowsMultipleSelection = false
        pick.allowedContentTypes = [.plainText] + ["epub","mobi"].compactMap { UTType(filenameExtension: $0) }
        pick.message = "选择本地 TXT、EPUB 或 MOBI。页隙不会读 Word 文档或上传内容。"
        picker = pick
        NSApp.activate(ignoringOtherApps: true)
        pick.begin { [weak self] response in
            guard let self = self else { return }
            self.picker = nil
            if response == .OK, let url = pick.url { _ = self.open(url, reportFailure: true) }
        }
    }

    @objc private func resetPosition() {
        settings.removeObject(forKey: "left")
        settings.removeObject(forKey: "bottom")
        restoreFrame(true)
        render()
        show()
    }

    @objc private func goToStart() {
        start = 0
        pageStack.removeAll()
        render()
        saveProgress()
        show()
    }

    private var bookmarkKey: String { book.path ?? "sample" }

    private var bookmarks: [Int] {
        (settings.dictionary(forKey: "bookmarks")?[bookmarkKey] as? [Int] ?? [])
            .filter { $0 >= 0 && $0 < book.count }
            .sorted()
    }

    @objc private func toggleBookmark() {
        var all = settings.dictionary(forKey: "bookmarks") ?? [:]
        var selected = bookmarks
        if selected.contains(start) {
            selected.removeAll { $0 == start }
        } else {
            if selected.count >= 200 { return }
            selected.append(start)
        }
        all[bookmarkKey] = selected
        settings.set(all, forKey: "bookmarks")
    }

    @objc private func removeBookmark(_ item: NSMenuItem) {
        var all = settings.dictionary(forKey:"bookmarks") ?? [:]
        all[bookmarkKey] = bookmarks.filter { $0 != item.tag }
        settings.set(all,forKey:"bookmarks")
    }

    @objc private func jumpTo(_ item: NSMenuItem) { jump(to: item.tag) }

    private func jump(to position: Int) {
        start = max(0,min(position,book.count - 1))
        pageStack.removeAll()
        render()
        saveProgress()
        show()
    }

    private func chapterMenu() -> NSMenuItem {
        let entriesFromBook = chapters
        if entriesFromBook.isEmpty { return subgroup("目录", [info("未识别到章节标题"), action("目录规则…", #selector(chapterPattern))]) }
        let current = entriesFromBook.lastIndex { $0.offset <= start }
        let entries = entriesFromBook.enumerated().map { index, chapter in
            action(chapter.title, #selector(jumpTo(_:)), tag: chapter.offset, checked: index == current)
        }
        if entries.count <= 42 { return subgroup("目录", [action("目录规则…", #selector(chapterPattern)), .separator()] + entries) }
        var groups: [NSMenuItem] = [action("目录规则…", #selector(chapterPattern)), .separator()]
        for n in stride(from: 0, to: entries.count, by: 42) {
            let limit = min(entries.count, n + 42)
            let group = subgroup("第 \(n + 1)–\(limit) 条", Array(entries[n..<limit]))
            if let index = current, (n..<limit).contains(index) { group.state = .on }
            groups.append(group)
        }
        return subgroup("目录", groups)
    }

    private func bookmarkMenu() -> NSMenuItem {
        let marks = bookmarks
        var children = [action(marks.contains(start) ? "移除本页书签" : "添加本页书签",
                               #selector(toggleBookmark), enabled: marks.contains(start) || marks.count < 200)]
        children.append(.separator())
        if marks.isEmpty { children.append(info("这本书还没有书签")) }
        var removal: [NSMenuItem] = []
        for pos in marks {
            let snippet = book.slice(pos, min(book.count, pos + 85))
            let words = snippet.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let title = words.isEmpty ? "空白段落" : String(words.prefix(26)) + (words.count > 26 ? "…" : "")
            children.append(action("\(pos * 100 / max(1, book.count))%  \(title)",
                                   #selector(jumpTo(_:)), tag: pos, checked: pos == start))
            removal.append(action(title, #selector(removeBookmark(_:)), tag: pos))
        }
        if !removal.isEmpty { children += [.separator(),subgroup("移除指定书签", removal)] }
        return subgroup("书签", children)
    }

    @objc private func sampleBook() {
        saveProgress()
        book = .sample
        updateChapters()
        settings.removeObject(forKey: "path")
        goToStart()
    }

    @objc private func fontAction(_ menuItem: NSMenuItem) {
        setFont(Double(menuItem.tag))
    }

    @objc private func shadeAction(_ menuItem: NSMenuItem) {
        setBackground(Double(menuItem.tag) / 100)
    }

    @objc private func appearanceAction() {
        AppearanceSettings.show(state: readingAppearance) { [weak self] next in self?.applyAppearance(next) }
    }

    @objc private func keyboardAction() { hotKeys?.showSettings() }
    @objc private func findAction() { navigation.showFind() }
    @objc private func findNextAction() { navigation.findNext() }
    @objc private func findPrevAction() { navigation.findPrevious() }
    @objc private func gotoAction() { navigation.showJump() }
    @objc private func webImport() {
        OnlineReading.present { [weak self] url in _ = self?.open(url, reportFailure: true) }
    }
    @objc private func editAction() { ReaderTextTools.show(title: book.name, text: book.text) }

    @objc private func exportAction() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.plainText]
        save.nameFieldStringValue = book.name + ".txt"
        let text = book.text
        NSApp.activate(ignoringOtherApps: true)
        save.begin { result in
            guard result == .OK, let url = save.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) }
            catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    @objc private func copyPage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(surface.body, forType: .string)
    }

    @objc private func bottomAction() {
        jump(to: surface.previous(in: book, before: book.count))
    }

    @objc private func nextChapterAction() {
        if let c = chapters.first(where: { $0.offset > start }) { jump(to: c.offset) }
    }

    @objc private func prevChapterAction() {
        if let c = chapters.last(where: { $0.offset < start }) { jump(to: c.offset) }
    }

    private func saveAppearance() {
        if let encoded = try? JSONEncoder().encode(readingAppearance) { settings.set(encoded, forKey: "readerAppearance") }
    }

    private func applyAppearance(_ appearance: ReaderAppearance) {
        readingAppearance = appearance.sanitized()
        surface.layoutStyle = readingAppearance
        surface.fontSize = CGFloat(readingAppearance.fontSize)
        surface.textOpacity = CGFloat(readingAppearance.textOpacity)
        surface.backgroundOpacity = CGFloat(readingAppearance.backgroundOpacity)
        surface.dark = false
        settings.set(false, forKey: "dark")
        saveAppearance()
        resizeAndRender()
    }

    private func setFont(_ size: Double) {
        readingAppearance.fontSize = max(9,min(48,size))
        surface.fontSize = CGFloat(readingAppearance.fontSize)
        surface.layoutStyle = readingAppearance
        saveAppearance()
        resizeAndRender()
    }

    private func setBackground(_ opacity: Double) {
        readingAppearance.backgroundOpacity = max(0,min(1,opacity))
        surface.backgroundOpacity = CGFloat(readingAppearance.backgroundOpacity)
        surface.layoutStyle = readingAppearance
        saveAppearance()
    }

    private func setTextOpacity(_ opacity: Double) {
        readingAppearance.textOpacity = max(0.05,min(1,opacity))
        surface.textOpacity = CGFloat(readingAppearance.textOpacity)
        surface.layoutStyle = readingAppearance
        saveAppearance()
    }

    @objc private func inkAction(_ item: NSMenuItem) { setTextOpacity(Double(item.tag)/100) }

    @objc private func paragraphAction(_ item: NSMenuItem) {
        surface.paragraphGap = CGFloat(item.tag)
        settings.set(item.tag, forKey: "paragraphGap")
        resizeAndRender()
    }

    @objc private func indentAction(_ item: NSMenuItem) {
        surface.indent = CGFloat(item.tag)
        settings.set(item.tag, forKey: "indent")
        resizeAndRender()
    }

    @objc private func alignAction() {
        surface.centerText.toggle()
        settings.set(surface.centerText, forKey:"centerText")
        resizeAndRender()
    }

    @objc private func shadowAction() {
        surface.inkShadow.toggle()
        settings.set(surface.inkShadow, forKey:"inkShadow")
    }

    @objc private func wrapAction() {
        surface.englishWrap.toggle()
        settings.set(surface.englishWrap, forKey: "wrapEnglish")
        resizeAndRender()
    }

    @objc private func compressAction() {
        compressBlank.toggle()
        settings.set(compressBlank, forKey: "compressBlank")
        surface.compressBlank = compressBlank
        resizeAndRender()
    }

    private func updateChapters() {
        let rule = settings.string(forKey: "chapterPattern") ?? ""
        guard !rule.isEmpty, let rx = try? NSRegularExpression(pattern: rule) else {
            chapterOverride = nil
            return
        }
        var hits: [Chapter] = []
        var offset = 0
        for line in book.text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let n = line.count
            if (1...100).contains(n) {
                let text = String(line).trimmingCharacters(in: .whitespaces)
                if rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex,in:text)) != nil {
                    hits.append(Chapter(title: text, offset: offset))
                }
            }
            offset += n + 1
        }
        chapterOverride = hits
    }

    @objc private func chapterPattern() {
        let alert = NSAlert()
        alert.messageText = "识别章节的规则"
        alert.informativeText = "输入只匹配章节标题的正则表达式，例如 ^卷[一二三四] 。留空恢复自动识别。"
        let field = NSTextField(string: settings.string(forKey: "chapterPattern") ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 380, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.isEmpty || (input.utf8.count <= 160 && (try? NSRegularExpression(pattern: input)) != nil) else {
            let error = NSAlert()
            error.messageText = "章节表达式无效或太长"
            error.runModal()
            return
        }
        settings.set(input,forKey:"chapterPattern")
        updateChapters()
        render()
    }

    private func loadBackdrop(_ url: URL) -> NSImage? {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? Int.max) <= 16 * 1024 * 1024,
              let file = CGImageSourceCreateWithURL(url as CFURL,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(file,0,[
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    @objc private func selectBackdrop() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        dialog.begin { [weak self] reply in
            guard reply == .OK, let url = dialog.url, let self = self else { return }
            guard let image = self.loadBackdrop(url) else {
                let alert = NSAlert(); alert.messageText = "无法读取这张背景图"; alert.runModal(); return
            }
            self.surface.backgroundImage = image
            self.settings.set(url.path, forKey: "imageFile")
            if self.readingAppearance.backgroundOpacity == 0 { self.setBackground(0.9) }
        }
    }

    @objc private func clearBackdrop() {
        surface.backgroundImage = nil
        settings.removeObject(forKey: "imageFile")
    }

    @objc private func imageFillAction(_ item: NSMenuItem) {
        surface.backgroundMode = item.tag
        settings.set(item.tag, forKey: "imageFill")
    }

    @objc private func sizeAction(_ menuItem: NSMenuItem) {
        switch menuItem.tag {
        case 0: (width, height) = (500, 92)
        case 2: (width, height) = (725, 240)
        default: (width, height) = (580, 146)
        }
        settings.set(Double(width), forKey: "width")
        settings.set(Double(height), forKey: "height")
        resizeAndRender()
    }

    private func resizeAndRender() {
        pageStack.removeAll()
        restoreFrame()
        render()
    }

    @objc private func themeAction() {
        surface.dark.toggle()
        settings.set(surface.dark, forKey: "dark")
    }

    @objc private func startMove() {
        show()
        overlay.ignoresMouseEvents = false
        surface.moving = true
        moveTimer?.invalidate()
        moveTimer = Timer.scheduledTimer(withTimeInterval: 14, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.stopMove() }
        }
    }

    private func stopMove() {
        let old = surface.moving
        surface.moving = false
        moveTimer?.invalidate()
        moveTimer = nil
        configureWindow()
        if old { rememberFrame() }
    }

    func windowDidMove(_ notification: Notification) {
        if !fullScreen && (surface.moving || framed) { rememberFrame() }
    }

    private func rememberFrame() {
        let rect = overlay.frame
        settings.set(Double(rect.minX), forKey: "left")
        settings.set(Double(rect.minY), forKey: "bottom")
    }

    private func handle(_ key: ReaderKey) {
        switch key {
        case .toggle: toggle()
        case .previous: pageBack()
        case .next: pageForward()
        case .open: openText()
        case .pin: togglePin()
        case .border: toggleFrame()
        case .auto: toggleAuto()
        case .find: findAction()
        case .goTo: gotoAction()
        case .bookmark: toggleBookmark()
        case .top: goToStart()
        case .bottom: bottomAction()
        case .nextChapter: nextChapterAction()
        case .previousChapter: prevChapterAction()
        case .mouse: toggleMouse()
        case .copy: editAction()
        case .settings: keyboardAction()
        case .fullScreen: toggleFullScreen()
        case .lineUp: stepLine(false)
        case .lineDown: stepLine(true)
        case .fontLarger: setFont(readingAppearance.fontSize + 1)
        case .fontSmaller: setFont(readingAppearance.fontSize - 1)
        case .hoverHide: toggleHover()
        @unknown default: break
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func action(_ title: String, _ selector: Selector, tag: Int = 0,
                        checked: Bool = false, enabled: Bool = true) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        entry.target = self
        entry.tag = tag
        entry.state = checked ? .on : .off
        entry.isEnabled = enabled
        return entry
    }

    private func info(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    private func subgroup(_ title: String, _ subItems: [NSMenuItem]) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for e in subItems { sub.addItem(e) }
        entry.submenu = sub
        return entry
    }

    private func label(_ title: String, _ key: ReaderKey) -> String {
        if let keyLabel = hotKeys?.displayLabel(for: key), !keyLabel.isEmpty { return title + "  " + keyLabel }
        return title
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title = book.name.count > 40 ? String(book.name.prefix(40)) + "…" : book.name
        menu.addItem(info(title + "　" + progress))
        menu.addItem(.separator())
        menu.addItem(action(label("打开本地小说…", .open), #selector(openText)))
        menu.addItem(action("导入网页章节…", #selector(webImport)))
        let recentItems = (settings.stringArray(forKey: "recent") ?? []).reversed().prefix(18).map { path in
            let file = URL(fileURLWithPath: path)
            let entry = action(file.deletingPathExtension().lastPathComponent, #selector(openRecent(_:)))
            entry.toolTip = path
            entry.representedObject = path
            return entry
        }
        if !recentItems.isEmpty {
            menu.addItem(subgroup("最近阅读", Array(recentItems) + [.separator(), action("清空最近列表", #selector(clearRecent))]))
        }
        menu.addItem(action(label(overlay.isVisible ? "隐藏小说" : "显示小说", .toggle), #selector(toggle)))
        menu.addItem(action(label("上一页", .previous), #selector(pageBack), enabled: overlay.isVisible && start > 0))
        menu.addItem(action(label("下一页", .next), #selector(pageForward), enabled: overlay.isVisible && end < book.count))
        menu.addItem(chapterMenu())
        menu.addItem(bookmarkMenu())
        menu.addItem(subgroup("查找与跳转", [
            action(label("查找文字…", .find), #selector(findAction)),
            action("查找下一处", #selector(findNextAction)),
            action("查找上一处", #selector(findPrevAction)),
            action(label("跳到指定进度…", .goTo), #selector(gotoAction)),
            action(label("上一章", .previousChapter), #selector(prevChapterAction)),
            action(label("下一章", .nextChapter), #selector(nextChapterAction)),
            action(label("回到开头", .top), #selector(goToStart)),
            action(label("跳到末尾", .bottom), #selector(bottomAction))
        ]))
        menu.addItem(subgroup("自动阅读", [
            action(label(autoTimer == nil ? "开始自动阅读" : "停止自动阅读", .auto), #selector(toggleAuto)),
            action("定时翻页", #selector(autoStyle(_:)), tag: 0, checked: !autoScroll),
            action("逐行滚动", #selector(autoStyle(_:)), tag: 1, checked: autoScroll)
        ] + [3, 5, 7, 10, 15, 25, 45].map { sec in
            action("\(sec) 秒", #selector(autoInterval(_:)), tag: sec, checked: sec == Int(interval))
        }))
        menu.addItem(.separator())
        menu.addItem(subgroup("窗口", [
            action(label("窗口置顶", .pin), #selector(togglePin), checked: pinned),
            action(label("无边框模式", .border), #selector(toggleFrame), checked: !framed),
            action(label("全屏阅读", .fullScreen), #selector(toggleFullScreen), checked: fullScreen),
            action(label("鼠标穿透", .mouse), #selector(toggleMouse), checked: passThrough, enabled: !framed && !fullScreen),
            action(label("鼠标移出自动隐藏", .hoverHide), #selector(toggleHover), checked: hoverEnabled),
            subgroup("移回恢复方式", [
                action("不自动恢复", #selector(hoverPolicy(_:)), tag: 0, checked: hoverRestore == 0),
                action("鼠标移回立即恢复", #selector(hoverPolicy(_:)), tag: 1, checked: hoverRestore == 1),
                action("鼠标移回且按 Control", #selector(hoverPolicy(_:)), tag: 2, checked: hoverRestore == 2)
            ]),
            action("拖动悬浮窗位置", #selector(startMove), enabled: !fullScreen),
            action("复位到屏幕下方", #selector(resetPosition)),
            subgroup("阅读区大小", [
                action("小条", #selector(sizeAction(_:)), tag: 0, checked: width == 500),
                action("中等", #selector(sizeAction(_:)), tag: 1, checked: width == 580),
                action("大区", #selector(sizeAction(_:)), tag: 2, checked: width == 725)
            ])
        ]))
        menu.addItem(subgroup("外观与排版", [
            action("字体、颜色、字距、行距、边距…", #selector(appearanceAction)),
            action("深色主题", #selector(themeAction), checked: surface.dark),
            action("正文居中", #selector(alignAction), checked: surface.centerText),
            action("文字阴影", #selector(shadowAction), checked: surface.inkShadow),
            action("英文按单词换行", #selector(wrapAction), checked: surface.englishWrap),
            action("压缩连续空行", #selector(compressAction), checked: compressBlank),
            subgroup("背景图片", [
                action("选择图片…", #selector(selectBackdrop)),
                action("移除图片", #selector(clearBackdrop), enabled: surface.backgroundImage != nil),
                action("铺满", #selector(imageFillAction(_:)), tag: 0, checked: surface.backgroundMode == 0),
                action("平铺", #selector(imageFillAction(_:)), tag: 1, checked: surface.backgroundMode == 1),
                action("镜像平铺", #selector(imageFillAction(_:)), tag: 2, checked: surface.backgroundMode == 2)
            ]),
            subgroup("背景不透明度", [0, 22, 45, 70, 89, 100].map { n in
                action(n == 0 ? "完全透明" : "\(n)%", #selector(shadeAction(_:)), tag: n,
                       checked: Int((surface.backgroundOpacity * 100).rounded()) == n)
            }),
            subgroup("文字不透明度", [20, 45, 70, 100].map { n in
                action("\(n)%", #selector(inkAction(_:)), tag: n, checked: Int((surface.textOpacity * 100).rounded()) == n)
            }),
            subgroup("段间距", [0,4,8,12,20].map { n in
                action("\(n) pt", #selector(paragraphAction(_:)), tag: n, checked: Int(surface.paragraphGap) == n)
            }),
            subgroup("首行缩进", [0,16,24,32,40].map { n in
                action("\(n) pt", #selector(indentAction(_:)), tag: n, checked: Int(surface.indent) == n)
            })
        ]))
        menu.addItem(action("快捷键设置…", #selector(keyboardAction)))
        if hotKeys?.hasUnavailableShortcuts == true { menu.addItem(info("部分全局快捷键被占用；菜单仍可用")) }
        menu.addItem(subgroup("编辑与导出", [
            action(label("打开可编辑副本…", .copy), #selector(editAction)),
            action("复制当前页", #selector(copyPage)),
            action("全文导出为 TXT…", #selector(exportAction))
        ]))
        menu.addItem(.separator())
        menu.addItem(action("打开内置原创试读", #selector(sampleBook)))
        menu.addItem(action("退出页隙", #selector(quit)))
    }

    @objc private func openRecent(_ entry: NSMenuItem) {
        if let path = entry.representedObject as? String {
            _ = open(URL(fileURLWithPath: path), reportFailure: true)
        }
    }

    @objc private func clearRecent() { settings.removeObject(forKey: "recent") }

    /// Tests actual AppKit layout, navigation and window toggling on macOS CI.
    /// No simulated typing, no recording, and no need to install Word.
    func smoke(imageURL: URL?) throws {
        applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try ChapterHTML.selfTest()
        guard overlay.styleMask.contains(.nonactivatingPanel), overlay.styleMask.contains(.borderless),
              !overlay.styleMask.contains(.titled), overlay.level == .floating, overlay.ignoresMouseEvents,
              !overlay.canBecomeKey, surface.backgroundOpacity == 0, surface.textOpacity == 1,
              !overlay.isOpaque, end > 0, end < book.count else { throw ReaderProblem.smoke }
        show()
        let first = surface.body
        let firstEnd = end
        pageForward()
        guard overlay.isVisible, start == firstEnd, surface.body != first else { throw ReaderProblem.smoke }
        pageBack()
        guard start == 0, surface.body == first else { throw ReaderProblem.smoke }
        if let url = imageURL, let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ReaderProblem.smoke }
            try data.write(to: url, options: .atomic)
        } else if imageURL != nil { throw ReaderProblem.smoke }
        startMove()
        guard !overlay.ignoresMouseEvents else { throw ReaderProblem.smoke }
        stopMove()
        toggle()
        guard !overlay.isVisible, overlay.ignoresMouseEvents else { throw ReaderProblem.smoke }
        toggle()
        guard overlay.isVisible else { throw ReaderProblem.smoke }
        overlay.orderOut(nil)
        if abs(surface.textOpacity - 1) > 0.001 { throw ReaderProblem.smoke }
        togglePin()
        guard overlay.level == .normal else { throw ReaderProblem.smoke }
        togglePin()
        let marks = bookmarks
        toggleBookmark()
        guard bookmarks != marks, bookmarks.contains(start) else { throw ReaderProblem.smoke }
        toggleBookmark()
        guard bookmarks == marks, chapters.count == 2 else { throw ReaderProblem.smoke }
        // Repeatedly turn pages and prove the renderer covers the entire sample.
        var pos = 0
        var reconstructed = ""
        while pos < book.count {
            let next = surface.end(in: book, from: pos)
            guard next > pos else { throw ReaderProblem.smoke }
            reconstructed += String(book.slice(pos, next))
            pos = next
        }
        guard reconstructed == book.text else { throw ReaderProblem.smoke }
    }
}

private extension CGFloat {
    func clamped(_ minValue: CGFloat, _ maxValue: CGFloat) -> CGFloat {
        Swift.max(minValue, Swift.min(self, maxValue))
    }
}

@main
@MainActor
enum Launch {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let testing = args.contains("--smoke-test")
        let reader = PageGap(automated: testing)
        if testing {
            let imageURL = args.firstIndex(of: "--capture").flatMap { i in
                i + 1 < args.count ? URL(fileURLWithPath: args[i + 1]) : nil
            }
            do {
                try reader.smoke(imageURL: imageURL)
                print("PageGap: AppKit smoke checks passed.")
            } catch {
                FileHandle.standardError.write(Data(("PageGap: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        } else {
            app.delegate = reader
            withExtendedLifetime(reader) { app.run() }
        }
    }
}
