// Snapshots retain Swift array storage so overlapping copies observe the source
// before any destination writes. Both ordinary and shared buffers use the same
// sparse representation for zero-filled ranges.
struct BytePages: Sendable {
    static let width = 4096
    private static let zero = [UInt8](repeating: 0, count: width)
    private var pages: [Int: [UInt8]] = [:]
    private(set) var length: Int
    var residentBytes: Int { pages.count * Self.width }

    init(length: Int) {
        self.length = length
    }

    // Offsets in chunks are relative to the requested range. ArraySlice keeps
    // the original page alive if the source and destination overlap.
    typealias Chunk = (offset: Int, bytes: ArraySlice<UInt8>)
    func chunks(in range: Range<Int>) -> [Chunk] {
        if range.isEmpty { return [] }
        var result: [Chunk] = []
        for (index, page) in pages {
            let base = index * Self.width
            let start = max(base, range.lowerBound), end = min(base + Self.width, range.upperBound)
            if start < end {
                result.append((start - range.lowerBound, page[(start - base)..<(end - base)]))
            }
        }
        return result
    }

    func containsPages(in range: ClosedRange<Int>) -> Bool {
        let first = range.lowerBound/Self.width, last = range.upperBound/Self.width
        guard last-first < pages.count else { return false }
        return (first...last).allSatisfy { pages[$0] != nil }
    }

    mutating func writeResident(_ bits: UInt64, at offset: Int, width: Int) {
        let page = offset/Self.width, inside = offset%Self.width
        // Typed views and pages are both aligned to the element width.
        precondition(inside <= Self.width-width)
        ByteStore.write(&pages[page]!,bits,inside,width,true)
    }

    func isUntouched(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return true }
        return (range.lowerBound/Self.width...(range.upperBound-1)/Self.width).allSatisfy { pages[$0] == nil }
    }

    func page(containing offset: Int) -> [UInt8] {
        pages[offset / Self.width] ?? Self.zero
    }

    func read(at offset: Int) -> UInt8 {
        pages[offset / Self.width]?[offset % Self.width] ?? 0
    }

    func read(at offset: Int, width: Int, little: Bool) -> UInt64 {
        let inside = offset % Self.width
        if width <= Self.width - inside {
            guard let page = pages[offset / Self.width] else { return 0 }
            return ByteStore.read(page,inside,width,little)
        }
        var result: UInt64 = 0
        for i in 0..<width {
            result |= UInt64(read(at:offset+i)) << (8 * (little ? i : width-i-1))
        }
        return result
    }

    mutating func write(_ bits: UInt64, at offset: Int, width: Int, little: Bool, charge: (Int) throws -> Void) throws {
        let first = offset / Self.width, last = (offset + width - 1) / Self.width
        if first == last {
            if pages[first] == nil {
                let storedBits = width < 8 ? bits & ((1 << (8 * width)) - 1) : bits
                guard storedBits != 0 else { return }
                try charge(Self.width)
            }
            ByteStore.write(&pages[first, default: Self.zero],bits,offset % Self.width,width,little)
            return
        }
        var needed = 0
        // A DataView write can touch two pages. Charge both before changing either.
        for index in first...last where pages[index] == nil {
            let a = max(0, index * Self.width - offset)
            let b = min(width, (index + 1) * Self.width - offset)
            for i in a..<b {
                let shift = 8 * (little ? i : width - i - 1)
                if UInt8(truncatingIfNeeded: bits >> shift) != 0 { needed += 1; break }
            }
        }
        if needed > 0 { try charge(needed * Self.width) }
        for i in 0..<width {
            let pos = offset + i, index = pos / Self.width
            let byte = UInt8(truncatingIfNeeded: bits >> (8 * (little ? i : width - i - 1)))
            if byte != 0 || pages[index] != nil { pages[index, default: Self.zero][pos % Self.width] = byte }
        }
    }

    // Prepare a replacement before charging or committing. Absent source pages
    // overwrite destination bytes with zero, including on an overlapping copy.
    mutating func replace(_ range: Range<Int>, chunks: [Chunk], credit: Int = 0, charge: (Int) throws -> Void) throws {
        guard !range.isEmpty else { return }
        var next = pages
        for (index, page) in pages {
            let base = index * Self.width
            let a = max(range.lowerBound - base, 0), b = min(range.upperBound - base, Self.width)
            if a >= b { continue }
            if a == 0 && b == Self.width { next[index] = nil }
            else {
                var kept = page
                kept.replaceSubrange(a..<b, with: Self.zero[0..<(b-a)])
                next[index] = kept.contains(where: { $0 != 0 }) ? kept : nil
            }
        }
        for (offset, chunk) in chunks {
            var consumed = 0
            while consumed < chunk.count {
                let pos = range.lowerBound + offset + consumed
                let index = pos / Self.width, inside = pos % Self.width
                let count = min(Self.width - inside, chunk.count - consumed)
                let start = chunk.startIndex + consumed
                let piece = chunk[start..<(start + count)]
                if piece.contains(where: { $0 != 0 }) {
                    next[index, default: Self.zero].replaceSubrange(inside..<(inside+count), with: piece)
                }
                consumed += count
            }
        }
        let growth = (next.count - pages.count) * Self.width - credit
        if growth != 0 { try charge(growth) }
        pages = next
    }

    mutating func resize(_ size: Int) {
        if size < length {
            let boundary = size / Self.width, remainder = size % Self.width
            pages = pages.filter { $0.key < boundary || $0.key == boundary && remainder != 0 }
            if remainder != 0, pages[boundary] != nil {
                pages[boundary]?.replaceSubrange(remainder..<Self.width, with: Self.zero[remainder...])
            }
        }
        length = size
    }
}

final class PagedBytes {
    typealias Chunk = BytePages.Chunk
    static let width = BytePages.width
    private weak var owner: JavaScriptRealm?
    private var storage: BytePages
    var length: Int { storage.length }
    var residentBytes: Int { storage.residentBytes }

    init(length: Int, owner: JavaScriptRealm) {
        self.owner = owner
        storage = BytePages(length:length)
    }
    private func charge(_ delta: Int) throws {
        if delta > 0 { try owner?.reserveBytes(delta) }
        else { owner?.releaseBytes(-delta) }
    }
    func chunks(in range: Range<Int>) -> [Chunk] { storage.chunks(in:range) }
    func containsPages(in range: ClosedRange<Int>) -> Bool { storage.containsPages(in:range) }
    func writeResident(_ bits: UInt64, at offset: Int, width: Int) { storage.writeResident(bits,at:offset,width:width) }

    func isUntouched(_ range: Range<Int>) -> Bool { storage.isUntouched(range) }
    func page(containing offset: Int) -> [UInt8] { storage.page(containing:offset) }
    func read(at offset: Int, width: Int, little: Bool) -> UInt64 {
        storage.read(at:offset,width:width,little:little)
    }
    func write(_ bits: UInt64, at offset: Int, width: Int, little: Bool) throws {
        try storage.write(bits,at:offset,width:width,little:little,charge:charge)
    }
    func replace(_ range: Range<Int>, chunks: [Chunk], credit: Int = 0) throws {
        try storage.replace(range,chunks:chunks,credit:credit,charge:charge)
    }
    func resize(_ size: Int) {
        let old = residentBytes
        storage.resize(size)
        owner?.releaseBytes(old - residentBytes)
    }
}
