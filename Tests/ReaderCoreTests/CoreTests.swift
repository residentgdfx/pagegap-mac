import Foundation

// Standalone suite: swiftc ReaderCore.swift CoreTests.swift -o core-tests && ./core-tests
private struct Failed: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}
private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failed(message) }
}
private func checkRejected(_ data: Data, _ label: String) throws {
    do { _ = try ReaderCore.decode(data) }
    catch is ReaderTextError { return }
    throw Failed("\(label) was unexpectedly accepted")
}

@main
enum CoreTests {
    static func main() throws {
        var passed = 0
        func test(_ name: String, _ body: () throws -> Void) throws {
            try body()
            passed += 1
            print("PASS \(name)")
        }

        try test("UTF-8 Chinese, emoji, BOM, empty") {
            let sample = "第十章\r\n窗外有风。🙂"
            try check(try ReaderCore.decode(Data(sample.utf8)) == sample, "plain UTF-8")
            try check(try ReaderCore.decode(Data([0xEF,0xBB,0xBF]) + Data(sample.utf8)) == sample, "UTF-8 BOM")
            try check(try ReaderCore.decode(Data()) == "", "empty")
            try check(try ReaderCore.decode(Data([0xEF,0xBB,0xBF])) == "", "BOM only")
        }
        try test("UTF-16 LE/BE BOM and supplementary pair") {
            let sample = "读📚e\u{301}"
            for little in [false, true] {
                var file = Data(little ? [0xFF,0xFE] : [0xFE,0xFF])
                for c in sample.utf16 {
                    let low = UInt8(truncatingIfNeeded:c), high = UInt8(truncatingIfNeeded:c >> 8)
                    file.append(contentsOf:little ? [low,high] : [high,low])
                }
                try check(try ReaderCore.decode(file) == sample, "endian variant mismatch")
            }
        }
        try test("GB18030 four-byte character and common GBK subset") {
            let bytes = Data([0xD6,0xD0,0xCE,0xC4,0x95,0x32,0x82,0x36])
            try check(try ReaderCore.decode(bytes) == "中文𠀀", "GB18030 four-byte character")
            try check(try ReaderCore.decode(Data([0xCA,0xF7,0xC9,0xCF,0xD3,0xD0,0xB7,0xE7])) == "树上有风", "GBK text")
        }
        try test("reject malformed, binary and unsupported BOM rather than mojibake") {
            let invalid: [[UInt8]] = [[0xEF,0xBB,0xBF,0xFF], [0xFF,0xFE,0x61],
                                 [0xFF,0xFE,0x00,0xD8], [0xFE,0xFF,0xDC,0x00],
                                 [0xFF,0xFE,0x00,0x00,0x61,0x00,0x00,0x00],
                                 [0x00,0x00,0xFE,0xFF], [0x61,0x00,0x62],
                                 [0xCA], [0x1B,0x41], [0x41,0x7F]]
            for bytes in invalid {
                try checkRejected(Data(bytes), String(describing:bytes))
            }
        }
        try test("no grapheme split, dropped spaces or discontinuous bookmark offsets") {
            let samples = ["", "a", "😀👩🏽‍🚀🇨🇳e\u{301}𠀀", "   \n\n\r\n",
                           "\n 春风\r\n又绿  江南岸。\n\n明月何时照我还？   ",
                           String(repeating:"甲乙",count:1024) + "，",
                           "Well—this is a long document, with punctuation and a semicolon; fine."]
            for text in samples {
                for n in [-99, 0, 1, 2, 3, 4, 7, 11, 40, 64, 201, Int.max] {
                    let pages = ReaderCore.paginate(text, limit:n)
                    try check(pages.map(\.text).joined() == text, "lossless reconstruction; \(n)")
                    try check(text.isEmpty == pages.isEmpty, "empty handling")
                    var offset = 0
                    for (i, page) in pages.enumerated() {
                        try check(page.offset == offset && !page.text.isEmpty, "offset \(i)")
                        try check(page.text.count <= max(1,n), "max length")
                        try check(ReaderCore.pageIndex(containing: offset, in: pages) == i, "page start")
                        offset += page.text.count
                    }
                    try check(offset == text.count, "character count")
                }
            }
        }
        try test("prefers late line / sentence / space boundaries; avoids very short pages") {
            try check(ReaderCore.paginate("甲乙丙\n丁。戊己庚辛",limit:7).first?.text == "甲乙丙\n", "paragraph > sentence")
            try check(ReaderCore.paginate("甲乙丙。丁 戊己庚辛",limit:7).first?.text == "甲乙丙。", "sentence > word")
            try check(ReaderCore.paginate("abc defghij",limit:6).first?.text == "abc ", "split at a word")
            try check(ReaderCore.paginate("\n甲乙丙丁戊己庚辛壬",limit:6).first?.text == "\n甲乙丙丁戊", "ignore tiny leading delimiter")
        }
        try test("offset remains on the same passage after resize") {
            let text = String(repeating:"晨风惊起三两只白鸟。午后窗外开始飘雨。", count:40)
            let a = ReaderCore.paginate(text,limit:11), b = ReaderCore.paginate(text,limit:29)
            for old in a {
                guard let i = ReaderCore.pageIndex(containing:old.offset, in:b) else { throw Failed("missing page") }
                try check(b[i].offset <= old.offset && old.offset < b[i].offset + b[i].text.count, "reflowed anchor")
            }
            try check(ReaderCore.pageIndex(containing:-4,in:b) == 0, "negative anchor")
            try check(ReaderCore.pageIndex(containing:Int.max,in:b) == b.count-1, "anchor beyond EOF")
            try check(ReaderCore.pageIndex(containing:10,in:[]) == nil, "no pages")
        }
        try test("chapter menu anchors Chinese and English headings after mixed line endings") {
            let prefix = "藏书👩🏽‍🚀\r\n他在第一章见过她。\n"
            let chinese = "第一章 夜班列车"
            let next = "\r\n有一封信。\n"
            let english = "Chapter IV: The Crossing"
            let text = prefix + chinese + next + english + "\n后记：明天见"
            let chapters = ReaderCore.chapters(in: text)
            try check(chapters.map(\.title) == [chinese, english, "后记：明天见"], "chapter names")
            try check(chapters.map(\.offset) == [prefix.count, (prefix+chinese+next).count,
                                                  (prefix+chinese+next+english+"\n").count], "chapter anchors")
            try check(ReaderCore.chapters(in: "普通段落没有标题").isEmpty, "no false chapter")
        }
        print("\(passed) core test groups passed")
    }
}
