import AppKit
import Foundation

/// Serializable reader settings. Only the backdrop is clear in the default style.
struct ReaderAppearance: Codable, Equatable {
    var fontName: String = "PingFangSC-Regular"
    var fontSize: Double = 17
    var textHex: String = "#29312F"
    var textOpacity: Double = 1
    var backgroundHex: String = "#F6F2E8"
    var backgroundOpacity: Double = 0
    var lineSpacing: Double = 4
    var letterSpacing: Double = 0
    var horizontalPadding: Double = 14
    var verticalPadding: Double = 10

    static let standard = ReaderAppearance()
    static let paleSurface = ReaderAppearance(textHex: "#292D33", backgroundHex: "#F8F5ED", backgroundOpacity: 0.94)
    static let darkSurface = ReaderAppearance(textHex: "#E0E6E2", backgroundHex: "#202527", backgroundOpacity: 0.93)
    static let lightInk = ReaderAppearance(textHex: "#F2F3F0")

    private static func clamped(_ n: Double, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
        n.isFinite ? min(max(n, range.lowerBound), range.upperBound) : fallback
    }

    fileprivate static func rgbValue(_ raw: String) -> UInt32? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.first == "#" { s.removeFirst() }
        guard s.utf8.count == 6, s.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return UInt32(s, radix: 16)
    }

    func sanitized() -> ReaderAppearance {
        var clean = self
        let d = ReaderAppearance.standard
        let name = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.fontName = name.isEmpty || name.utf8.count > 255 ? d.fontName : name
        clean.fontSize = Self.clamped(fontSize, 8...72, or: d.fontSize)
        clean.textHex = Self.rgbValue(textHex).map { String(format: "#%06X", $0) } ?? d.textHex
        clean.backgroundHex = Self.rgbValue(backgroundHex).map { String(format: "#%06X", $0) } ?? d.backgroundHex
        clean.textOpacity = Self.clamped(textOpacity, 0.05...1, or: d.textOpacity)
        clean.backgroundOpacity = Self.clamped(backgroundOpacity, 0...1, or: d.backgroundOpacity)
        clean.lineSpacing = Self.clamped(lineSpacing, 0...36, or: d.lineSpacing)
        clean.letterSpacing = Self.clamped(letterSpacing, -1...12, or: d.letterSpacing)
        clean.horizontalPadding = Self.clamped(horizontalPadding, 0...60, or: d.horizontalPadding)
        clean.verticalPadding = Self.clamped(verticalPadding, 0...48, or: d.verticalPadding)
        return clean
    }

    fileprivate static func color(_ hex: String, or fallback: UInt32) -> NSColor {
        let n = rgbValue(hex) ?? fallback
        return NSColor(srgbRed: CGFloat((n >> 16) & 255) / 255,
                       green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255,
                       alpha: 1)
    }

    var textColor: NSColor {
        let a = Self.clamped(textOpacity, 0.05...1, or: 1)
        return Self.color(textHex, or: 0x29312F).withAlphaComponent(CGFloat(a))
    }

    /// Base color; the renderer should multiply only the backdrop by backgroundOpacity.
    var backgroundColor: NSColor { Self.color(backgroundHex, or: 0xF6F2E8) }

    @MainActor func font() -> NSFont {
        let value = sanitized()
        let size = CGFloat(value.fontSize)
        return NSFont(name: value.fontName, size: size)
            ?? NSFontManager.shared.font(withFamily: value.fontName, traits: [], weight: 5, size: size)
            ?? NSFont.systemFont(ofSize: size)
    }
}

/// Draws an actual backdrop/ink sample over a two-tone surface; alpha=0 leaves the pattern untouched.
@MainActor private final class AppearanceSample: NSView {
    var state: ReaderAppearance = .standard { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8).addClip()
        NSColor(srgbRed: 0.92, green: 0.93, blue: 0.92, alpha: 1).setFill()
        NSBezierPath(rect: bounds).fill()
        NSColor(srgbRed: 0.865, green: 0.88, blue: 0.87, alpha: 1).setFill()
        let side: CGFloat = 11
        for row in 0...Int(bounds.height / side) {
            for col in 0...Int(bounds.width / side) where (col + row) % 2 == 0 {
                NSBezierPath(rect: NSRect(x: CGFloat(col) * side, y: CGFloat(row) * side, width: side, height: side)).fill()
            }
        }
        state.backgroundColor.withAlphaComponent(CGFloat(state.backgroundOpacity)).setFill()
        NSBezierPath(rect: bounds).fill()
        let p = NSMutableParagraphStyle()
        p.lineSpacing = CGFloat(state.lineSpacing)
        p.lineBreakMode = .byCharWrapping
        let sample = NSAttributedString(string: "窗前的风翻过书页，树影在字里行间轻轻晃动。\n不必切换窗口，就在这里读下一段。", attributes: [
            .font: state.font(), .foregroundColor: state.textColor, .kern: NSNumber(value: state.letterSpacing), .paragraphStyle: p
        ])
        let dx = CGFloat(state.horizontalPadding), dy = CGFloat(state.verticalPadding)
        let box = NSRect(x: dx, y: dy, width: max(1, bounds.width - dx * 2), height: max(1, bounds.height - dy * 2))
        sample.draw(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

@MainActor final class AppearanceSettings: NSObject, NSWindowDelegate, NSComboBoxDelegate {
    private static var instance: AppearanceSettings?
    private var apply: (ReaderAppearance) -> Void
    private var draft: ReaderAppearance
    private let window: NSWindow
    private let content: NSView
    private let sample = AppearanceSample(frame: .zero)
    private let fontCombo = NSComboBox(frame: .zero)
    private let inkWell = NSColorWell(frame: .zero)
    private let bgWell = NSColorWell(frame: .zero)
    private let presets = NSPopUpButton(frame: .zero, pullsDown: false)
    private struct Measure {
        let slider: NSSlider
        let label: NSTextField
        let key: WritableKeyPath<ReaderAppearance, Double>
        let percent: Bool
        let scale: Double
    }
    private var measures: [Measure] = []
    private var loading = false
    private var editedExplicitly = false

    /// Opens a modeless editor. Cancel never changes the overlay; Save applies one sanitized snapshot.
    static func show(state: ReaderAppearance, apply: @escaping (ReaderAppearance) -> Void) {
        if let prior = instance, prior.window.isVisible {
            prior.apply = apply
            prior.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let editor = AppearanceSettings(state: state, apply: apply)
        instance = editor
        editor.window.center()
        editor.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(state: ReaderAppearance, apply: @escaping (ReaderAppearance) -> Void) {
        self.apply = apply
        draft = state.sanitized()
        let rect = NSRect(x: 0, y: 0, width: 540, height: 622)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        content = NSView(frame: rect)
        super.init()
        window.title = "阅读外观"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = content
        buildControls()
        load(draft)
    }

    func windowWillClose(_ notification: Notification) {
        inkWell.deactivate()
        bgWell.deactivate()
        if Self.instance === self { Self.instance = nil }
    }

    private func add(_ view: NSView, x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = NSRect(x: x, y: content.bounds.height - top - height, width: width, height: height)
        content.addSubview(view)
    }

    @discardableResult private func caption(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 20, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: secondary ? 11 : 13)
        if secondary { field.textColor = .secondaryLabelColor }
        add(field, x: x, top: y, width: w, height: h)
        return field
    }

    private func buildControls() {
        let title = caption("阅读外观", 24, 18, 210, 30)
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        _ = caption("背景调到 0% 时只留文字；底下的窗口仍然可见。", 25, 53, 490, 20, secondary: true)
        _ = caption("配色预设", 25, 86, 88)
        presets.addItems(withTitles: ["自定义", "透明 · 深色文字（默认）", "透明 · 浅色文字", "纸色", "夜读"])
        presets.target = self; presets.action = #selector(presetChanged(_:))
        presets.setAccessibilityLabel("配色预设")
        add(presets, x: 119, top: 81, width: 397, height: 26)

        _ = caption("字体", 25, 125, 88)
        fontCombo.usesDataSource = false
        fontCombo.completes = true
        fontCombo.numberOfVisibleItems = 14
        fontCombo.placeholderString = "输入或选择字体"
        fontCombo.addItems(withObjectValues: NSFontManager.shared.availableFonts.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        fontCombo.target = self; fontCombo.action = #selector(controlChanged(_:)); fontCombo.delegate = self
        fontCombo.setAccessibilityLabel("字体名称")
        add(fontCombo, x: 119, top: 120, width: 397, height: 27)

        _ = caption("文字颜色", 25, 165, 86)
        inkWell.target = self; inkWell.action = #selector(controlChanged(_:)); inkWell.setAccessibilityLabel("文字颜色")
        add(inkWell, x: 121, top: 158, width: 60, height: 29)
        _ = caption("背景颜色", 250, 165, 86)
        bgWell.target = self; bgWell.action = #selector(controlChanged(_:)); bgWell.setAccessibilityLabel("背景颜色")
        add(bgWell, x: 340, top: 158, width: 60, height: 29)

        addMeasure("字号", top: 201, key: \.fontSize, range: 8...72, scale: 2)
        addMeasure("背景不透明度", top: 232, key: \.backgroundOpacity, range: 0...1, scale: 100, percent: true)
        addMeasure("文字不透明度", top: 263, key: \.textOpacity, range: 0.05...1, scale: 100, percent: true)
        addMeasure("行间距", top: 294, key: \.lineSpacing, range: 0...36, scale: 2)
        addMeasure("字间距", top: 325, key: \.letterSpacing, range: -1...12, scale: 2)
        addMeasure("左右留白", top: 356, key: \.horizontalPadding, range: 0...60, scale: 1)
        addMeasure("上下留白", top: 387, key: \.verticalPadding, range: 0...48, scale: 1)
        _ = caption("预览", 25, 427, 100)
        _ = caption("棋盘格代表下层窗口，不会出现在阅读窗里。", 74, 429, 440, 18, secondary: true)
        add(sample, x: 25, top: 453, width: 490, height: 100)

        let restore = NSButton(title: "恢复默认", target: self, action: #selector(reset(_:)))
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel(_:)))
        let save = NSButton(title: "保存", target: self, action: #selector(save(_:)))
        cancel.keyEquivalent = "\u{1b}"; save.keyEquivalent = "\r"
        add(restore, x: 20, top: 576, width: 98, height: 31)
        add(cancel, x: 350, top: 576, width: 80, height: 31)
        add(save, x: 438, top: 576, width: 82, height: 31)
    }

    private func addMeasure(_ name: String, top: CGFloat, key: WritableKeyPath<ReaderAppearance, Double>, range: ClosedRange<Double>, scale: Double, percent: Bool = false) {
        _ = caption(name, 25, top, 107)
        let slider = NSSlider(value: 0, minValue: range.lowerBound, maxValue: range.upperBound, target: self, action: #selector(controlChanged(_:)))
        slider.isContinuous = true; slider.setAccessibilityLabel(name)
        add(slider, x: 136, top: top - 3, width: 320, height: 23)
        let label = caption("", 458, top, 56)
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        measures.append(Measure(slider: slider, label: label, key: key, percent: percent, scale: scale))
    }

    private func load(_ raw: ReaderAppearance) {
        loading = true
        defer { loading = false }
        draft = raw.sanitized(); editedExplicitly = false
        fontCombo.stringValue = draft.fontName
        inkWell.color = ReaderAppearance.color(draft.textHex, or: 0x29312F)
        bgWell.color = draft.backgroundColor
        for row in measures { row.slider.doubleValue = draft[keyPath: row.key] }
        presets.selectItem(at: [ReaderAppearance.standard, .lightInk, .paleSurface, .darkSurface].firstIndex(of: draft).map { $0 + 1 } ?? 0)
        updateSample()
    }

    private func updateSample() {
        for row in measures {
            let v = draft[keyPath: row.key]
            if row.percent { row.label.stringValue = "\(Int((v * 100).rounded()))%" }
            else if v == v.rounded() { row.label.stringValue = "\(Int(v)) pt" }
            else { row.label.stringValue = String(format: "%.1f pt", v) }
        }
        sample.state = draft
    }

    private func hex(_ color: NSColor, or fallback: String) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return fallback }
        func component(_ value: CGFloat) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", component(rgb.redComponent), component(rgb.greenComponent), component(rgb.blueComponent))
    }

    private func readControls() {
        draft.fontName = fontCombo.stringValue
        draft.textHex = hex(inkWell.color, or: draft.textHex)
        draft.backgroundHex = hex(bgWell.color, or: draft.backgroundHex)
        for row in measures { draft[keyPath: row.key] = (row.slider.doubleValue * row.scale).rounded() / row.scale }
        draft = draft.sanitized()
    }

    @objc private func controlChanged(_ sender: NSControl) {
        guard !loading else { return }
        editedExplicitly = true
        readControls()
        presets.selectItem(at: 0)
        updateSample()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let sender = obj.object as? NSComboBox { controlChanged(sender) }
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard !loading, let name = fontCombo.objectValueOfSelectedItem as? String else { return }
        fontCombo.stringValue = name
        controlChanged(fontCombo)
    }

    @objc private func presetChanged(_ sender: NSPopUpButton) {
        let options: [ReaderAppearance] = [.standard, .lightInk, .paleSurface, .darkSurface]
        let i = sender.indexOfSelectedItem - 1
        if options.indices.contains(i) { load(options[i]) }
    }
    @objc private func reset(_ sender: NSButton) { load(.standard) }
    @objc private func cancel(_ sender: NSButton) { window.close() }
    @objc private func save(_ sender: NSButton) {
        // Read the active field when Return commits; a preset remains a single atomic snapshot.
        if editedExplicitly || fontCombo.stringValue != draft.fontName { readControls() }
        apply(draft.sanitized()); window.close()
    }
}
