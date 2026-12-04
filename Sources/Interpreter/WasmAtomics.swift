// Atomic RMW instructions use the same locked backing as JS Atomics. Packed
// loads zero-extend and compare/exchange compares only the stored bits.
struct WasmAtomic {
    enum Action { case notify, wait, fence, load, store, add, sub, and, or, xor, exchange, compareExchange }
    let action: Action
    let width: Int
    let signature: WasmSignature

    init?(_ opcode: Int) {
        if opcode <= 3 {
            width = opcode == 2 ? 8 : 4
            switch opcode {
            case 0: action = .notify; signature = WasmSignature(parameters:[.i32,.i32],results:[.i32])
            case 1,2: action = .wait; signature = WasmSignature(parameters:[.i32,opcode == 1 ? .i32 : .i64,.i64],results:[.i32])
            case 3: action = .fence; signature = WasmSignature()
            default: return nil
            }
            return
        }
        guard (0x10...0x4e).contains(opcode) else { return nil }
        let slot = (opcode-0x10) % 7
        width = [4,8,1,2,1,2,4][slot]
        let type: WasmType = slot == 0 || slot == 2 || slot == 3 ? .i32 : .i64
        let actions: [Action] = [.load,.store,.add,.sub,.and,.or,.xor,.exchange,.compareExchange]
        action = actions[(opcode-0x10)/7]
        var inputs: [WasmType] = [.i32]
        if action != .load { inputs.append(type) }
        if action == .compareExchange { inputs.append(type) }
        signature = WasmSignature(parameters:inputs,results:action == .store ? [] : [type])
    }
}

extension JavaScriptRealm {
    func wasmAtomic(_ operation: WasmAtomic, offset: Int, inputs: [WasmValue], store: ByteStore) throws -> WasmValue? {
        let address = inputs[0].index + offset, width = operation.width
        let waitOperation = operation.action == .wait || operation.action == .notify
        let bounds = "Out of bounds memory access"
        _ = try wasmRange(address,width,limit:store.count,message:bounds)
        guard address % width == 0 else { throw WasmTrap(waitOperation ? bounds : "Unaligned memory access") }
        if operation.action == .notify {
            let count = Double(UInt32(truncatingIfNeeded:inputs[1].raw))
            return .bits(UInt64(store.backing?.notify(at:address,count:count) ?? 0))
        }
        if operation.action == .wait {
            guard let backing = store.backing, shellCanBlock else { throw WasmTrap(bounds) }
            let nanos = Int64(bitPattern:inputs[2].raw)
            let timeout = nanos < 0 ? Double.infinity : Double(nanos)/1_000_000
            let expected = inputs[1].raw & (UInt64.max >> (8*(8-width)))
            let registration = try backing.beginWait(at:address,width:width,expected:expected,timeout:timeout)
            let result: String
            switch registration {
            case .immediate(let value): result = value
            case .pending(let ticket):
                let deadline = agentHost?.deadline ?? AgentClock.deadline(afterMilliseconds:Double(agentWaitMilliseconds))
                result = try ticket.block(until:deadline)
            }
            return .bits(result == "ok" ? 0 : result == "not-equal" ? 1 : 2)
        }
        let value = inputs.count > 1 ? inputs[1].raw : 0
        let mask = UInt64.max >> (8*(8-width))
        let prior = try store.update(at:address,width:width) { old in
            switch operation.action {
            case .load: return nil
            case .store,.exchange: return value
            case .add: return old &+ value
            case .sub: return old &- value
            case .and: return old & value
            case .or: return old | value
            case .xor: return old ^ value
            case .compareExchange: return old == (value & mask) ? inputs[2].raw : nil
            case .fence,.notify,.wait: return nil
            }
        }
        return operation.action == .store ? nil : .bits(prior)
    }
}
