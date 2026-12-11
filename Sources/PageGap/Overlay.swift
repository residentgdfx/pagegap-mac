import AppKit
import ReaderCore
import UniformTypeIdentifiers

/// A snapshot of a user-chosen text file, indexed by complete characters.
struct Book {
    let name: String
    let path: String?
    let text: String
    let chapters: [Chapter]
    private let edges: [String.Index]
    var count: Int { edges.count - 1 }

    init(name: String, path: String?, text: String) {
        self.name = name
        self.path = path
        self.text = text
        self.chapters = ReaderCore.chapters(in: text)
        self.edges = Array(text.indices) + [text.endIndex]
    }

    func slice(_ start: Int, _ end: Int) -> Substring {
        text[edges[start]..<edges[end]]
    }

    static func load(_ url: URL) throws -> Book {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw ReaderProblem.fileType }
        let ext = url.pathExtension.lowercased()
        let text: String
        if ext == "epub" || ext == "mobi" {
            text = try ReaderFormats.read(url)
        } else {
            let limit = 12 * 1024 * 1024
            guard let bytes = values.fileSize, bytes <= limit else { throw ReaderProblem.tooLarge }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var data = Data()
            while let next = try file.read(upToCount: min(262_144, limit + 1 - data.count)), !next.isEmpty {
                data.append(next)
                guard data.count <= limit else { throw ReaderProblem.tooLarge }
            }
            text = try ReaderCore.decode(data)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReaderProblem.empty }
        return Book(name: url.deletingPathExtension().lastPathComponent, path: url.path, text: text)
    }

    static let sample = Book(name: "《城里有一盏慢灯》· 内置原创试读", path: nil, text: """
    城里有一盏慢灯
    第 1 章 · 夜班列车

    雨停时，车站只剩下一班列车。窗外的梧桐一动不动，像有人把暮色夹进了书页。

    沈遥把那封没有寄出的信塞回口袋。她并不急着回家。报站声从空旷的站台飘过来，念的是一个她没听过的名字：灯桥。

    “想去吗？”检票员问。
    “那儿有什么？”
    “一间开到天亮的书店。有些人去找一本书，有些人去找自己没说完的那句话。”

    她看向车门。车厢里亮着小小的一盏灯，灯下的位置正好空着。

    第 2 章 · 灯桥

    列车停下时，桥下的水正把月亮慢慢搬到另一边。对岸挂着一块木牌：请轻声，故事还没醒。
    沈遥摸了摸口袋。她忽然发现，那封信的纸比来时暖了一点。

    （试读完。点菜单栏书本图标，打开自己的 TXT。）
    """)
}

enum ReaderProblem: LocalizedError {
    case fileType, tooLarge, empty, smoke
    var errorDescription: String? {
        switch self {
        case .fileType: return "请选择本地 TXT、EPUB 或 MOBI 文件。"
        case .tooLarge: return "这个文件超过 12 MB。可以先按卷拆成几个 TXT。"
        case .empty: return "这份 TXT 没有可读的正文。"
        case .smoke: return "界面冒烟检查未通过。"
        }
    }
}

final class OverlayPanel: NSPanel {
    var acceptsKeyReading = false
    override var canBecomeKey: Bool { acceptsKeyReading }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 580, height: 146),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        title = "页隙 PageGap"
    }
}

final class OverlayView: NSView {
    var body = "" { didSet { needsDisplay = true } }
    var fontSize: CGFloat = 17 { didSet { needsDisplay = true } }
    var dark = false { didSet { needsDisplay = true } }
    var backgroundOpacity: CGFloat = 0 { didSet { needsDisplay = true } }
    var moving = false { didSet { needsDisplay = true } }
    var finishMove: (() -> Void)?
    var wheel: ((NSEvent) -> Void)?
    var clickSide: ((Bool) -> Void)?
    var hideChord: (() -> Void)?
    var localKey: ((NSEvent) -> Bool)?
    var importDrop: ((URL) -> Bool)?
    var layoutStyle = ReaderAppearance.standard { didSet { needsDisplay = true } }
    var textOpacity: CGFloat = 1 { didSet { needsDisplay = true } }
    var paragraphGap: CGFloat = 0 { didSet { needsDisplay = true } }
    var indent: CGFloat = 0 { didSet { needsDisplay = true } }
    var centerText = false { didSet { needsDisplay = true } }
    var inkShadow = false { didSet { needsDisplay = true } }
    var compressBlank = false { didSet { needsDisplay = true } }
    var englishWrap = true { didSet { needsDisplay = true } }
    var backgroundImage: NSImage? { didSet { needsDisplay = true } }
    var backgroundMode = 0 { didSet { needsDisplay = true } }
    var readingFrame = false { didSet { needsDisplay = true } }
    var slideOffset: CGFloat = 0 { didSet { needsDisplay = true } }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }
    override var isFlipped: Bool { true }

    var contentBox: NSRect {
        bounds.insetBy(dx: min(CGFloat(layoutStyle.horizontalPadding), max(2,bounds.width / 4)),
                       dy: min(CGFloat(layoutStyle.verticalPadding), max(2,bounds.height / 5)))
    }
    var lineHeight: CGFloat {
        let font = layoutStyle.font()
        return ceil(font.ascender - font.descender + font.leading + CGFloat(layoutStyle.lineSpacing)) + 4
    }

    var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = CGFloat(layoutStyle.lineSpacing)
        style.alignment = centerText ? .center : .left
        style.paragraphSpacing = paragraphGap
        style.firstLineHeadIndent = indent
        style.lineBreakMode = englishWrap ? .byWordWrapping : .byCharWrapping
        let ink = dark ? NSColor(red: 0.95, green: 0.95, blue: 0.92, alpha: 1) : layoutStyle.textColor
        var attrs: [NSAttributedString.Key: Any] = [.font: layoutStyle.font(), .foregroundColor: ink.withAlphaComponent(textOpacity),
                .paragraphStyle: style, .kern: CGFloat(layoutStyle.letterSpacing)]
        if inkShadow {
            let shadow = NSShadow()
            shadow.shadowColor = (dark ? NSColor.black : NSColor.white).withAlphaComponent(0.7)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 1.7
            attrs[.shadow] = shadow
        }
        return attrs

    }

    private let drawOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private func prepared(_ str: String) -> NSAttributedString {
        // Newlines still affect pagination even at the end of this slice.
        let visual = compressBlank ? str.replacingOccurrences(of: #"\R(?:[\t \u3000]*\R){2,}"#,
                            with: "\n\n", options: .regularExpression) : str
        return NSAttributedString(string: visual.last?.isNewline == true ? visual + "\u{200B}" : visual,
                                  attributes: attributes)
    }

    func fits(_ text: Substring, height: CGFloat? = nil) -> Bool {
        guard !text.isEmpty else { return true }
        let rect = prepared(String(text)).boundingRect(
            with: NSSize(width: max(1, contentBox.width - 2), height: 100_000),
            options: drawOptions, context: nil)
        return ceil(rect.height) <= max(1, floor((height ?? contentBox.height) - 2))
    }

    /// Find the largest measured prefix that fits; always preserve a whole grapheme.
    func end(in book: Book, from start: Int, height: CGFloat? = nil) -> Int {
        var lo = start
        var hi = min(book.count, start + 2048)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if fits(book.slice(start, mid), height: height) { lo = mid } else { hi = mid - 1 }
        }
        return min(book.count, max(start + 1, lo))
    }

    func previous(in book: Book, before end: Int, height: CGFloat? = nil) -> Int {
        var lo = max(0, end - 2048)
        var hi = max(0, end - 1)
        while lo < hi {
            let mid = (lo + hi) / 2
            if fits(book.slice(mid, end), height: height) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        let plate = dark ? NSColor(red: 0.12, green: 0.15, blue: 0.18, alpha: 1)
                         : layoutStyle.backgroundColor
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
        let opacity = readingFrame && backgroundOpacity == 0 ? 0.97 : backgroundOpacity
        if opacity > 0 || moving {
            plate.withAlphaComponent(moving ? 0.97 : opacity).setFill()
            if let backdrop = backgroundImage, !moving {
                NSGraphicsContext.saveGraphicsState()
                bg.addClip()
                let context = NSGraphicsContext.current?.cgContext
                if backgroundMode == 0 {
                    backdrop.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
                } else {
                    let w = max(42,min(320,backdrop.size.width))
                    let h = max(42,w * backdrop.size.height / max(1,backdrop.size.width))
                    for row in 0...Int(bounds.height / h) {
                        for col in 0...Int(bounds.width / w) {
                            let x = CGFloat(col)*w, y = CGFloat(row)*h
                            context?.saveGState()
                            if backgroundMode == 2 && (row + col) % 2 != 0 {
                                context?.translateBy(x: x * 2 + w, y: 0)
                                context?.scaleBy(x: -1, y: 1)
                            }
                            backdrop.draw(in: NSRect(x:x,y:y,width:w,height:h), from:.zero, operation:.sourceOver,
                                          fraction:opacity,respectFlipped:true,hints:nil)
                            context?.restoreGState()
                        }
                    }
                }
                NSGraphicsContext.restoreGraphicsState()
            } else { bg.fill() }
        }
        if moving {
            NSColor.systemOrange.setStroke()
            bg.lineWidth = 2
            bg.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: contentBox).addClip()
        prepared(moving ? "拖动这块区域调整位置，松手后恢复鼠标穿透。\n\n" + body : body)
            .draw(with: contentBox.offsetBy(dx: 0, dy: slideOffset), options: drawOptions, context: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        if NSEvent.pressedMouseButtons & 3 == 3 { hideChord?(); return }
        if moving {
            window?.performDrag(with: event)
            finishMove?()
        } else {
            let x = convert(event.locationInWindow, from: nil).x
            if x < bounds.width * 0.36 || x > bounds.width * 0.64 {
                clickSide?(x > bounds.midX)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if NSEvent.pressedMouseButtons & 3 == 3 { hideChord?() }
        else { super.rightMouseDown(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { hideChord?() }
        else { super.otherMouseDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) { wheel?(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.isKeyWindow == true, event.modifierFlags.contains(.command), localKey?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if localKey?(event) != true { super.keyDown(with: event) }
    }

    private func url(from sender: NSDraggingInfo) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)?.first as? NSURL).map { $0 as URL }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        url(from: sender) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let file = url(from: sender) else { return false }
        return importDrop?(file) ?? false
    }
}
