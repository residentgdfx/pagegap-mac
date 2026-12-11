import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@main
enum NavigationTests {
    static func main() throws {
        var assertions = 0
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw Failure(message) }
            assertions += 1
        }
        func index(_ s: String, _ q: String) throws -> ReaderLookup.Occurrences {
            guard let i = ReaderLookup.Occurrences(text: s, term: q) else { throw Failure("unexpected cancellation or empty query") }
            return i
        }
        func offsets(_ text: [Character], _ pattern: [Character]) -> [Int] {
            guard !pattern.isEmpty && text.count >= pattern.count else { return [] }
            return (0...(text.count - pattern.count)).filter { i in
                text[i..<(i + pattern.count)].elementsEqual(pattern)
            }
        }
        let overlap = try index("甲甲甲甲", "甲甲")
        try require(overlap.count == 3, "overlapping terms")
        try require(overlap.adjacent(to: 0, forward: true) == .init(offset: 1, ordinal: 2, wrapped: false), "forward skips current")
        try require(overlap.adjacent(to: 1, forward: false)?.offset == 0, "backwards can find overlapping")
        try require(overlap.adjacent(to: 2, forward: true) == nil, "no default wrapping")
        try require(overlap.adjacent(to: 2, forward: true, wrap: true) == .init(offset: 0, ordinal: 1, wrapped: true), "forward wrap")
        try require(overlap.adjacent(to: 0, forward: false, wrap: true) == .init(offset: 2, ordinal: 3, wrapped: true), "reverse wrap")
        let emoji = "👩🏾‍💻"
        let unicode = try index(emoji + "\r\ne\u{301}甲" + emoji + "甲", "甲")
        try require(unicode.adjacent(to: 0, forward: true)?.offset == 3, "CRLF, emoji and accent each one character")
        try require(unicode.adjacent(to: 3, forward: true)?.offset == 5, "second unicode offset")
        let noSplit = try index(emoji, "👩"); try require(noSplit.count == 0, "do not split a grapheme cluster")
        let cases = try index("AaA", "A"); try require(cases.count == 2, "literal case")
        let none = try index("abc", "eeee"); try require(none.count == 0, "pattern longer than book")
        try require(ReaderLookup.Occurrences(text: "a", term: "") == nil, "empty term")
        var checks = 0
        let cancelled = ReaderLookup.Occurrences(text: String(repeating: "中", count: 20_000), term: "中") {
            checks += 1; return checks >= 3
        }
        try require(cancelled == nil, "superseded run cancels during indexing")
        let nearEnd = try index(String(repeating: "x", count: 126) + "xxq", "xxq")
        try require(nearEnd.adjacent(to: 125, forward: true)?.offset == 126, "block boundary with long term")
        let edges = try index(String(repeating: "x", count: 193), "x")
        for i in [0,1,62,63,64,65,126,127,128,129,191,192] {
            try require(edges.adjacent(to: i, forward: true, wrap: true)?.offset == (i + 1) % 193, "forward block edge \(i)")
            try require(edges.adjacent(to: i, forward: false, wrap: true)?.offset == (i + 192) % 193, "reverse block edge \(i)")
        }
        // Cross-check against a simple scan for random texts/terms and all cursor positions.
        var state: UInt64 = 173
        func rand(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 32) % UInt64(n))
        }
        let alphabet: [Character] = ["甲", "乙", "a", "A", "é", "👩🏾‍💻"]
        for _ in 0..<60 {
            let chars = (0..<(65 + rand(125))).map { _ in alphabet[rand(alphabet.count)] }
            let start = rand(chars.count)
            let term = Array(chars[start..<min(chars.count, start + 1 + rand(4))])
            let expected = offsets(chars, term)
            let result = try index(String(chars), String(term))
            try require(result.count == expected.count, "seeded count")
            for pos in -1...chars.count {
                for forward in [false, true] {
                    let direct = forward ? expected.firstIndex(where: { $0 > pos }) : expected.lastIndex(where: { $0 < pos })
                    for wrap in [false, true] {
                        let target = direct ?? (wrap && !expected.isEmpty ? (forward ? 0 : expected.count - 1) : nil)
                        let hit = target.map { ReaderLookup.Hit(offset: expected[$0], ordinal: $0 + 1, wrapped: direct == nil) }
                        try require(result.adjacent(to: pos, forward: forward, wrap: wrap) == hit, "seeded boundary: \(pos),\(forward),\(wrap)")
                    }
                }
            }
        }
        try require(ReaderLookup.offset("２０．５％", unit: .percent, count: 200) == 41, "fullwidth decimal percent")
        try require(ReaderLookup.offset("29", unit: .percent, count: 100) == 29, "exact integral percentages")
        try require(ReaderLookup.offset("100", unit: .percent, count: 10) == 9, "100 percent is final character")
        try require(ReaderLookup.offset("150", unit: .percent, count: 10) == 9, "above 100 clamps")
        try require(ReaderLookup.offset("-10", unit: .percent, count: 10) == 0, "negative clamps")
        try require(ReaderLookup.offset("0", unit: .percent, count: 1) == 0, "one-character book")
        try require(ReaderLookup.offset("nan", unit: .percent, count: 20) == nil, "reject nan")
        try require(ReaderLookup.offset("inf", unit: .percent, count: 20) == nil, "reject infinity")
        try require(ReaderLookup.offset("2", unit: .character, count: 3) == 1, "one-based character input")
        try require(ReaderLookup.offset("4", unit: .character, count: 3) == nil, "outside book")
        try require(ReaderLookup.offset("0", unit: .character, count: 3) == nil, "not a character number")
        try require(ReaderLookup.offset("2.5", unit: .character, count: 3) == nil, "reject fractional character")
        try require(ReaderLookup.offset("10", unit: .percent, count: 0) == nil, "empty book")
        print("Navigation checks passed: \(assertions) assertions.")
    }
}
