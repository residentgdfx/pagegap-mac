import AppKit
import ReaderCore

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
        let limit = 12 * 1024 * 1024
        guard let bytes = values.fileSize, bytes <= limit else { throw ReaderProblem.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let next = try file.read(upToCount: min(262_144, limit + 1 - data.count)), !next.isEmpty {
            data.append(next)
            guard data.count <= limit else { throw ReaderProblem.tooLarge }
        }
        let text = try ReaderCore.decode(data)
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
        case .fileType: return "请选择本地 TXT 文件。"
        case .tooLarge: return "这个文件超过 12 MB。可以先按卷拆成几个 TXT。"
        case .empty: return "这份 TXT 没有可读的正文。"
        case .smoke: return "界面冒烟检查未通过。"
        }
    }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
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
    var backgroundOpacity: CGFloat = 0.89 { didSet { needsDisplay = true } }
    var moving = false { didSet { needsDisplay = true } }
    var finishMove: (() -> Void)?
    override var isFlipped: Bool { true }

    var contentBox: NSRect { bounds.insetBy(dx: 15, dy: 11) }

    var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.lineBreakMode = .byCharWrapping
        let ink = dark ? NSColor(red: 0.95, green: 0.95, blue: 0.92, alpha: 1)
                       : NSColor(red: 0.15, green: 0.17, blue: 0.19, alpha: 1)
        let size = fontSize
        let font = NSFont(name: "PingFangSC-Regular", size: size) ?? NSFont.systemFont(ofSize: size)
        return [.font: font, .foregroundColor: ink, .paragraphStyle: style]
    }

    private let drawOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private func prepared(_ str: String) -> NSAttributedString {
        // Newlines still affect pagination even at the end of this slice.
        NSAttributedString(string: str.last?.isNewline == true ? str + "\u{200B}" : str,
                           attributes: attributes)
    }

    func fits(_ text: Substring) -> Bool {
        guard !text.isEmpty else { return true }
        let rect = prepared(String(text)).boundingRect(
            with: NSSize(width: max(1, contentBox.width - 2), height: 100_000),
            options: drawOptions, context: nil)
        return ceil(rect.height) <= max(1, floor(contentBox.height - 2))
    }

    /// Find the largest measured prefix that fits; always preserve a whole grapheme.
    func end(in book: Book, from start: Int) -> Int {
        var lo = start
        var hi = min(book.count, start + 2048)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if fits(book.slice(start, mid)) { lo = mid } else { hi = mid - 1 }
        }
        return min(book.count, max(start + 1, lo))
    }

    func previous(in book: Book, before end: Int) -> Int {
        var lo = max(0, end - 2048)
        var hi = max(0, end - 1)
        while lo < hi {
            let mid = (lo + hi) / 2
            if fits(book.slice(mid, end)) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        let plate = dark ? NSColor(red: 0.12, green: 0.15, blue: 0.18, alpha: 1)
                         : NSColor(red: 0.98, green: 0.97, blue: 0.93, alpha: 1)
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
        if backgroundOpacity > 0 || moving {
            plate.withAlphaComponent(moving ? 0.97 : backgroundOpacity).setFill()
            bg.fill()
        }
        if moving {
            NSColor.systemOrange.setStroke()
            bg.lineWidth = 2
            bg.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: contentBox).addClip()
        prepared(moving ? "拖动这块区域调整位置，松手后恢复鼠标穿透。\n\n" + body : body)
            .draw(with: contentBox, options: drawOptions, context: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        if moving {
            window?.performDrag(with: event)
            finishMove?()
        } else {
            super.mouseDown(with: event)
        }
    }
}
