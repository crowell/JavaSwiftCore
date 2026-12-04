#if os(macOS)
import Foundation

/// Indexed records for WebKit's JavaScriptEvaluationResult map. Containers carry indices,
/// so sharing and cycles survive IPC without creating reference cycles in Foundation.
final class WebKitResultGraph {
    private enum Failure: Error { case unsupported, capacity }
    var root: Value = .undefined
    private let realm: JavaScriptRealm
    private var records: [NSArray] = []
    private var objects: [Int: Int] = [:]
    private var pending: [(value: Value, index: Int, depth: Int, array: Bool)] = []
    private var edgeCount = 0
    private let limit = 1_000_000

    init(_ realm: JavaScriptRealm) { self.realm = realm }

    func traceRoots(_ trace: HeapTrace) {
        trace.value(root)
        for id in objects.keys { trace.object(id) }
    }

    func records(isDOMObject: (Int) -> Bool) throws -> NSArray? {
        do {
            _ = try add(root, depth: 0, isDOMObject: isDOMObject)
            while let item = pending.popLast() {
                let depth = item.depth + 1
                guard depth <= 40_000 else { throw Failure.capacity }
                var edges: [Int] = []
                if item.array {
                    let count = try realm.lengthOf(item.value)
                    guard count <= limit - edgeCount else { throw Failure.capacity }
                    edgeCount += count
                    for index in 0..<count {
                        let element = try realm.property(item.value, Units(String(index).utf16))
                        edges.append(try add(element, depth: depth, isDOMObject: isDOMObject))
                    }
                } else {
                    let iteration = try realm.iteration(item.value, keys: true)
                    guard case .keys(let keys, _) = iteration.source else { throw Failure.unsupported }
                    for key in keys {
                        guard edgeCount < limit else { throw Failure.capacity }
                        do {
                            let element = try realm.property(item.value, key)
                            let valueIndex = try add(element, depth: depth, isDOMObject: isDOMObject)
                            edges.append(try add(.string(key), depth: depth, isDOMObject: isDOMObject))
                            edges.append(valueIndex)
                            edgeCount += 1
                        } catch is GuestThrow { continue }
                        catch Problem.js { continue }
                        catch Failure.unsupported { continue }
                    }
                }
                records[item.index] = [item.array ? "array" : "object", edges]
            }
            return records as NSArray
        } catch is Failure { return nil }
        catch is GuestThrow { return nil }
        catch Problem.js { return nil }
    }

    /// WebKit numbers the root first. Allocate all containers before connecting
    /// their edges so cyclic and shared Objective-C arguments keep their identity.
    static func argument(_ records: NSArray, in realm: JavaScriptRealm,
                         node: (Int64, Int, AnyObject) -> Value) throws -> Value {
        guard (1...1_000_000).contains(records.count) else { throw Failure.capacity }
        var values: [Value] = []
        var containers: [(Int, Bool, [Int])] = []
        for case let row as NSArray in records {
            guard let tag = row.firstObject as? String else { throw Failure.unsupported }
            let payload = row.lastObject
            let value: Value
            switch tag {
            case "null": value = .null
            case "undefined": value = .undefined
            case "boolean", "number", "date":
                guard let n = payload as? NSNumber else { throw Failure.unsupported }
                if tag == "boolean" { value = .bool(n.boolValue) }
                else if tag == "date" { value = realm.allocate(HeapObject(dateValue: JSCalendar.clip(n.doubleValue), prototype: realm.prototypes["Date"])) }
                else { value = .number(n.doubleValue) }
            case "string":
                guard let bytes = payload as? Data, bytes.count.isMultiple(of: 2) else { throw Failure.unsupported }
                var units = Units()
                units.reserveCapacity(bytes.count / 2)
                var it = bytes.makeIterator()
                while let low = it.next(), let high = it.next() { units.append(UInt16(low) | (UInt16(high) << 8)) }
                value = .string(units)
            case "array", "object":
                let array = tag == "array"
                guard let edges = payload as? [Int], array || edges.count.isMultiple(of: 2),
                      edges.allSatisfy({ $0 >= 0 && $0 < records.count }) else { throw Failure.unsupported }
                containers.append((values.count, array, edges))
                value = array ? realm.makeArray([]) : realm.allocate(HeapObject(prototype: realm.prototypes["Object"]))
            case "node":
                guard row.count == 4, let identifier = row[1] as? NSNumber, let type = row[2] as? NSNumber else { throw Failure.unsupported }
                value = node(identifier.int64Value, type.intValue, row[3] as AnyObject)
            default: throw Failure.unsupported
            }
            values.append(value)
        }
        guard values.count == records.count else { throw Failure.unsupported }
        return try realm.withCallbackFrame(hostRoots: values) {
            for (index, array, edges) in containers {
                guard let id = realm.objectID(values[index]) else { throw Failure.unsupported }
                if array {
                    for (position, edge) in edges.enumerated() {
                        try realm.setProperty(id, Units(String(position).utf16), values[edge])
                    }
                } else {
                    for position in stride(from: 0, to: edges.count, by: 2) {
                        let key = try realm.textValue(values[edges[position]])
                        try realm.setProperty(id, key, values[edges[position + 1]])
                    }
                }
            }
            return values[0]
        }
    }

    private func add(_ value: Value, depth: Int, isDOMObject: (Int) -> Bool) throws -> Int {
        if case .object(let id) = value, let existing = objects[id] { return existing }
        guard records.count < limit else { throw Failure.capacity }
        let index = records.count
        let record: NSArray
        switch value {
        case .undefined, .symbol, .bigint: record = ["undefined"]
        case .null: record = ["null"]
        case .bool(let b): record = ["boolean", b]
        case .number(let n): record = ["number", n]
        case .string(let units):
            // DOMString keys and values may contain arbitrary UTF-16 code units.
            var bytes = Data(capacity: units.count * 2)
            for unit in units {
                bytes.append(UInt8(truncatingIfNeeded: unit))
                bytes.append(UInt8(unit >> 8))
            }
            record = ["string", bytes]
        case .constructor: throw Failure.unsupported
        case .object(let id):
            let object = realm.heap[id]
            guard !isDOMObject(id), !realm.isCallable(value), object.promise == nil,
                  object.proxy == nil, object.weakTarget == nil, object.finalizationRegistry == nil,
                  object.collection?.kind != .weakMap, object.collection?.kind != .weakSet,
                  object.iteratorCursor == nil, object.collectionIterator == nil, object.syncIterator == nil,
                  object.intlService == nil, object.shadowRealmID == nil, object.temporal == nil else {
                throw Failure.unsupported
            }
            if let milliseconds = object.dateValue { record = ["date", milliseconds] }
            else {
                pending.append((value, index, depth, object.arrayLength != nil))
                record = []
            }
            objects[id] = index
        }
        records.append(record)
        return index
    }
}
#endif
