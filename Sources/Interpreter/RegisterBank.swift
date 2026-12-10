// A scratch arena for one uninterrupted run of register bytecode. Cells
// contain IEEE numbers or integer tags, never addresses. Objects already
// have stable integer IDs. Less common values are retained once in a side
// table and copied between windows by index, including conflicting NaNs.
struct RegisterBank {
    private static let empty: UInt64 = 0xfff8_0000_0000_0000
    private static let object: UInt64 = 0xfff9_0000_0000_0000
    private static let boxed: UInt64 = 0xfffa_0000_0000_0000
    private var cells: [UInt64] = []
    private var references: [Value] = []
    var base = 0

    mutating func open(at start: Int, size: Int) {
        base = start
        let end = start + size
        if end > cells.count {
            cells.append(contentsOf:repeatElement(Self.empty,count:max(64,end-cells.count)))
        }
        for i in start..<end { cells[i] = Self.empty }
    }

    mutating func reset() {
        base = 0
        references.removeAll(keepingCapacity:true)
    }

    func initialized(_ slot: Int) -> Bool { cells[base+slot] != Self.empty }

    mutating func copy(_ source: Int, to dest: Int) {
        cells[base+dest] = cells[base+source]
    }

    mutating func pass(from absolute: Int, to slot: Int) {
        cells[base+slot] = cells[absolute]
    }

    subscript(index: Int) -> Value? {
        get {
            let bits = cells[base+index]
            if bits < Self.empty { return .number(Double(bitPattern:bits)) }
            if bits >= Self.boxed { return references[Int(bits-Self.boxed)] }
            if bits >= Self.object { return .object(Int(bits-Self.object)) }
            switch bits-Self.empty {
            case 0: return nil
            case 1: return .undefined
            case 2: return .null
            default: return .bool(bits == Self.empty+4)
            }
        }
        set {
            let bits: UInt64
            switch newValue {
            case nil: bits = Self.empty
            case .undefined: bits = Self.empty+1
            case .null: bits = Self.empty+2
            case .bool(let b): bits = Self.empty + (b ? 4 : 3)
            case .object(let id) where id >= 0 && id < 1 << 48:
                bits = Self.object + UInt64(id)
            case .number(let n) where n.bitPattern < Self.empty: bits = n.bitPattern
            case let value?:
                bits = Self.boxed + UInt64(references.count)
                references.append(value)
            }
            cells[base+index] = bits
        }
    }

    func arguments(start: Int, count: Int) -> RegisterFunction.Arguments {
        .registers(self,start:start,count:count)
    }

    func export(_ count: Int, to values: inout [Value?]) {
        if values.count != count { values = Array(repeating:nil,count:count) }
        for i in 0..<count { values[i] = self[i] }
    }
}
