import Foundation
import CoreFoundation

struct ReaderPage: Equatable {
    // Offset in extended grapheme clusters (Swift Character), not bytes or UTF-16 units.
    let offset: Int
    let text: String
}

enum ReaderTextError: LocalizedError {
    case unreadableEncoding
    case notPlainText

    var errorDescription: String? {
        switch self {
        case .unreadableEncoding: return "无法无损解码。请把小说另存为 UTF-8 格式的 TXT 文件后再打开。"
        case .notPlainText: return "文件含有二进制控制字符。请打开纯文本 TXT 文件。"
        }
    }
}

public struct Chapter {
    public let title: String
    public let offset: Int
    public init(title: String, offset: Int) { self.title = title; self.offset = offset }
}

public enum ReaderCore {
    private static let heading = try! NSRegularExpression(
        pattern: #"^(?:第\s*[零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟０-９0-9]+\s*[章节回卷部篇集]|(?:序章|终章|尾声|楔子|后记|番外)(?:$|[\s：:·、-])|chapter\s+[0-9ivxlcdm]+\b)"#,
        options: [.caseInsensitive]
    )

    /// Find common standalone Chinese/English chapter headers and retain source offsets.
    public static func chapters(in text: String) -> [Chapter] {
        var result: [Chapter] = []
        var offset = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let length = line.count
            if (1...100).contains(length) {
                let title = String(line).trimmingCharacters(in: .whitespaces)
                let nsRange = NSRange(title.startIndex..<title.endIndex, in: title)
                if heading.firstMatch(in: title, range: nsRange) != nil {
                    result.append(Chapter(title: title, offset: offset))
                }
            }
            offset += length + 1
        }
        return result
    }

    public static func decode(_ data: Data) throws -> String {
        let decoded: String
        // Test the longer BOMs first; UTF-32 LE also starts with FF FE.
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            throw ReaderTextError.unreadableEncoding
        } else if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            guard let s = String(data: data.dropFirst(3), encoding: .utf8) else {
                throw ReaderTextError.unreadableEncoding
            }
            decoded = s
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let littleEndian = data.first == 0xFF
            let payload = data.dropFirst(2)
            guard payload.count % 2 == 0 else { throw ReaderTextError.unreadableEncoding }
            var it = payload.makeIterator()
            var units = [UInt16]()
            units.reserveCapacity(payload.count / 2)
            while let byteA = it.next(), let byteB = it.next() {
                let a = UInt16(byteA), b = UInt16(byteB)
                units.append(littleEndian ? a | (b << 8) : (a << 8) | b)
            }
            let s = String(decoding: units, as: UTF16.self)
            // String(decoding:) repairs invalid surrogate sequences; never silently do so.
            guard units.elementsEqual(s.utf16) else { throw ReaderTextError.unreadableEncoding }
            decoded = s
        } else if let s = String(data: data, encoding: .utf8) {
            decoded = s
        } else {
            // Apple's converter covers common Windows Chinese GBK/GB18030 text.
            let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            guard let s = String(data: data, encoding: gb),
                  let roundTrip = s.data(using: gb, allowLossyConversion: false),
                  roundTrip == data else { throw ReaderTextError.unreadableEncoding }
            decoded = s
        }
        guard decoded.unicodeScalars.allSatisfy({ scalar in
            let v = scalar.value
            return (v >= 0x20 && v != 0x7F) || v == 9 || v == 10 || v == 12 || v == 13
        }) else { throw ReaderTextError.notPlainText }
        return decoded
    }

    /// Pure, deterministic soft page breaking. The joined pages reproduce the input
    /// exactly. Stops prefer paragraphs, sentences, then word boundaries, but only
    /// in the latter half of a page, to avoid repeatedly underfilling the overlay.
    static func paginate(_ text: String, limit: Int) -> [ReaderPage] {
        guard !text.isEmpty else { return [] }
        let width = max(1, limit)
        let softStart = max(1, width / 2)
        let stops: Set<Character> = ["。", "！", "？", "；", "，", ".", "!", "?", ";", ",", "、", "…"]
        var pages: [ReaderPage] = []
        var cursor = text.startIndex, offset = 0
        while cursor != text.endIndex {
            var probe = cursor, size = 0
            var paragraph: (String.Index, Int)?
            var sentence: (String.Index, Int)?
            var word: (String.Index, Int)?
            while probe < text.endIndex && size < width {
                let ch = text[probe]
                text.formIndex(after: &probe)
                size += 1
                if size >= softStart {
                    if ch.isNewline { paragraph = (probe, size) }
                    else if stops.contains(ch) { sentence = (probe, size) }
                    else if ch.isWhitespace { word = (probe, size) }
                }
            }
            let (end, length) = probe == text.endIndex
                ? (probe, size) : (paragraph ?? sentence ?? word ?? (probe, size))
            pages.append(ReaderPage(offset: offset, text: String(text[cursor..<end])))
            cursor = end
            offset += length
        }
        return pages
    }

    /// Restore the page containing a saved *content offset* after changing page size.
    static func pageIndex(containing offset: Int, in pages: [ReaderPage]) -> Int? {
        guard !pages.isEmpty else { return nil }
        var lo = 0, hi = pages.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if pages[mid].offset <= max(0, offset) { lo = mid + 1 }
            else { hi = mid }
        }
        return max(0, lo - 1)
    }
}
