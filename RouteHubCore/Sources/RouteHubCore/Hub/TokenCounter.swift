import Foundation
import HeapModule
import MCP

/// Count one agent-facing MCP exchange in a common encoding. The JSON-RPC envelope,
/// progress tokens and vendor usage reports are outside the measured payload.
struct TrafficTokens: Sendable {
    typealias Counts = (request: Int?, response: Int?)
    let request: Data?
    private var response: Data?
    private var originalSize: Int?

    var uncompressedSize: Int { originalSize ?? size }

    mutating func compressResponse() {
        guard let response, response.count >= 64 << 10, originalSize == nil,
            let smaller = try? (response as NSData).compressed(using: .lz4),
            smaller.length < response.count
        else { return }
        originalSize = size
        self.response = smaller as Data
    }

    var size: Int { (request?.count ?? 0) + (response?.count ?? 0) }

    init(name: String, arguments: [String: Value]?, result: CallTool.Result?, error: MCPError?) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        request = try? encoder.encode(CallTool.Parameters(name: name, arguments: arguments))
        if var result {
            result.meta = nil
            response = try? encoder.encode(result)
        } else {
            response = error.flatMap { try? encoder.encode($0) }
        }
    }

    func measure() -> Counts {
        func count(_ bytes: Data) -> Int? {
            CL100K.shared?.count(String(decoding: bytes, as: UTF8.self))
        }
        if originalSize != nil, let response {
            let raw = try? (response as NSData).decompressed(using: .lz4)
            return (request.flatMap(count), raw.map { $0 as Data }.flatMap(count))
        }
        return (request.flatMap(count), response.flatMap(count))
    }
}

/// Count ordinary text with tiktoken's cl100k_base vocabulary. No special tokens,
/// network fetches, or caches of the user's text. The bundled ranks are loaded once.
struct CL100K: Sendable {
    static let shared = CL100K()
    private let pattern: NSRegularExpression
    private let ranks: [Data: Int]

    private init?() {
        // From tiktoken_ext/openai_public.py (see THIRD_PARTY_NOTICES.md).
        let expression = #"'(?i:[sdmt]|ll|ve|re)|[^\r\n\p{L}\p{N}]?+\p{L}++|\p{N}{1,3}+| ?[^\s\p{L}\p{N}]++[\r\n]*+|\s++$|\s*[\r\n]|\s+(?!\S)|\s"#
        guard let pattern = try? NSRegularExpression(pattern: expression),
            let url = Bundle.module.url(forResource: "cl100k_base", withExtension: "tiktoken"),
            let file = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        self.pattern = pattern
        var ranks: [Data: Int] = [:]
        ranks.reserveCapacity(100_256)
        for line in file.split(separator: "\n") {
            guard let space = line.firstIndex(of: " "),
                let bytes = Data(base64Encoded: String(line[..<space])),
                let rank = Int(line[line.index(after: space)...])
            else { return nil }
            ranks[bytes] = rank
        }
        guard ranks.count == 100_256 else { return nil }
        self.ranks = ranks
    }

    func count(_ text: String) -> Int {
        let source = text as NSString
        var count = 0
        pattern.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, _ in
            guard let range = match?.range else { return }
            let bytes = Data(source.substring(with: range).utf8)
            count += pieceCount(bytes)
        }
        return count
    }

    private struct Merge: Comparable {
        let rank: Int
        let start: Int
        let end: Int

        static func < (a: Self, b: Self) -> Bool {
            a.rank == b.rank ? a.start < b.start : a.rank < b.rank
        }
    }

    /// Begin with one token per byte. Combine the lowest-ranked adjacent pair,
    /// leftmost first on ties. Only its two neighbors need new candidates.
    private func pieceCount(_ bytes: Data) -> Int {
        let size = bytes.count
        if size == 1 || ranks[bytes] != nil { return 1 }
        var previous = Array(-1..<size)
        var next = Array(1...size)
        var pairs = Heap<Merge>()
        func consider(_ start: Int) {
            guard start >= 0, next[start] < size else { return }
            let end = next[next[start]]
            if let rank = ranks[bytes[start..<end]] {
                pairs.insert(Merge(rank: rank, start: start, end: end))
            }
        }
        for index in 0..<(size - 1) { consider(index) }
        var count = size
        while let pair = pairs.popMin() {
            let left = pair.start
            let right = next[left]
            // Discard stale pairs after one of their parts was merged.
            guard right < size, next[right] == pair.end else { continue }
            next[left] = pair.end
            next[right] = size
            previous[pair.end] = left
            count -= 1
            consider(previous[left])
            consider(left)
        }
        return count
    }
}
