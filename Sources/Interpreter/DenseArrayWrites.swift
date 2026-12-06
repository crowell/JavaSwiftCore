// Regularly spaced writes are common in numeric loops. Keep one strided run and
// record disjoint indices separately, preserving read-after-write semantics.
struct DenseArrayWrites {
    private var start = 0
    private var stride = 1
    private var run: [Double] = []
    private var scattered: [Int:Double] = [:]

    private func position(_ index: Int) -> Int? {
        let delta = index-start
        if stride == 1 { return delta >= 0 ? delta : nil }
        guard delta % stride == 0 else { return nil }
        let i = delta/stride
        return i >= 0 ? i : nil
    }

    subscript(_ index: Int) -> Double? {
        if !run.isEmpty, let i = position(index), i < run.count { return run[i] }
        return scattered.isEmpty ? nil : scattered[index]
    }

    var indexBounds: ClosedRange<Int>? {
        guard !run.isEmpty else { return nil }
        let last = start+(run.count-1)*stride
        var low = min(start,last), high = max(start,last)
        for index in scattered.keys {
            low = min(low,index)
            high = max(high,index)
        }
        return low...high
    }

    func overlaps(_ range: ClosedRange<Int>) -> Bool {
        if !run.isEmpty {
            let last = start+(run.count-1)*stride
            if min(start,last) <= range.upperBound && max(start,last) >= range.lowerBound { return true }
        }
        return scattered.keys.contains(where:range.contains)
    }

    mutating func store(_ value: Double, at index: Int) {
        if run.isEmpty { start = index; run.append(value); return }
        if run.count == 1 && index != start { stride = index-start }
        if let i = position(index) {
            if i < run.count { run[i] = value; return }
            if i == run.count {
                run.append(value)
                if !scattered.isEmpty { scattered.removeValue(forKey:index) }
                return
            }
        }
        scattered[index] = value
    }

    mutating func storeFour(_ v: SIMD4<Double>, at index: Int) {
        if run.isEmpty { start = index }
        if stride == 1 && index == start+run.count && scattered.isEmpty {
            run.append(v[0]); run.append(v[1]); run.append(v[2]); run.append(v[3])
        } else {
            for n in 0..<4 { store(v[n],at:index+n) }
        }
    }

    func forEach(_ body: (Int, Double) -> Void) {
        for (i,value) in run.enumerated() { body(start+i*stride,value) }
        for (i,value) in scattered { body(i,value) }
    }

    func applyWords(to bytes: inout [UInt8], offset: Int, kind: ElementKind) {
        @inline(__always) func write(_ value: Double, _ i: Int, _ target: inout [UInt8]) {
            let bits = kind.bits(ofNumber:value), pos = offset+i*4
            target[pos] = UInt8(truncatingIfNeeded:bits)
            target[pos+1] = UInt8(truncatingIfNeeded:bits >> 8)
            target[pos+2] = UInt8(truncatingIfNeeded:bits >> 16)
            target[pos+3] = UInt8(truncatingIfNeeded:bits >> 24)
        }
        for (n,value) in run.enumerated() { write(value,start+n*stride,&bytes) }
        for (i,value) in scattered { write(value,i,&bytes) }
    }

    func apply(to elements: inout PackedElements) {
        if stride == 1 {
            if !run.isEmpty { elements.write(run,startingAt:start) }
            for (i,value) in scattered { elements[i] = .number(value) }
        } else { forEach { elements[$0] = .number($1) } }
    }
}
