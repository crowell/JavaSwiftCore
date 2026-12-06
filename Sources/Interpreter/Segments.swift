struct TextSegments {
    let input: Units
    let granularity: String
    let boundaries: [(end: Int, word: Bool)]

    func containing(_ index: Int) -> Int {
        var lo = 0, hi = boundaries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if boundaries[mid].end <= index { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

extension JavaScriptRealm {
    func installSegments() {
        let segments = heap.count, iterator = segments + 1
        appendObject(HeapObject(prototype: prototypes["Object"]))
        appendObject(HeapObject(prototype: prototypes["%IteratorPrototype%"]))
        prototypes["Segments"] = segments; prototypes["SegmentIterator"] = iterator
        heap[segments].hidden("containing", builtin("Segments.prototype.containing"))
        let symbol = PropertyKey.symbol(.wellKnown("iterator"))
        heap[segments].set(symbol, builtin("Segments.prototype.[Symbol.iterator]"))
        heap[segments].nonEnumerable.insert(symbol)
        heap[iterator].hidden("next", builtin("SegmentIterator.prototype.next"))
        setTag(iterator, "Segmenter String Iterator")
    }

    func makeSegments(_ units: Units, granularity: String) -> Value {
        let data = TextSegments(input: units, granularity: granularity,
                                boundaries: HostText.boundaries(units, granularity: granularity))
        return allocate(HeapObject(slots: .init(segments: data), prototype: prototypes["Segments"]))
    }
    func segmentMethod(_ name: String, receiver: Value, argument: Value) throws -> Value {
        guard let id = objectID(receiver), let segments = heap[id].segments else { throw Problem.js("TypeError") }
        let position: Int
        if name.hasPrefix("SegmentIterator.") {
            guard let cursor = heap[id].segmentCursor else { throw Problem.js("TypeError") }
            guard cursor < segments.boundaries.count else { return iteratorResult(.undefined, done: true) }
            position = cursor; heap[id].segmentCursor = cursor + 1
        } else {
            guard heap[id].segmentCursor == nil else { throw Problem.js("TypeError") }
            if name.hasSuffix("[Symbol.iterator]") {
                return allocate(HeapObject(slots: .init(segments: segments, segmentCursor: 0), prototype: prototypes["SegmentIterator"]))
            }
            let index = try numberValue(argument).rounded(.towardZero)
            let value = index.isNaN ? 0 : index
            guard value >= 0 && value < Double(segments.input.count) else { return .undefined }
            position = segments.containing(Int(value))
        }
        let start = position == 0 ? 0 : segments.boundaries[position-1].end
        let entry = segments.boundaries[position]
        var object = HeapObject(prototype: prototypes["Object"])
        object.set(Units("segment".utf16), .string(Units(segments.input[start..<entry.end])))
        object.set(Units("index".utf16), .number(Double(start)))
        object.set(Units("input".utf16), .string(segments.input))
        if segments.granularity == "word" { object.set(Units("isWordLike".utf16), .bool(entry.word)) }
        let value = allocate(object)
        return heap[id].segmentCursor == nil ? value : iteratorResult(value, done: false)
    }
}
