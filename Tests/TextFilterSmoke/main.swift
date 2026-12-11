import Foundation

@main
struct FilterSmoke {
    static func main() throws {
        var count = 0
        func expect(_ description: String, _ f: () throws -> Bool) throws {
            guard try f() else { fatalError(description) }
            count += 1
        }
        func rejects(_ body: () throws -> Void) -> Bool {
            do { try body(); return false } catch { return true }
        }
        try expect("literal metacharacters") { try ReaderTextFilter.apply("前[荐]中!后[荐]", pattern: "[荐]", regularExpression: false) == "前中!后" }
        try expect("no match literal") { try ReaderTextFilter.apply("广告?", pattern: ".", regularExpression: false) == "广告?" }
        try expect("regex removes digits") { try ReaderTextFilter.apply("节12：B7。", pattern: "[0-9]+", regularExpression: true) == "节：B。" }
        try expect("literal does not fold case") { try ReaderTextFilter.apply("AaA", pattern: "A", regularExpression: false) == "a" }
        try expect("explicit regex flag allows fold") { try ReaderTextFilter.apply("AaA", pattern: "(?i)a", regularExpression: true) == "" }
        try expect("zero-width match ignored") { try ReaderTextFilter.apply("abc", pattern: "^", regularExpression: true) == "abc" }
        try expect("Unicode ranges preserve surrounding emoji") { try ReaderTextFilter.apply("👩🏽‍💻[广告]✨", pattern: "[广告]", regularExpression: false) == "👩🏽‍💻✨" }
        try expect("empty text handled") { try ReaderTextFilter.apply("", pattern: ".", regularExpression: true) == "" }
        try expect("CRLF preserved outside matching lines") {
            let out = try ReaderTextFilter.transform("甲\r\n推广推广\r\n乙\n推广\n丙", pattern: "推广", regularExpression: false, wholeLines: true)
            return out.text == "甲\r\n乙\n丙" && out.matchCount == 3
        }
        try expect("multiline match expands each touched line") {
            let out = try ReaderTextFilter.transform("a\nbb\ncc\nd", pattern: "b\\nc", regularExpression: true, wholeLines: true)
            return out.text == "a\nd" && out.matchCount == 1
        }
        try expect("entire last unterminated line removed") {
            try ReaderTextFilter.transform("a\nbad", pattern: "ad", regularExpression: false, wholeLines: true).text == "a\n"
        }
        try expect("overlapping line targets counted but applied only once") {
            let out = try ReaderTextFilter.transform("off off\nnext", pattern: "off", regularExpression: false, wholeLines: true)
            return out.text == "next" && out.matchCount == 2
        }
        try expect("malformed regex rejected") { rejects { try ReaderTextFilter.validate("[", regularExpression: true) } }
        try expect("empty pattern rejected") { rejects { try ReaderTextFilter.validate("", regularExpression: false) } }
        try expect("too-long rule rejected") { rejects { try ReaderTextFilter.validate(String(repeating: "a", count: 513), regularExpression: false) } }
        try expect("large text rejected before scanning") { rejects { _ = try ReaderTextFilter.transform(String(repeating: "x", count: 4_000_001), pattern: "absent", regularExpression: false) } }
        print("ReaderTextFilter: \(count) checks passed")
    }
}
