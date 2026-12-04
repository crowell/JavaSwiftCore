// JavaScript comparators can throw or record their arguments, so the order of
// comparisons is observable. JSC uses Powersort with two different merge modes.
func jsStableSort<Element>(_ values: inout [Element], galloping: Bool,
                           precedes: (Element, Element) throws -> Bool) rethrows {
    let count = values.count
    guard count > 1 else { return }

    func insert(_ start: Int, sortedEnd: Int, end: Int) throws {
        for i in sortedEnd..<end {
            let pivot = values[i]
            var low = start, high = i
            while low < high {
                let middle = low + (high - low) / 2
                if try precedes(pivot, values[middle]) { high = middle }
                else { low = middle + 1 }
            }
            for j in (low..<i).reversed() { values[j+1] = values[j] }
            values[low] = pivot
        }
    }

    if count < 8 { try insert(0, sortedEnd:1, end:count); return }

    func runEnd(from start: Int) throws -> Int {
        var end = start + 1
        guard end < count else { return end }
        let descending = try precedes(values[end], values[start])
        end += 1
        while end < count {
            if try precedes(values[end], values[end-1]) != descending { break }
            end += 1
        }
        if descending { values[start..<end].reverse() }
        if end - start <= 8 {
            let extended = min(start + 64, count)
            try insert(start, sortedEnd:end, end:extended)
            end = extended
        }
        while end < count {
            if try precedes(values[end], values[end-1]) { break }
            end += 1
        }
        return end
    }

    // Exponential search from the hinted end, followed by binary search.
    func boundary(_ range: Range<Int>, hint: Int, before: (Element) throws -> Bool) throws -> Int {
        var last = 0, offset = 1, low: Int, high: Int
        if try before(values[hint]) {
            let limit = range.upperBound - hint
            while offset < limit {
                if try !before(values[hint + offset]) { break }
                last = offset
                offset = min(2 * offset + 1, limit)
            }
            low = hint + last + 1
            high = hint + offset
        } else {
            let limit = hint - range.lowerBound + 1
            while offset < limit {
                if try before(values[hint - offset]) { break }
                last = offset
                offset = min(2 * offset + 1, limit)
            }
            low = hint - offset + 1
            high = hint - last
        }
        while low < high {
            let middle = low + (high - low) / 2
            if try before(values[middle]) { low = middle + 1 }
            else { high = middle }
        }
        return low
    }

    var threshold = 7
    func merge(start: Int, middle: Int, end: Int) throws {
        var left = start, right = middle, last = end
        if galloping {
            left = try boundary(start..<middle, hint:start) { try !precedes(values[middle], $0) }
            if left == middle { return }
            last = try boundary(middle..<end, hint:end-1) { try precedes($0, values[middle-1]) }
        }
        let first = left
        var merged: [Element] = []
        merged.reserveCapacity(last - first)
        while left < middle && right < last {
            var leftWins = 0, rightWins = 0
            while left < middle && right < last {
                if try precedes(values[right], values[left]) {
                    merged.append(values[right]); right += 1
                    rightWins += 1; leftWins = 0
                } else {
                    merged.append(values[left]); left += 1
                    leftWins += 1; rightWins = 0
                }
                if galloping && max(leftWins, rightWins) >= threshold { break }
            }
            if !galloping || max(leftWins, rightWins) < threshold { break }
            threshold += 1
            repeat {
                threshold = max(1, threshold - 1)
                guard left < middle && right < last else { break }
                let leftEnd = try boundary(left..<middle, hint:left) { try !precedes(values[right], $0) }
                leftWins = leftEnd - left
                merged.append(contentsOf:values[left..<leftEnd]); left = leftEnd
                merged.append(values[right]); right += 1
                guard left < middle && right < last else { break }
                let rightEnd = try boundary(right..<last, hint:right) { try precedes($0, values[left]) }
                rightWins = rightEnd - right
                merged.append(contentsOf:values[right..<rightEnd]); right = rightEnd
                merged.append(values[left]); left += 1
            } while left < middle && right < last && max(leftWins, rightWins) >= 7
            if left < middle && right < last { threshold += 1 }
        }
        merged.append(contentsOf:values[left..<middle])
        merged.append(contentsOf:values[right..<last])
        values.replaceSubrange(first..<last, with:merged)
    }

    func power(_ left: Int, _ middle: Int, _ end: Int) -> Int {
        func midpointFraction(_ sum: Int) -> UInt64 {
            let n = UInt64(sum)
            return UInt64(count).dividingFullWidth((high:n >> 2, low:n << 62)).quotient
        }
        let a = midpointFraction(left + middle)
        let b = midpointFraction(middle + end)
        return (a ^ b).leadingZeroBitCount
    }
    var pending: [(start: Int, power: Int)] = []
    var start = 0, end = try runEnd(from:0)
    while end < count {
        let next = try runEnd(from:end)
        let level = power(start, end, next)
        while let prior = pending.last, prior.power > level {
            pending.removeLast()
            try merge(start:prior.start, middle:start, end:end)
            start = prior.start
        }
        pending.append((start, level))
        start = end
        end = next
    }
    while let prior = pending.popLast() {
        try merge(start:prior.start, middle:start, end:end)
        start = prior.start
    }
}

extension JavaScriptRealm {
    func sortPrecedes(_ comparator: Value, _ a: Value, _ b: Value) throws -> Bool {
        let result = try invokeCallback(comparator, receiver:.undefined, arguments:[a,b])
        if case .bool(let value) = result { return !value }
        return try numberValue(result) < 0
    }
}
