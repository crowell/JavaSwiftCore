// Preserve source spans for the reviver even when JSON numbers lose precision.
private struct JSONNode {
    let value: Value
    let range: Range<Int>
    let children: [Units: Int]
}

private final class JSONContainer {
    let start: Int, array: Bool
    var values: [Value] = []
    var properties = PropertyStorage()
    var key: Units = []
    var children: [Units:Int] = [:]
    init(start: Int, array: Bool) { self.start = start; self.array = array }
}

private struct JSONReader {
    let realm: JavaScriptRealm, source: Units
    let trackSource: Bool
    var sourceNodes: [JSONNode] = []
    var position = 0
    func syntax(_ message: String) -> GuestThrow {
        GuestThrow(value:realm.newError("SyntaxError", message:Units(("JSON Parse error: " + message).utf16)))
    }
    var current: UInt16? { position < source.count ? source[position] : nil }
    mutating func space() { while let c = current, [9,10,13,32].contains(c) { position += 1 } }
    mutating func take(_ c: UInt16) -> Bool {
        guard current == c else { return false }
        position += 1; return true
    }
    mutating func string() throws -> Units {
        guard take(34) else { throw syntax("Property name must be a string literal") }
        var out: Units = []
        while let c = current {
            position += 1
            if c == 34 { return out }
            guard c >= 32 else { throw syntax("Unterminated string") }
            if c != 92 { out.append(c); continue }
            guard let escape = current else { throw syntax("Unterminated string") }; position += 1
            switch escape {
            case 34,47,92: out.append(escape)
            case 98: out.append(8)
            case 102: out.append(12)
            case 110: out.append(10)
            case 114: out.append(13)
            case 116: out.append(9)
            case 117:
                guard source.count - position >= 4 else { throw syntax("\\u must be followed by 4 hex digits") }
                let digits = source[position..<position+4]
                var n: UInt16 = 0
                for _ in 0..<4 {
                    guard let c = current, let d = hexDigit(c) else { throw syntax("\"\\u" + String(decoding:digits,as:UTF16.self) + "\" is not a valid unicode escape") }
                    n = n * 16 + d; position += 1
                }
                out.append(n)
            default: throw syntax("Invalid escape character " + String(decoding:[escape],as:UTF16.self))
            }
        }
        throw syntax("Unterminated string")
    }
    mutating func number() throws -> Value {
        let start = position
        func digit(_ c: UInt16?) -> Bool { c.map { (48...57).contains($0) } == true }
        _ = take(45)
        guard digit(current) else { throw syntax("Invalid number") }
        if !take(48) { while digit(current) { position += 1 } }
        if take(46) {
            guard digit(current) else { throw syntax("Invalid digits after decimal point") }
            while digit(current) { position += 1 }
        }
        if take(101) || take(69) {
            _ = take(43) || take(45)
            guard digit(current) else { throw syntax("Unable to parse JSON string") }
            while digit(current) { position += 1 }
        }
        guard let n = Double(String(decoding: source[start..<position], as: UTF16.self)) else { throw Problem.js("SyntaxError") }
        return .number(n)
    }
    private mutating func objectKey(_ container: JSONContainer, first: Bool) throws {
        space()
        if first && current != 34 { throw syntax("Expected '}'") }
        container.key = try string()
        space()
        guard take(58) else { throw syntax("Expected ':' before value in object property definition") }
    }

    private func end(_ container: JSONContainer) -> JSONNode {
        let value = container.array ? realm.makeArray(container.values) :
            realm.allocate(HeapObject(prototype:realm.prototypes["Object"], values:container.properties))
        return JSONNode(value:value, range:container.start..<position, children:container.children)
    }

    mutating func parse() throws -> JSONNode {
        var stack: [JSONContainer] = []
        while true {
            space()
            let start = position
            var node: JSONNode
            if current == 91 || current == 123 {
                let container = JSONContainer(start:start, array:current == 91)
                position += 1
                space()
                if !take(container.array ? 93 : 125) {
                    guard stack.count < 250_000 else { throw Problem.limit("JSON nesting depth") }
                    if !container.array { try objectKey(container, first:true) }
                    stack.append(container)
                    continue
                }
                node = end(container)
            } else {
                let value: Value
                guard let c = current else { throw syntax("Unexpected EOF") }
                switch c {
                case 34: value = try .string(string())
                case 39: throw syntax("Single quotes (') are not allowed in JSON")
                case 45, 48...57: value = try number()
                case 65...90, 97...122, 95, 36:
                    while let c = current, (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 36 { position += 1 }
                    let word = source[start..<position]
                    if word.elementsEqual("null".utf16) { value = .null }
                    else if word.elementsEqual("false".utf16) { value = .bool(false) }
                    else if word.elementsEqual("true".utf16) { value = .bool(true) }
                    else if word.starts(with:"true".utf16) || word.starts(with:"false".utf16) || word.starts(with:"null".utf16) {
                        throw syntax("Unable to parse JSON string")
                    } else {
                        let label = String(decoding:word.prefix(200), as:UTF16.self) + (word.count > 200 ? "..." : "")
                        throw syntax("Unexpected identifier \"" + label + "\"")
                    }
                default:
                    let token = String(decoding:[c],as:UTF16.self)
                    throw syntax(([93,125,58,40,41,44,46,61,59].contains(c) ? "Unexpected token '" : "Unrecognized token '") + token + "'")
                }
                node = JSONNode(value:value, range:start..<position, children:[:])
            }

            while let container = stack.last {
                if trackSource {
                    let key = container.array ? Units(String(container.values.count).utf16) : container.key
                    container.children[key] = sourceNodes.count
                    sourceNodes.append(node)
                }
                if container.array { container.values.append(node.value) }
                else { container.properties[container.key] = node.value }
                space()
                if take(container.array ? 93 : 125) {
                    stack.removeLast()
                    node = end(container)
                    continue
                }
                guard take(44) else { throw syntax(container.array ? "Expected ']'" : "Expected '}'") }
                space()
                if !container.array { try objectKey(container, first:false) }
                else if current == 93 { throw syntax("Unexpected comma at the end of array expression") }
                break
            }
            if stack.isEmpty { return node }
        }
    }

}

private let jsonEscapeHex = Array("0123456789abcdef".utf16)

private func appendJSONQuoted(_ s: Units, to out: inout [UInt16]) {
    out.append(34)
    var i = 0
    while i < s.count {
        let c = s[i]
        if (0xd800...0xdbff).contains(c), i+1 < s.count, (0xdc00...0xdfff).contains(s[i+1]) {
            out.append(c)
            out.append(s[i+1])
            i += 2
            continue
        }
        i += 1
        switch c {
        case 34,92: out += [92,c]
        case 8: out += [92,98]
        case 9: out += [92,116]
        case 10: out += [92,110]
        case 12: out += [92,102]
        case 13: out += [92,114]
        case 0...31,0xd800...0xdfff:
            out += [92,117,jsonEscapeHex[Int(c >> 12)],jsonEscapeHex[Int(c >> 8 & 15)],
                    jsonEscapeHex[Int(c >> 4 & 15)],jsonEscapeHex[Int(c & 15)]]
        default: out.append(c)
        }
    }
    out.append(34)
}

// Object keys and array lengths are captured on entry. Values are read as the
// traversal reaches them, so getters and replacers can still change later entries.
private struct JSONWriteFrame {
    let object: Int
    let keys: [Units]?
    let count: Int
    var index = 0
    var emitted = false
    var array: Bool { keys == nil }
}

extension JavaScriptRealm {
    func installJSON() {
        var obj = HeapObject(prototype: prototypes["Object"])
        for name in ["parse","stringify","rawJSON","isRawJSON"] { obj.hidden(name, builtin("JSON." + name)) }
        let value = allocate(obj)
        if let id = objectID(value) { setTag(id, "JSON") }
        heap[global].hidden("JSON", value)
    }

    private func jsonHolder(_ value: Value) -> Value {
        var obj = HeapObject(prototype: prototypes["Object"])
        obj.set([], value)
        return allocate(obj)
    }

    func jsonMethod(_ name: String, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, fn = args.dropFirst().first ?? .undefined
        if name == "JSON.stringify" { return try stringify(a, replacer: fn, space: args.dropFirst(2).first ?? .undefined) }
        if name == "JSON.isRawJSON" { return .bool(objectID(a).flatMap { heap[$0].rawJSON } != nil) }
        let source = try textValue(a)
        var reader = JSONReader(realm: self, source: source, trackSource: isCallable(fn))
        if name == "JSON.rawJSON" {
            func rawError(_ message: String) -> GuestThrow {
                GuestThrow(value: newError("SyntaxError", message: Units(message.utf16)))
            }
            guard let first = source.first, let last = source.last else {
                throw rawError("JSON.rawJSON cannot accept empty string")
            }
            for (unit, position) in [(first, "starting"), (last, "ending")] where [9, 10, 13, 32].contains(unit) {
                throw rawError("JSON.rawJSON cannot accept string " + position + " with '" + String(decoding:[unit],as:UTF16.self) + "'")
            }
            if first == 91 || first == 123 { throw reader.syntax("Could not parse value expression") }
            if let keyword = ["true", "false", "null"].first(where: { source.starts(with:$0.utf16) }),
               source.count > keyword.utf16.count { throw reader.syntax("Unexpected content at end of JSON literal") }
            _ = try reader.parse()
            guard reader.position == source.count else { throw reader.syntax("Unexpected content at end of JSON literal") }
            var obj = HeapObject(slots: .init(rawJSON: source), extensible: false)
            let key = Units("rawJSON".utf16)
            obj.set(key, .string(source)); obj.permanent.insert(key); obj.readOnly.insert(key)
            return allocate(obj)
        }
        let root = try reader.parse()
        reader.space()
        guard reader.position == source.count else { throw reader.syntax("Unable to parse JSON string") }
        guard isCallable(fn) else { return root.value }
        return try reviveJSON(root, nodes: reader.sourceNodes, source: source, callback: fn)
    }

    private func reviveJSON(_ root: JSONNode, nodes: [JSONNode], source: Units, callback: Value) throws -> Value {
        struct Frame {
            let holder: Value
            let key: Units
            let value: Value
            let original: JSONNode?
            let keys: [Units]?
            let count: Int
            var index = 0
        }

        func visit(_ holder: Value, key: Units, original: JSONNode?, depth: Int) throws -> Frame {
            let value = try property(holder, key)
            let original = original.flatMap { sameValue($0.value, value) ? $0 : nil }
            var keys: [Units]?
            var count = 0
            if let id = objectID(value) {
                guard depth < 40_000 else { throw stackOverflow() }
                if try isArray(value,caller:"Array.isArray") { count = try lengthOf(value) }
                else {
                    let names = try enumerableStrings(id)
                    keys = names
                    count = names.count
                }
            }
            return Frame(holder: holder, key: key, value: value, original: original, keys: keys, count: count)
        }

        var frames = [try visit(jsonHolder(root.value), key: [], original: root, depth: 0)]
        while true {
            let top = frames.count - 1
            if frames[top].index < frames[top].count {
                let i = frames[top].index
                frames[top].index += 1
                let key = frames[top].keys?[i] ?? Units(String(i).utf16)
                let original = frames[top].original?.children[key].map { nodes[$0] }
                let child = try visit(frames[top].value, key: key, original: original, depth: frames.count)
                frames.append(child)
                continue
            }

            let finished = frames.removeLast()
            var context = HeapObject(prototype: prototypes["Object"])
            if objectID(finished.value) == nil, let original = finished.original {
                context.set(Units("source".utf16), .string(Units(source[original.range])))
            }
            let result = try invokeCallback(callback, receiver: finished.holder,
                                            arguments: [.string(finished.key), finished.value, allocate(context)])
            guard let parent = frames.last else { return result }
            if result.same(.undefined) {
                _ = try reflect("Reflect.deleteProperty", [parent.value, .string(finished.key)])
            } else if let id = objectID(parent.value) {
                let descriptor = PropertyDescriptor(enumerable: true, configurable: true, writable: true, value: result)
                try defineOwn(id, .string(finished.key), descriptor, throwing: false)
            }
        }
    }

    func enumerableStrings(_ id: Int, includeMappedArguments: Bool = false) throws -> [Units] {
        var keys: [Units] = []
        for case .string(let name) in try ownPropertyKeys(id) {
            let key = PropertyKey.string(name)
            // JSC includes the original, still-mapped argument indices in Object.keys and JSON.
            if includeMappedArguments, heap[id].argumentMap?[key] != nil {
                keys.append(name)
            } else if try ownEnumerable(id, key) {
                keys.append(name)
            }
        }
        return keys
    }

    private func stringify(_ value: Value, replacer: Value, space: Value) throws -> Value {
        let fn = isCallable(replacer)
        var list: [Units]?, gap: Units = []
        if try !fn && isArray(replacer, caller:"Array.isArray") {
            var keys: [Units] = [], seen: Set<Units> = []
            for i in 0..<(try lengthOf(replacer)) {
                let v = try property(replacer, Units(String(i).utf16))
                let primitive = objectID(v).flatMap { heap[$0].boxed } ?? v
                switch primitive {
                case .number, .string:
                    let k = try textValue(v)
                    if seen.insert(k).inserted { keys.append(k) }
                default: break
                }
            }
            list = keys
        }
        let boxed = objectID(space).flatMap { heap[$0].boxed } ?? space
        switch boxed {
        case .number:
            let n = try numberValue(space)
            gap = Units(repeating: 32, count: n.isNaN ? 0 : Int(max(0,min(10,n))))
        case .string: gap = try Units(textValue(space).prefix(10))
        default: break
        }
        func transformed(_ holder: Value, _ key: Units) throws -> Value {
            var v = try property(holder, key)
            if objectID(v) != nil || { if case .bigint = v { return true }; return false }() {
                let method = try property(v, Units("toJSON".utf16))
                if isCallable(method) { v = try invokeCallback(method, receiver: v, arguments: [.string(key)]) }
            }
            if fn { v = try invokeCallback(replacer, receiver: holder, arguments: [.string(key), v]) }
            if let id = objectID(v), let b = heap[id].boxed {
                switch b {
                case .number: v = try .number(numberValue(v))
                case .string: v = try .string(textValue(v))
                case .bool, .bigint: v = b
                default: break
                }
            }
            return v
        }

        var frames: [JSONWriteFrame] = []
        var active: Set<Int> = []
        var output: [UInt16] = []
        var indent: Units = []
        var holder = jsonHolder(value), key: Units = []
        let limit = stringUnitLimit
        while true {
            let v = try transformed(holder, key)
            var child: JSONWriteFrame?
            let token: Units?
            var quoted = false
            switch v {
            case .undefined, .symbol, .constructor: token = nil
            case .bigint: throw typeError("JSON.stringify cannot serialize BigInt.")
            case .string(let s): token = s; quoted = true
            case .number(let n) where !n.isFinite: token = Units("null".utf16)
            case .object(let id):
                if isCallable(v) { token = nil }
                else if let raw = heap[id].rawJSON { token = raw }
                else {
                    guard active.insert(id).inserted else { throw typeError("JSON.stringify cannot serialize cyclic structures.") }
                    guard frames.count < 40_000 else { throw stackOverflow() }
                    if try isArray(v, caller:"Array.isArray") {
                        child = try JSONWriteFrame(object:id, keys:nil, count:lengthOf(v))
                        token = [91]
                    } else {
                        let keys = try list ?? enumerableStrings(id, includeMappedArguments:true)
                        child = JSONWriteFrame(object:id, keys:keys, count:keys.count)
                        token = [123]
                    }
                }
            default: token = try v.text()
            }

            let emit: Bool
            if let i = frames.indices.last {
                emit = token != nil || frames[i].array
                if emit {
                    if frames[i].emitted { output.append(44) }
                    frames[i].emitted = true
                    if !gap.isEmpty { output.append(10); output.append(contentsOf:indent) }
                    if !frames[i].array {
                        appendJSONQuoted(key, to:&output)
                        output.append(58)
                        if !gap.isEmpty { output.append(32) }
                    }
                }
            } else {
                guard token != nil else { return .undefined }
                emit = true
            }
            if emit {
                if quoted, let token { appendJSONQuoted(token, to:&output) }
                else { output.append(contentsOf:token ?? Units("null".utf16)) }
            }
            if let child { frames.append(child); indent += gap }
            guard output.count <= limit else { throw Problem.limit("serialized JSON size") }

            while let i = frames.indices.last {
                if frames[i].index < frames[i].count {
                    let index = frames[i].index
                    frames[i].index += 1
                    holder = .object(frames[i].object)
                    key = frames[i].keys?[index] ?? Units(String(index).utf16)
                    break
                }
                let finished = frames.removeLast()
                active.remove(finished.object)
                if !gap.isEmpty {
                    indent.removeLast(gap.count)
                    if finished.emitted { output.append(10); output.append(contentsOf:indent) }
                }
                output.append(finished.array ? 93 : 125)
                guard output.count <= limit else { throw Problem.limit("serialized JSON size") }
            }
            if frames.isEmpty { return .string(Units(output)) }
        }
    }
}
