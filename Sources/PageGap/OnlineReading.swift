import AppKit
import CoreFoundation
import Foundation
import UniformTypeIdentifiers

// Standalone, opt-in import. No embedded site catalog, login, web view, or scheduled requests.
enum ChapterImportError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(message) = self { return message }; return nil }
}

struct WebChapterPreview: Sendable {
    struct Link: Sendable { let title: String; let url: URL }
    var title: String
    var text: String
    var links: [Link]
}

enum ChapterHTML {
    static let maxBytes = 2 * 1024 * 1024
    static func checkedURL(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096, !value.hasPrefix("#"),
              !value.contains("\\"), !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: value, relativeTo: base)?.absoluteURL,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "https", c.user == nil, c.password == nil,
              c.port == nil || c.port == 443, let host = c.host?.lowercased(), host.count <= 253 else { return nil }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let reserved = ["localhost","local","internal","lan","home","corp","onion","invalid","test"]
        guard parts.count > 1, let tld = parts.last, tld.count >= 2,
              !reserved.contains(String(tld)), tld.contains(where: { $0.isLetter }),
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }),
              !(tld.hasPrefix("0x") && tld.dropFirst(2).allSatisfy(\.isHexDigit)) else { return nil }
        c.fragment = nil
        guard let result = c.url else { return nil }
        if let base, base.host?.lowercased() != host { return nil }
        return result
    }

    static func decode(_ data: Data, charset: String?) throws -> String {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let encoding = (charset ?? "").lowercased()
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) { return text }
        if ["gb2312","gbk","gb18030","x-gbk"].contains(encoding), let s = String(data: data, encoding: gb) { return s }
        if encoding == "iso-8859-1", let s = String(data: data, encoding: .isoLatin1) { return s }
        if encoding == "windows-1252", let s = String(data: data, encoding: .windowsCP1252) { return s }
        if let s = String(data: data, encoding: .utf8) { return s.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")) }
        if let s = String(data: data, encoding: gb) { return s }
        throw ChapterImportError.message("无法识别文字编码。可以改用 TXT 文件。")
    }

    static func parse(_ data: Data, url: URL, mime: String, charset: String?) throws -> WebChapterPreview {
        guard data.count <= maxBytes else { throw ChapterImportError.message("单页超过 2 MiB，请改用文件。") }
        let source = try decode(data, charset: charset)
        guard !source.contains("\0") else { throw ChapterImportError.message("不是可阅读的文字。") }
        let fallback = (url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = fallback.isEmpty ? "网页章节" : fallback
        if mime == "text/plain" {
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChapterImportError.message("这页没有正文。") }
            return WebChapterPreview(title: name, text: source, links: [])
        }
        guard mime == "text/html" || mime == "application/xhtml+xml" else { throw ChapterImportError.message("只支持 HTML 或纯文本的静态页面。") }
        // Never load XML external entities, stylesheet resources, frames, script, or images.
        guard source.range(of: "<!\\s*ENTITY|<!DOCTYPE[^>]*\\[", options: [.regularExpression, .caseInsensitive]) == nil else {
            throw ChapterImportError.message("不支持带有自定义实体的网页。")
        }
        let doc = try XMLDocument(xmlString: source, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        func nodes(_ path: String) -> [XMLNode] { (try? doc.nodes(forXPath: path)) ?? [] }
        func oneLine(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ") }
        func named(_ n: String) -> String { "//*[local-name()='" + n + "']" }
        let title = [nodes(named("h1")).first?.stringValue, nodes(named("title")).first?.stringValue, name]
            .compactMap { $0 }.map(oneLine).first(where: { !$0.isEmpty }) ?? name
        for node in nodes("//*[local-name()='script' or local-name()='style' or local-name()='template' or local-name()='noscript' or local-name()='iframe' or local-name()='form' or local-name()='svg' or @hidden or @aria-hidden='true']") { node.detach() }
        var links = [WebChapterPreview.Link](), seen = Set<String>()
        for case let a as XMLElement in nodes("//*[local-name()='a' and @href]") {
            guard links.count < 500 else { break }
            let text = oneLine(a.stringValue ?? "")
            guard !text.isEmpty, let href = a.attribute(forName: "href")?.stringValue,
                  let target = checkedURL(href, relativeTo: url), target.absoluteString != url.absoluteString,
                  seen.insert(target.absoluteString).inserted else { continue }
            links.append(.init(title: String(text.prefix(120)), url: target))
        }
        for node in nodes("//*[local-name()='nav' or local-name()='footer' or local-name()='aside' or local-name()='head' or local-name()='header' or local-name()='button']") { node.detach() }
        let selectors = ["//*[@id='chaptercontent' or @id='chapter-content' or @id='chapter_content' or @id='chapterbody' or @id='bookcontent' or @id='content']", named("article"), named("main"), named("body")]
        let root = selectors.lazy.compactMap { nodes($0).first }.first ?? doc.rootElement()
        guard let root else { throw ChapterImportError.message("没有找到可阅读的页面结构。") }
        let blocks: Set<String> = ["p","div","section","article","main","h1","h2","h3","h4","h5","h6","li","br","hr","tr","blockquote","pre","dd","dt"]
        var pieces = [String](), visits = 0
        func walk(_ n: XMLNode, _ depth: Int) {
            guard depth < 150, visits < 150_000 else { return }; visits += 1
            if n.kind == .text {
                if let v = n.stringValue { pieces.append(v.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)) }
            } else if n.kind == .element || n.kind == .document {
                let name = (n.localName ?? n.name ?? "").lowercased()
                if blocks.contains(name) { pieces.append("\n") }
                for child in n.children ?? [] { walk(child, depth + 1) }
                if blocks.contains(name) { pieces.append("\n") }
            }
        }
        walk(root, 0)
        let body = pieces.joined().components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !body.isEmpty || !links.isEmpty else { throw ChapterImportError.message("没有找到静态正文。登录、付费或需要 JavaScript 的页面不能导入。") }
        return WebChapterPreview(title: String(title.prefix(150)), text: body, links: links)
    }

    static func selfTest() throws {
        func expect(_ ok: Bool) throws { if !ok { throw ChapterImportError.message("网页导入离线测试失败。") } }
        guard let url = checkedURL("https://books.example.org/story/"), let txt = checkedURL("https://books.example.org/story/book.txt") else { throw ChapterImportError.message("网址检查失败。") }
        for bad in ["http://books.example.org/x", "file:///a", "https://localhost", "https://127.0.0.1/a", "https://[::1]/a", "https://me:secret@books.example.org/a", "https://box.internal/", "https://0x7f.0x00.0x00.0x01/", "https://books.example.org:444/"] { try expect(checkedURL(bad) == nil) }
        try expect(checkedURL("https://other.example.org/x", relativeTo: url) == nil)
        let html = "<html><head><title>网文</title></head><body><nav><a href='one'>第一章</a><a href='one#x'>重复</a><a href='https://external.example.net/'>站外</a></nav><div id='content'><h1>试读</h1><p>山<span>有木</span>，林亦深。</p><p>第二行</p><script>私密追踪</script></div></body></html>"
        let a = try parse(Data(html.utf8), url: url, mime: "text/html", charset: "utf-8")
        try expect(a.title == "试读" && a.text.contains("山有木，林亦深。") && a.text.contains("第二行") && !a.text.contains("私密追踪") && !a.text.contains("重复"))
        try expect(a.links.count == 1 && a.links[0].url.lastPathComponent == "one")
        let p = try parse(Data("示例\n正文".utf8), url: txt, mime: "text/plain", charset: nil)
        try expect(p.text == "示例\n正文" && p.links.isEmpty)
        let dtd = "<!DOCTYPE html [<!ENTITY x SYSTEM 'file:///a'>]><html><body>&x;</body></html>"
        do { _ = try parse(Data(dtd.utf8), url: url, mime: "text/html", charset: nil) } catch { return }
        throw ChapterImportError.message("页面约束测试失败。")
    }
}

private final class ChapterRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let original: URL
    init(_ url: URL) { original = url; super.init() }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let s = request.url?.absoluteString, ChapterHTML.checkedURL(s, relativeTo: original) != nil else { completionHandler(nil); return }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

private enum ChapterImportRequest {
    static func fetch(_ url: URL) async throws -> WebChapterPreview {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false; cfg.httpCookieStorage = nil; cfg.urlCache = nil; cfg.urlCredentialStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData; cfg.timeoutIntervalForRequest = 13; cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg, delegate: ChapterRedirects(url), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url)
        req.setValue("text/html, application/xhtml+xml, text/plain", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ChapterImportError.message("网页未返回正文。登录页、受限资源、跨站跳转不能导入。")
        }
        guard let finalURL = response.url, ChapterHTML.checkedURL(finalURL.absoluteString, relativeTo: url) != nil else { throw ChapterImportError.message("已停止跨站请求。") }
        let mime = (response.mimeType ?? "").lowercased()
        guard ["text/plain","text/html","application/xhtml+xml"].contains(mime) else { throw ChapterImportError.message("不是 HTML 或纯文本页面。") }
        guard response.expectedContentLength <= Int64(ChapterHTML.maxBytes) else { throw ChapterImportError.message("网页太大，单页上限为 2 MiB。") }
        var d = Data()
        for try await byte in bytes {
            if d.count >= ChapterHTML.maxBytes { throw ChapterImportError.message("网页太大，单页上限为 2 MiB。") }
            if (d.count & 0x3fff) == 0 { try Task.checkCancellation() }
            d.append(byte)
        }
        try Task.checkCancellation()
        return try ChapterHTML.parse(d, url: finalURL, mime: mime, charset: response.textEncodingName)
    }
}

@MainActor
final class OnlineReading: NSObject, NSWindowDelegate {
    private static var current: OnlineReading?
    private var useFile: (URL) -> Void
    private let panel: NSWindow
    private let address = NSTextField(), bookTitle = NSTextField(), status = NSTextField(wrappingLabelWithString: "只访问你主动选择的 HTTPS 页面。无账号、无后台更新，不运行网页脚本。")
    private let chapters = NSPopUpButton(frame: .zero, pullsDown: false), textView = NSTextView()
    private let openLink = NSButton(), save = NSButton(), get = NSButton()
    private var preview: WebChapterPreview?
    private var task: Task<Void, Never>?
    private var serial = 0

    static func present(_ useFile: @escaping (URL) -> Void) {
        if let c = current { c.useFile = useFile; NSApp.activate(ignoringOtherApps: true); c.panel.makeKeyAndOrderFront(nil); return }
        let c = OnlineReading(useFile); current = c; NSApp.activate(ignoringOtherApps: true); c.panel.center(); c.panel.makeKeyAndOrderFront(nil)
    }
    private init(_ callback: @escaping (URL) -> Void) {
        useFile = callback
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 530), styleMask: [.titled,.closable,.miniaturizable], backing: .buffered, defer: false)
        super.init()
        panel.title = "导入网页章节"; panel.delegate = self; panel.isReleasedWhenClosed = false
        guard let host = panel.contentView else { return }
        func place(_ v: NSView,_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat) { v.frame = NSRect(x:x,y:y,width:w,height:h); host.addSubview(v) }
        func button(_ b: NSButton,_ title: String,_ selector: Selector,_ x: CGFloat,_ y: CGFloat,_ w: CGFloat) {
            b.title = title; b.bezelStyle = .rounded; b.setButtonType(.momentaryPushIn); b.target = self; b.action = selector; place(b,x,y,w,30)
        }
        place(NSTextField(labelWithString: "粘贴你有权阅读和保存的章节或目录网址"),18,494,638,20)
        address.placeholderString = "https://…"; address.target = self; address.action = #selector(loadAddress); place(address,18,459,535,25)
        button(get,"读取网址",#selector(loadAddress),560,457,100)
        chapters.addItem(withTitle: "页面内的同站链接"); chapters.isEnabled = false; place(chapters,18,419,535,28)
        button(openLink,"读取所选页",#selector(loadSelected),557,418,105); openLink.isEnabled = false
        place(NSTextField(labelWithString: "标题"),18,384,40,20); place(bookTitle,62,382,597,24); bookTitle.isEnabled = false
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false
        textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width:0,height:0); textView.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]; textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width:9,height:7); textView.font = .systemFont(ofSize:14)
        place(scroll,18,95,642,278); textView.frame = NSRect(origin:.zero,size:scroll.contentSize); scroll.documentView = textView
        status.textColor = .secondaryLabelColor; place(status,20,13,465,69)
        button(save,"存为 TXT 并阅读…",#selector(saveFile),491,34,171); save.isEnabled = false
        panel.initialFirstResponder = address
    }
    @objc private func loadAddress() {
        guard let u = ChapterHTML.checkedURL(address.stringValue) else { status.stringValue = "请填写公开网站的 HTTPS 地址，不要包含账号、密码或非标准端口。"; return }
        start(u)
    }
    @objc private func loadSelected() {
        guard let links = preview?.links, links.indices.contains(chapters.indexOfSelectedItem) else { return }
        let u = links[chapters.indexOfSelectedItem].url; address.stringValue = u.absoluteString; start(u)
    }
    private func start(_ u: URL) {
        serial += 1; let ticket = serial
        task?.cancel(); preview = nil; save.isEnabled = false; chapters.isEnabled = false; openLink.isEnabled = false
        bookTitle.stringValue = ""; bookTitle.isEnabled = false; textView.string = ""; chapters.removeAllItems()
        status.stringValue = "正在读取 \(u.host ?? "") 的这个页面…"
        task = Task { [weak self] in
            do {
                let p = try await ChapterImportRequest.fetch(u)
                guard let self, self.serial == ticket, !Task.isCancelled else { return }
                self.preview = p; self.bookTitle.stringValue = p.title; self.bookTitle.isEnabled = true; self.textView.string = p.text
                for l in p.links {
                    let item = NSMenuItem(title: l.title, action: nil, keyEquivalent: "")
                    item.toolTip = l.url.absoluteString; self.chapters.menu?.addItem(item)
                }
                let hasLinks = !p.links.isEmpty; self.chapters.isEnabled = hasLinks; self.openLink.isEnabled = hasLinks
                self.save.isEnabled = !p.text.isEmpty
                self.status.stringValue = "已预览一页，发现 \(p.links.count) 个同站链接。未读取其他页。请核对正文再保存。"
            } catch {
                guard let self, self.serial == ticket, !Task.isCancelled else { return }
                self.status.stringValue = error.localizedDescription
            }
        }
    }
    @objc private func saveFile() {
        guard let p = preview, !p.text.isEmpty else { return }
        let field = bookTitle.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let title = String((field.isEmpty ? p.title : field).prefix(100))
        let fileName = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator:"_")
        let savePanel = NSSavePanel(); savePanel.allowedContentTypes = [.plainText]; savePanel.nameFieldStringValue = (fileName.isEmpty ? "网页章节" : fileName) + ".txt"
        savePanel.beginSheetModal(for: panel) { [weak self] result in
            guard let self, result == .OK, let url = savePanel.url else { return }
            do {
                let out = p.text.hasPrefix(title) || title.isEmpty ? p.text : title + "\n\n" + p.text
                try Data(out.utf8).write(to: url, options:.atomic)
                self.useFile(url); self.panel.close()
            } catch { self.status.stringValue = "没能保存：" + error.localizedDescription }
        }
    }
    func windowWillClose(_ note: Notification) {
        serial += 1; task?.cancel(); task = nil; Self.current = nil
    }
}
