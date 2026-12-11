import AppKit
import UniformTypeIdentifiers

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

    init(automated: Bool) {
        self.automated = automated
        self.settings = automated ? UserDefaults(suiteName: "pagegap.selftest." + UUID().uuidString)! : .standard
        super.init()
    }

    func applicationDidFinishLaunching(_ notice: Notification) {
        settings.register(defaults: ["font": 17, "shade": 89, "width": 580, "height": 146])
        width = CGFloat(settings.double(forKey: "width")).clamped(320, 1100)
        height = CGFloat(settings.double(forKey: "height")).clamped(80, 480)
        surface.fontSize = CGFloat(settings.double(forKey: "font")).clamped(12, 29)
        surface.backgroundOpacity = CGFloat(settings.double(forKey: "shade")).clamped(0, 100) / 100
        surface.dark = settings.bool(forKey: "dark")
        overlay.contentView = surface
        overlay.delegate = self
        surface.finishMove = { [weak self] in self?.stopMove() }
        restoreFrame()
        if let url = pendingRestoreURL ?? settings.string(forKey: "path").map({ URL(fileURLWithPath: $0) }) {
            _ = open(url, reportFailure: false)
        }
        render()
        if !automated {
            if !settings.bool(forKey: "hidden") { show() }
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
        let h = min(height, max(65, area.height - 18))
        let origin = p ?? NSPoint(x: area.midX - w / 2, y: area.minY + 46)
        let frame = NSRect(x: origin.x.clamped(area.minX + 6, area.maxX - w - 6),
                           y: origin.y.clamped(area.minY + 6, area.maxY - h - 6),
                           width: w, height: h)
        overlay.setFrame(frame, display: true)
        surface.frame = NSRect(origin: .zero, size: frame.size)
    }

    @objc private func repositionAfterScreenChange() {
        restoreFrame()
        render()
    }

    private func render() {
        start = min(max(start, 0), max(0, book.count - 1))
        end = surface.end(in: book, from: start)
        surface.body = String(book.slice(start, end))
        item?.button?.toolTip = "页隙 · " + book.name + " · " + progress
    }

    private var progress: String { "\(end * 100 / max(1, book.count))%" }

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
                alert.messageText = "没能打开这份 TXT"
                alert.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
            return false
        }
    }

    private func show() {
        overlay.orderFrontRegardless()
        settings.set(false, forKey: "hidden")
    }

    @objc private func toggle() {
        if overlay.isVisible {
            stopMove()
            overlay.orderOut(nil)
            settings.set(true, forKey: "hidden")
        } else {
            show()
        }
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
        pick.allowedContentTypes = [.plainText]
        pick.message = "选择本地 TXT 小说。页隙不会读 Word 文档或上传内容。"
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

    @objc private func sampleBook() {
        saveProgress()
        book = .sample
        settings.removeObject(forKey: "path")
        goToStart()
    }

    @objc private func fontAction(_ menuItem: NSMenuItem) {
        surface.fontSize = CGFloat(menuItem.tag)
        settings.set(menuItem.tag, forKey: "font")
        resizeAndRender()
    }

    @objc private func shadeAction(_ menuItem: NSMenuItem) {
        surface.backgroundOpacity = CGFloat(menuItem.tag) / 100
        settings.set(menuItem.tag, forKey: "shade")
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
        moveTimer = Timer.scheduledTimer(withTimeInterval: 14, repeats: false) { [weak self] _ in self?.stopMove() }
    }

    private func stopMove() {
        let old = surface.moving
        surface.moving = false
        moveTimer?.invalidate()
        moveTimer = nil
        overlay.ignoresMouseEvents = true
        if old { rememberFrame() }
    }

    func windowDidMove(_ notification: Notification) {
        if surface.moving { rememberFrame() }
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
        (hotKeys?.active.contains(key) ?? false) ? title + "  " + key.label : title
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title = book.name.count > 40 ? String(book.name.prefix(40)) + "…" : book.name
        menu.addItem(info(title + "　" + progress))
        menu.addItem(.separator())
        menu.addItem(action("打开 TXT 小说…", #selector(openText)))
        menu.addItem(action(label(overlay.isVisible ? "隐藏小说" : "显示小说", .toggle), #selector(toggle)))
        menu.addItem(action(label("上一页", .previous), #selector(pageBack), enabled: overlay.isVisible && start > 0))
        menu.addItem(action(label("下一页", .next), #selector(pageForward), enabled: overlay.isVisible && end < book.count))
        menu.addItem(action("回到开头", #selector(goToStart)))
        if hotKeys?.active.count != ReaderKey.allCases.count {
            menu.addItem(info("部分全局快捷键不可用；仍可用以上菜单操作"))
        }
        menu.addItem(.separator())
        menu.addItem(action("拖动悬浮窗位置", #selector(startMove)))
        menu.addItem(action("复位到屏幕下方", #selector(resetPosition)))
        menu.addItem(subgroup("阅读区大小", [
            action("小条", #selector(sizeAction(_:)), tag: 0, checked: width == 500),
            action("中等", #selector(sizeAction(_:)), tag: 1, checked: width == 580),
            action("大区", #selector(sizeAction(_:)), tag: 2, checked: width == 725)
        ]))
        menu.addItem(subgroup("字号", [13, 15, 17, 20, 24, 28].map { size in
            action("\(size) pt", #selector(fontAction(_:)), tag: size, checked: Int(surface.fontSize) == size)
        }))
        menu.addItem(subgroup("背景不透明度", [0, 22, 45, 70, 89, 100].map { opacity in
            action(opacity == 0 ? "只显示文字" : "\(opacity)%", #selector(shadeAction(_:)),
                   tag: opacity, checked: Int((surface.backgroundOpacity * 100).rounded()) == opacity)
        }))
        menu.addItem(action("深色主题", #selector(themeAction), checked: surface.dark))
        menu.addItem(.separator())
        menu.addItem(action("打开内置原创试读", #selector(sampleBook)))
        menu.addItem(action("退出页隙", #selector(quit)))
    }

    /// Tests actual AppKit layout, navigation and window toggling on macOS CI.
    /// No simulated typing, no recording, and no need to install Word.
    func smoke(imageURL: URL?) throws {
        applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard overlay.styleMask.contains(.nonactivatingPanel), overlay.styleMask.contains(.borderless),
              overlay.level == .floating, overlay.ignoresMouseEvents, !overlay.canBecomeKey,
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
        max(minValue, min(self, maxValue))
    }
}

@main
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
