public struct IteratorProposalMethods: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let chunking = Self(rawValue: 1)
    public static let includes = Self(rawValue: 2)
    public static let join = Self(rawValue: 4)

    public static func shellOption(_ argument: String) -> Self? {
        switch argument {
        case "--useIteratorChunking": .chunking
        case "--useIteratorIncludes": .includes
        case "--useIteratorJoin": .join
        default: nil
        }
    }
}

extension JavaScriptRealm {
    func installIteratorProposals(_ methods: IteratorProposalMethods) {
        guard let proto = prototypes["Iterator"] else { return }
        for (option, name): (IteratorProposalMethods, String) in [(.chunking,"chunks"), (.chunking,"windows"), (.includes,"includes"), (.join,"join")] where methods.contains(option) {
            heap[proto].hidden(name, builtin("Iterator.prototype." + name))
        }
    }

    func groupedIterator(_ method: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let name = "Iterator.prototype." + method
        let size = try numberValue(args.first ?? .undefined).rounded(.towardZero)
        guard !size.isNaN else { throw rangeError(name + " requires that first argument not be NaN.") }
        guard (1...4_294_967_295).contains(size) else {
            throw rangeError(name + " requires that first argument be between 1 and 2**32 - 1.")
        }
        let sliding = method == "windows"
        var partial = !sliding
        if sliding, args.count > 1, !args[1].same(.null), !args[1].same(.undefined) {
            let mode = args[1]
            partial = mode.same(.string(Units("allow-partial".utf16)))
            guard partial || mode.same(.string(Units("only-full".utf16))) else {
                throw typeError(name + " requires that second argument be \"only-full\" or \"allow-partial\".")
            }
        }
        return try helperObject(IteratorHelper(.groups(size:Int(size),sliding:sliding,partial:partial), outer:directIterator(receiver)))
    }

    func nextGroup(_ helper: IteratorHelper, outer: Iteration, size: Int, sliding: Bool, partial: Bool) throws -> Value? {
        guard !outer.done else { return nil }
        // Once a complete window has been emitted, the next window needs one more element.
        if helper.buffer.count == size {
            if sliding { helper.buffer.removeFirst() }
            else { helper.buffer.removeAll(keepingCapacity:true) }
        }
        while helper.buffer.count < size {
            guard let value = try next(outer) else {
                // The partial option emits a single window only when the source was too short for a full one.
                if partial && !helper.buffer.isEmpty && (!sliding || helper.index == 0) { return makeArray(helper.buffer) }
                return nil
            }
            guard helper.buffer.count < 1_048_576 else { throw Problem.limit("iterator result size") }
            helper.buffer.append(value)
        }
        helper.index = 1
        return makeArray(helper.buffer)
    }

    func iteratorJoin(_ receiver: Value, separator: Value) throws -> Value {
        let delimiter: Units
        do { delimiter = try separator.same(.undefined) ? [44] : textValue(separator) }
        catch {
            _ = try? close(Iteration(source:.protocolIterator(receiver,.undefined)))
            throw error
        }
        let it = try directIterator(receiver)
        var result = Units()
        var first = true
        while let item = try next(it) {
            if item.same(.undefined) || item.same(.null) { continue }
            let part: Units
            do { part = try textValue(item) }
            catch { _ = try? close(it); throw error }
            let extra = part.count + (first ? 0 : delimiter.count)
            guard extra <= stringUnitLimit - result.count else { throw Problem.limit("joined string size") }
            if !first { result += delimiter }
            result += part
            first = false
        }
        return .string(result)
    }

    func iteratorIncludes(_ receiver: Value, search: Value, skip: Value) throws -> Value {
        var count = 0.0
        if !skip.same(.undefined) {
            let message = "Iterator.prototype.includes requires that the second argument is a non-negative safe integral Number or Infinity."
            do {
                guard case .number(let n) = skip, n.rounded(.towardZero) == n else { throw typeError(message) }
                guard n >= 0 && (n <= 9_007_199_254_740_991 || n == .infinity) else { throw rangeError(message) }
                count = n
            } catch {
                _ = try? close(Iteration(source:.protocolIterator(receiver,.undefined)))
                throw error
            }
        }
        let it = try directIterator(receiver)
        while count > 0 {
            guard try iteratorResultStep(it) != nil else { return .bool(false) }
            count -= 1
        }
        while let value = try next(it) {
            // SameValueZero agrees with strict equality on signed zero and with SameValue on NaN.
            if value.same(search) || sameValue(value, search) {
                // JSC preserves the match after attempting to close the iterator.
                // A guest exception from return() is discarded. Host limits still propagate.
                _ = try captureGuestError {
                    try close(it)
                    return .undefined
                }
                return .bool(true)
            }
        }
        return .bool(false)
    }
}
