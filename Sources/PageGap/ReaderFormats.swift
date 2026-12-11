import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Text-only, offline import. The archive reader never writes a member to disk.
enum ReaderFormats {
    fileprivate struct BookError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
    fileprivate static let archiveLimit = 64 * 1024 * 1024
    fileprivate static let textLimit = 16 * 1024 * 1024

    static func read(_ url: URL) throws -> String {
        guard url.isFileURL else { throw BookError("请选择本地电子书。") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let n = values.fileSize, n > 0, n <= archiveLimit else {
            throw BookError("请选择不超过 64 MiB 的本地电子书文件。")
        }
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let data = try fh.read(upToCount: archiveLimit + 1) ?? Data()
        guard data.count == n else { throw BookError("电子书读取不完整，或文件在导入时已改变。") }
        let result: String
        switch url.pathExtension.lowercased() {
        case "epub": result = try epub(url, data)
        case "mobi": result = try mobi(data)
        default: throw BookError("不支持这种电子书格式。")
        }
        guard !result.isEmpty else { throw BookError("这本书没有可显示的文字（图片版不含可提取正文）。") }
        return result
    }

    private static func epub(_ url: URL, _ data: Data) throws -> String {
        let archive = try BookZIP(data, url: url)
        let until = Date().addingTimeInterval(90)
        let container = BookXML()
        try container.parse(archive.get("META-INF/container.xml", limit: 256 * 1024))
        guard let location = container.roots.first else { throw BookError("EPUB 找不到书籍目录。") }
        let opf = try member(location, relativeTo: "")
        var protected = Set<String>()
        if archive.contains("META-INF/encryption.xml") {
            let encryption = BookXML()
            try encryption.parse(archive.get("META-INF/encryption.xml", limit: 512 * 1024))
            for p in encryption.cipher { protected.insert(try member(p, relativeTo: "")) }
        }
        guard !protected.contains(opf) else { throw BookError("本书目录受保护，不支持导入。") }
        let package = BookXML()
        try package.parse(archive.get(opf, limit: 1024 * 1024))
        guard !package.spine.isEmpty, package.spine.count <= 1024 else { throw BookError("EPUB 阅读顺序为空或超过 1024 章。") }
        var chapters = [String](), total = 0
        for id in package.spine {
            guard Date() < until else { throw BookError("电子书导入超时，请尝试较小的文件。") }
            guard let (href, type) = package.items[id] else { throw BookError("EPUB 章节索引损坏。") }
            guard ["application/xhtml+xml","text/html","text/plain"].contains(type) else { continue }
            let path = try member(href, relativeTo: opf)
            guard !protected.contains(path) else { throw BookError("本书正文受保护，不支持导入。") }
            let chapter = try archive.get(path, limit: min(4 * 1024 * 1024, textLimit - total))
            total += chapter.count
            guard let src = decodeUnicode(chapter) else { throw BookError("EPUB 章节不是可识别的 Unicode 文本。") }
            let text = type == "text/plain" ? src.trimmingCharacters(in: .whitespacesAndNewlines) : visibleText(src)
            if !text.isEmpty { chapters.append(text) }
        }
        return chapters.joined(separator: "\n\n")
    }

    /// Absolute, remote, ambiguous and escaping paths are not book members.
    private static func member(_ reference: String, relativeTo file: String) throws -> String {
        let raw = String(reference.prefix { $0 != "#" && $0 != "?" })
        guard let s = raw.removingPercentEncoding, !s.isEmpty, !s.hasPrefix("/"),
              !s.contains("\\"), !s.contains(":"), !s.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { throw BookError("EPUB 含有不安全或不支持的章节路径。") }
        var parts = file.split(separator: "/").dropLast().map(String.init)
        for c in s.split(separator: "/") {
            if c == ".." {
                guard !parts.isEmpty else { throw BookError("EPUB 章节路径超出书籍范围。") }
                parts.removeLast()
            } else if c != "." { parts.append(String(c)) }
        }
        let name = parts.joined(separator: "/")
        guard !name.isEmpty, !name.hasPrefix("-"), name.utf8.count <= 2048 else { throw BookError("EPUB 章节名无效。") }
        return name
    }

    fileprivate static func decodeUnicode(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        if data.starts(with: [0xef, 0xbb, 0xbf]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        return String(data: data, encoding: .utf8)
    }
}

private typealias FormatError = ReaderFormats.BookError

private extension Data {
    func le16(_ i: Int) -> Int { Int(self[i]) | (Int(self[i+1]) << 8) }
    func le32(_ i: Int) -> Int { le16(i) | (le16(i+2) << 16) }
    func be16(_ i: Int) -> Int { (Int(self[i]) << 8) | Int(self[i+1]) }
    func be32(_ i: Int) -> Int { (be16(i) << 16) | be16(i+2) }
}

private struct BookZIP {
    struct Entry { let size, flags, method: Int }
    let url: URL
    var entries: [String: Entry] = [:]
    init(_ data: Data, url: URL) throws {
        self.url = url
        guard data.count >= 22 else { throw FormatError("EPUB 容器损坏。") }
        var end: Int?
        let first = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: first, by: -1) {
            if data.le32(i) == 0x06054b50, i + 22 + data.le16(i+20) == data.count { end = i; break }
        }
        guard let e = end, data.le16(e+4) == 0, data.le16(e+6) == 0,
              data.le16(e+8) == data.le16(e+10), data.le16(e+10) <= 20000 else {
            throw FormatError("EPUB 不是可读取的单卷 ZIP，或资源过多。")
        }
        var p = data.le32(e+16)
        guard p + data.le32(e+12) == e else { throw FormatError("EPUB 的 ZIP 目录不完整。") }
        for _ in 0..<data.le16(e+10) {
            guard p + 46 <= e, data.le32(p) == 0x02014b50 else { throw FormatError("EPUB 的 ZIP 条目损坏。") }
            let n = data.le16(p+28), next = p + 46 + n + data.le16(p+30) + data.le16(p+32)
            guard next <= e, n > 0, n <= 2048 else { throw FormatError("EPUB 的资源名无效。") }
            if let name = String(data: data[p+46..<p+46+n], encoding: .utf8) {
                guard entries[name] == nil else { throw FormatError("EPUB 包含重复的资源名。") }
                entries[name] = Entry(size: data.le32(p+24), flags: data.le16(p+8), method: data.le16(p+10))
            }
            p = next
        }
        guard p == e else { throw FormatError("EPUB 的 ZIP 索引结束位置无效。") }
    }
    func contains(_ name: String) -> Bool { entries[name] != nil }
    func get(_ name: String, limit: Int) throws -> Data {
        guard let entry = entries[name] else { throw FormatError("EPUB 缺少章节或目录文件。") }
        guard entry.flags & 1 == 0 else { throw FormatError("资源受密码保护，不支持导入。") }
        guard entry.method == 0 || entry.method == 8, entry.size <= limit else {
            throw FormatError("EPUB 资源太大，或压缩方式不受支持。")
        }
        var pattern = ""
        for c in name { if "\\*?[]".contains(c) { pattern.append("\\") }; pattern.append(c) }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, pattern]
        // Do not inherit Info-ZIP options or other per-shell customizations.
        process.environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
        defer { timeout.cancel() }
        var output = Data()
        do {
            while let chunk = try reader.read(upToCount: 32768), !chunk.isEmpty {
                guard output.count + chunk.count <= entry.size else { throw FormatError("解压大小与电子书目录不符。") }
                output.append(chunk)
            }
        } catch {
            if process.isRunning { process.terminate() }
            try? reader.close()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, output.count == entry.size else { throw FormatError("EPUB 资源解压失败。") }
        return output
    }
}

/// Metadata only; never parse untrusted chapters as executable or styled HTML.
private final class BookXML: NSObject, XMLParserDelegate {
    var roots = [String](), cipher = [String](), spine = [String]()
    var items = [String: (String, String)]()
    private var stack = [String]()
    private var invalid = false
    func parse(_ data: Data) throws {
        guard let s = ReaderFormats.decodeUnicode(data), !s.contains("\u{0}"),
              s.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              s.range(of: "<!ENTITY", options: .caseInsensitive) == nil else {
            throw FormatError("EPUB 目录含有不支持的 XML 声明或编码。")
        }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), !invalid else { throw FormatError("EPUB 目录 XML 损坏。") }
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String] = [:]) {
        guard stack.count < 64 else { invalid = true; parser.abortParsing(); return }
        switch (name, stack.last ?? "") {
        case ("rootfile", "rootfiles"):
            if let p = a["full-path"], (a["media-type"] ?? "application/oebps-package+xml") == "application/oebps-package+xml" { roots.append(p) }
        case ("item", "manifest"):
            if let id = a["id"], let href = a["href"], let type = a["media-type"] {
                if items[id] != nil { invalid = true; parser.abortParsing(); return }
                items[id] = (href, type.lowercased())
            }
        case ("itemref", "spine"):
            if let id = a["idref"], a["linear"]?.lowercased() != "no" { spine.append(id) }
        case ("CipherReference", "CipherData"):
            if let path = a["URI"] { cipher.append(path) }
        default: break
        }
        stack.append(name)
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}

private extension ReaderFormats {
    /// Plain-text projection, not a WebView. No scripts, style sheets, images or URLs are loaded.
    static func visibleText(_ source: String) -> String {
        let bytes = Array(source.utf8)
        let blocks: Set<String> = ["address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "ol", "p", "pre", "section", "table", "td", "tr", "ul", "mbp:pagebreak"]
        let hidden: Set<String> = ["head", "script", "style", "svg", "template", "noscript"]
        let entities = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","ensp":" ","emsp":"　","thinsp":" ","hellip":"…","mdash":"—","ndash":"–","ldquo":"“","rdquo":"”","lsquo":"‘","rsquo":"’","middot":"·","copy":"©","times":"×"]
        var out = [UInt8](), gap = 0, raw: String?, pre = false, i = 0
        out.reserveCapacity(min(bytes.count, 1024*1024))
        func asciiWord(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) }
        func asciiSpace(_ b: UInt8) -> Bool { b == 32 || (9...13).contains(b) }
        func emit(_ byte: UInt8) {
            if asciiSpace(byte) { gap = max(gap, pre && (byte == 10 || byte == 13) ? 2 : 1); return }
            guard byte >= 32 else { return }
            if gap > 0 && !out.isEmpty { out.append(gap == 2 ? 10 : 32) }
            gap = 0; out.append(byte)
        }
        func start(_ p: Int, _ literal: [UInt8]) -> Bool {
            guard p + literal.count <= bytes.count else { return false }
            return zip(bytes[p..<p+literal.count], literal).allSatisfy(==)
        }
        while i < bytes.count {
            let b = bytes[i]
            if let skip = raw {
                // In a script, a literal '<' must not consume the real closing tag.
                if b == 60 && i + skip.utf8.count + 2 < bytes.count && bytes[i+1] == 47 {
                    let e = i + 2 + skip.utf8.count
                    if (asciiSpace(bytes[e]) || bytes[e] == 62),
                       String(decoding: bytes[i+2..<e], as: UTF8.self).lowercased() == skip {
                        raw = nil
                    } else { i += 1; continue }
                } else { i += 1; continue }
            }
            if b == 60, i+1 < bytes.count {
                if start(i, [60,33,45,45]) {
                    i += 4
                    while i < bytes.count, !start(i, [45,45,62]) { i += 1 }
                    i = min(bytes.count, i+3); continue
                }
                if start(i, [60,33,91,67,68,65,84,65,91]) {
                    i += 9
                    while i < bytes.count, !start(i, [93,93,62]) { emit(bytes[i]); i += 1 }
                    i = min(bytes.count, i+3); continue
                }
                if asciiWord(bytes[i+1]) || [33,47,63].contains(bytes[i+1]) {
                    let endTag = bytes[i+1] == 47
                    let s = i + (endTag ? 2 : 1)
                    var e = s
                    while e < bytes.count, asciiWord(bytes[e]) || (48...57).contains(bytes[e]) || [45,58].contains(bytes[e]) { e += 1 }
                    let name = e-s <= 64 ? String(decoding: bytes[s..<e], as: UTF8.self).lowercased() : ""
                    var j = e, quote: UInt8 = 0
                    while j < bytes.count {
                        let c = bytes[j]
                        if quote != 0 { if c == quote { quote = 0 } }
                        else if c == 34 || c == 39 { quote = c }
                        else if c == 62 { break }
                        j += 1
                    }
                    if j == bytes.count { break }
                    if !endTag, hidden.contains(name), j > i, bytes[j-1] != 47 { raw = name }
                    if name == "pre" { pre = !endTag }
                    if blocks.contains(name) { gap = 2 }
                    i = j+1; continue
                }
            }
            if b == 38 {
                var end = i+1
                while end < bytes.count, end <= i + 18,
                      asciiWord(bytes[end]) || (48...57).contains(bytes[end]) || bytes[end] == 35 { end += 1 }
                if end < bytes.count, bytes[end] == 59 {
                    let name = String(decoding: bytes[i+1..<end], as: UTF8.self)
                    var replacement = entities[name]
                    if replacement == nil, name.hasPrefix("#") {
                        let isHex = name.hasPrefix("#x") || name.hasPrefix("#X")
                        if let n = UInt32(name.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10), let scalar = UnicodeScalar(n) {
                            replacement = String(scalar)
                        }
                    }
                    if let r = replacement { for c in r.utf8 { emit(c) }; i = end+1; continue }
                }
            }
            emit(b); i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func mobi(_ d: Data) throws -> String {
        let corrupt = FormatError("MOBI 文件结构损坏，未导入。")
        guard d.count >= 78, String(data: d[60..<68], encoding: .ascii) == "BOOKMOBI" else { throw corrupt }
        let count = d.be16(76)
        guard count >= 2, 78 + count*8 <= d.count else { throw corrupt }
        var record = [Int](), previous = 78 + count*8
        for n in 0..<count {
            let offset = d.be32(78+n*8)
            guard offset >= previous, offset <= d.count else { throw corrupt }
            record.append(offset); previous = offset
        }
        record.append(d.count)
        let h = record[0], headerBytes = record[1]-h
        guard headerBytes >= 40, String(data: d[h+16..<h+20], encoding: .ascii) == "MOBI" else { throw corrupt }
        guard d.be16(h+12) == 0 else { throw FormatError("MOBI 含 DRM，无法导入；请选择无保护版本。") }
        let compression = d.be16(h), size = d.be32(h+4), textRecords = d.be16(h+8), maxRecord = d.be16(h+10)
        let mobiLength = d.be32(h+20), encoding = d.be32(h+28), version = d.be32(h+36)
        guard mobiLength >= 24, 16+mobiLength <= headerBytes, textRecords > 0, textRecords < count,
              size > 0, size <= textLimit, maxRecord > 0 else { throw corrupt }
        guard version < 8 else { throw FormatError("仅支持旧版 MOBI 正文，暂不支持 KF8/AZW3。") }
        guard compression == 1 || compression == 2 else { throw FormatError("不支持这种 MOBI 压缩方式（如 HUFF/CDIC）。") }
        guard encoding == 65001 || encoding == 1252 else { throw FormatError("MOBI 文字编码不受支持。") }
        let flags = version >= 5 && mobiLength >= 228 ? d.be16(h+242) : 0
        var text = [UInt8](); text.reserveCapacity(size)
        for n in 1...textRecords {
            let lo = record[n], high = record[n+1]
            var hi = high
            // Extra record entries follow logical text. A flagged UTF-8 boundary
            // overlap is a duplicate for per-record readers, not extra book text.
            for bit in stride(from: 15, through: 1, by: -1) where flags & (1 << bit) != 0 {
                var marker = false, length = 0, p = hi
                for shift in 0..<4 where p > lo {
                    p -= 1; let byte = d[p]
                    length |= Int(byte & 127) << (7*shift)
                    if byte & 128 != 0 { marker = true; break }
                }
                guard marker, length >= hi-p, length <= hi-lo else { throw corrupt }
                hi -= length
            }
            if flags & 1 != 0 {
                guard hi > lo else { throw corrupt }
                let extra = Int(d[hi-1] & 3) + 1
                guard extra <= hi-lo else { throw corrupt }
                hi -= extra
            }
            guard hi-lo <= 2*maxRecord+16 else { throw corrupt }
            let decoded: [UInt8]
            if compression == 1 { decoded = Array(d[lo..<hi]) }
            else { decoded = try palm(d, lo..<hi, limit: maxRecord) }
            guard decoded.count <= maxRecord, text.count + decoded.count <= size else { throw corrupt }
            text.append(contentsOf: decoded)
        }
        guard text.count == size else { throw corrupt }
        let src: String
        if encoding == 65001 {
            guard let s = String(bytes: text, encoding: .utf8) else { throw FormatError("MOBI 的 UTF-8 正文有误。") }
            src = s
        } else {
            let specials: [UInt32] = [0x20ac,0x81,0x201a,0x192,0x201e,0x2026,0x2020,0x2021,0x2c6,0x2030,0x160,0x2039,0x152,0x8d,0x17d,0x8f,0x90,0x2018,0x2019,0x201c,0x201d,0x2022,0x2013,0x2014,0x2dc,0x2122,0x161,0x203a,0x153,0x9d,0x17e,0x178]
            var u = String.UnicodeScalarView()
            for c in text {
                let value = (128..<160).contains(c) ? specials[Int(c)-128] : UInt32(c)
                if let scalar = UnicodeScalar(value) { u.append(scalar) }
            }
            src = String(u)
        }
        return src.contains("<") ? visibleText(src) : src.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func palm(_ d: Data, _ range: Range<Int>, limit: Int) throws -> [UInt8] {
        var result = [UInt8](), i = range.lowerBound
        let end = range.upperBound, invalid = FormatError("MOBI 的 PalmDOC 数据无效。")
        while i < end {
            let c = Int(d[i]); i += 1
            switch c {
            case 1...8:
                guard i+c <= end, result.count+c <= limit else { throw invalid }
                result.append(contentsOf: d[i..<i+c]); i += c
            case 128...191:
                guard i < end else { throw invalid }
                let packed = ((c & 63) << 8) | Int(d[i]); i += 1
                let back = packed >> 3, n = (packed & 7) + 3
                guard back > 0, back <= result.count, result.count+n <= limit else { throw invalid }
                for _ in 0..<n { let value = result[result.count-back]; result.append(value) }
            case 192...255:
                guard result.count+2 <= limit else { throw invalid }
                result.append(32); result.append(UInt8(c ^ 128))
            default:
                guard result.count < limit else { throw invalid }
                result.append(UInt8(c))
            }
        }
        return result
    }
}
