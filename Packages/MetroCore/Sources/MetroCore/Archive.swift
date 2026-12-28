import Compression
import Foundation

/// Read-only ZIP reader for GTFS archives (stored and deflate entries, no ZIP64).
public struct ZipArchive {
    struct Entry { let method: Int, compressed: Int, uncompressed: Int, offset: Int }
    private let data: Data
    private(set) var entries: [String: Entry] = [:]
    static let maxEntrySize = 400_000_000

    public init(_ data: Data) throws {
        self.data = data.startIndex == 0 ? data : Data(data)
        let d = self.data
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard d.count >= 22 else { throw FeedError.malformed("zip too short") }
        var eocd = d.count - 22
        let floor = max(0, d.count - 22 - 65_535)
        while eocd >= floor, u32(eocd) != 0x0605_4b50 { eocd -= 1 }
        guard eocd >= floor else { throw FeedError.malformed("zip directory missing") }
        var p = u32(eocd + 16)
        for _ in 0..<u16(eocd + 10) {
            guard p + 46 <= d.count, u32(p) == 0x0201_4b50 else { throw FeedError.malformed("zip directory") }
            let n = u16(p + 28)
            guard p + 46 + n <= d.count else { throw FeedError.malformed("zip name") }
            let name = String(decoding: d[(p + 46)..<(p + 46 + n)], as: UTF8.self)
            entries[name] = Entry(method: u16(p + 10), compressed: u32(p + 20), uncompressed: u32(p + 24), offset: u32(p + 42))
            p += 46 + n + u16(p + 30) + u16(p + 32)
        }
    }

    public func contents(of name: String) throws -> Data {
        guard let e = entries[name] else { throw FeedError.malformed("missing \(name)") }
        guard e.uncompressed <= Self.maxEntrySize, e.offset + 30 <= data.count else { throw FeedError.malformed(name) }
        let nameLen = Int(data[e.offset + 26]) | Int(data[e.offset + 27]) << 8
        let extraLen = Int(data[e.offset + 28]) | Int(data[e.offset + 29]) << 8
        let start = e.offset + 30 + nameLen + extraLen
        guard start + e.compressed <= data.count else { throw FeedError.malformed(name) }
        let body = data[start..<(start + e.compressed)]
        if e.method == 0 { return Data(body) }
        guard e.method == 8 else { throw FeedError.malformed("compression method") }
        if e.uncompressed == 0 { return Data() }
        var out = Data(count: e.uncompressed)
        let written = out.withUnsafeMutableBytes { dst in
            body.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, e.uncompressed,
                                          src.bindMemory(to: UInt8.self).baseAddress!, e.compressed, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == e.uncompressed else { throw FeedError.malformed("inflate \(name)") }
        return out
    }
}

/// Byte-level CSV scanner. Rows expose only the requested columns, decoded on demand.
public enum CSV {
    public struct Row {
        let base: UnsafePointer<UInt8>
        let fields: [(start: Int, end: Int, quoted: Bool)]
        let map: [Int]
        public subscript(_ i: Int) -> String {
            let c = map[i]
            guard c >= 0, c < fields.count else { return "" }
            return CSV.text(base, fields[c])
        }
        public func double(_ i: Int) -> Double? { Double(self[i].trimmingCharacters(in: .whitespaces)) }
    }

    static func text(_ base: UnsafePointer<UInt8>, _ f: (start: Int, end: Int, quoted: Bool)) -> String {
        let s = String(decoding: UnsafeBufferPointer(start: base + f.start, count: f.end - f.start), as: UTF8.self)
        return f.quoted ? s.replacingOccurrences(of: "\"\"", with: "\"") : s
    }

    public static func forEach(_ data: Data, columns: [String], _ body: (Row) throws -> Void) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let n = raw.count
            var i = n >= 3 && base[0] == 0xEF && base[1] == 0xBB && base[2] == 0xBF ? 3 : 0
            var map: [Int]?
            var fields: [(start: Int, end: Int, quoted: Bool)] = []
            while i < n {
                fields.removeAll(keepingCapacity: true)
                var endOfRow = false
                while !endOfRow {
                    if i < n, base[i] == 0x22 {
                        let s = i + 1
                        i = s
                        while i < n {
                            if base[i] == 0x22 { if i + 1 < n, base[i + 1] == 0x22 { i += 2; continue }; break }
                            i += 1
                        }
                        fields.append((s, i, true))
                        while i < n, base[i] != 0x2C, base[i] != 0x0A { i += 1 }
                    } else {
                        let s = i
                        while i < n, base[i] != 0x2C, base[i] != 0x0A { i += 1 }
                        var e = i
                        if e > s, base[e - 1] == 0x0D { e -= 1 }
                        fields.append((s, e, false))
                    }
                    endOfRow = i >= n || base[i] == 0x0A
                    i += 1
                }
                if fields.count == 1, fields[0].start == fields[0].end { continue }
                if let map {
                    try body(Row(base: base, fields: fields, map: map))
                } else {
                    let header = fields.map { text(base, $0).trimmingCharacters(in: .whitespaces) }
                    map = columns.map { header.firstIndex(of: $0) ?? -1 }
                }
            }
        }
    }
}
