import Dispatch
import Synchronization

enum AgentClock {
    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func deadline(afterMilliseconds ms: Double) -> UInt64 {
        let start = now
        if ms <= 0 || ms.isNaN { return start }
        let delta = ms * 1_000_000
        guard let nanos = UInt64(exactly:delta.rounded(.up)), nanos < UInt64.max-start else { return .max }
        return start+nanos
    }
    static func sleep(until deadline: UInt64) {
        if now < deadline { _ = DispatchSemaphore(value:0).wait(timeout: DispatchTime(uptimeNanoseconds:deadline)) }
    }
}

func makeSharedStorage(size: Int, maximum: Int?) -> (any SharedByteStorage)? {
    if #available(macOS 15, iOS 18, watchOS 11, tvOS 18, *) { return AgentMemory(size,maximum:maximum) }
    return nil
}

@available(macOS 15, iOS 18, watchOS 11, tvOS 18, *)
private final class WaitTicket: SharedWait {
    private let result = Mutex<String?>(nil)
    private let signal = DispatchSemaphore(value:0)
    private let expires: UInt64
    init(timeout: Double) { expires = AgentClock.deadline(afterMilliseconds:timeout) }

    @discardableResult func finish(_ outcome: String) -> Bool {
        let claimed = result.withLock { state in
            guard state == nil else { return false }
            state = AgentClock.now >= expires ? "timed-out" : outcome
            return state == outcome
        }
        if claimed { signal.signal() }
        return claimed
    }
    func poll() -> String? {
        if AgentClock.now >= expires { finish("timed-out") }
        return result.withLock { $0 }
    }
    func block(until deadline: UInt64) throws -> String {
        if let value = poll() { return value }
        _ = signal.wait(timeout:DispatchTime(uptimeNanoseconds:min(deadline,expires)))
        if let value = poll() { return value }
        cancel()
        throw Problem.limit("blocking agent deadline")
    }
    func cancel() { finish("cancelled") }
}

@available(macOS 15, iOS 18, watchOS 11, tvOS 18, *)
private final class AgentMemory: SharedByteStorage {
    struct State: Sendable {
        var bytes: BytePages
        var waiters: [(offset: Int,ticket: WaitTicket)] = []
    }
    let maximum: Int?
    private let state: Mutex<State>
    // A backing store can move between agents and outlive its creating realm.
    // Charge resident pages to the shared storage pool until its last owner exits.
    private static let resident = Mutex(0)
    private static func charge(_ delta: Int) throws {
        try resident.withLock { bytes in
            guard delta <= 32 * 1_048_576 - bytes else { throw Problem.limit("shared backing storage") }
            bytes += delta
        }
    }
    init(_ size: Int, maximum: Int?) {
        self.maximum = maximum
        state = Mutex(State(bytes:BytePages(length:size)))
    }
    deinit {
        let released = state.withLock { $0.bytes.residentBytes }
        Self.resident.withLock { $0 -= released }
    }
    var count: Int { state.withLock { $0.bytes.length } }
    func chunks(in range: Range<Int>) -> [PagedBytes.Chunk] {
        state.withLock { $0.bytes.chunks(in:range) }
    }
    func overwrite(_ range: Range<Int>, chunks: [PagedBytes.Chunk]) throws {
        try state.withLock { try $0.bytes.replace(range,chunks:chunks,charge:Self.charge) }
    }
    func grow(to size: Int) -> Bool {
        state.withLock {
            guard let maximum, size >= $0.bytes.length, size <= maximum else { return false }
            $0.bytes.resize(size)
            return true
        }
    }
    func grow(by increment: Int) -> Int? {
        state.withLock { state in
            let previous = state.bytes.length
            guard let maximum, increment >= 0, increment <= maximum-previous else { return nil }
            state.bytes.resize(previous+increment)
            return previous
        }
    }
    private static func bits(_ bytes: BytePages,_ offset: Int,_ width: Int,_ little: Bool) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<width { result |= UInt64(bytes.read(at:offset+i)) << (8*(little ? i : width-i-1)) }
        return result
    }
    func read(at offset: Int, width: Int, little: Bool) -> UInt64 {
        state.withLock { Self.bits($0.bytes,offset,width,little) }
    }
    func update(at offset: Int, width: Int, little: Bool, _ transform: (UInt64) -> UInt64?) throws -> UInt64 {
        try state.withLock { state in
            let old = Self.bits(state.bytes,offset,width,little)
            if let bits = transform(old) { try state.bytes.write(bits,at:offset,width:width,little:little,charge:Self.charge) }
            return old
        }
    }

    func beginWait(at offset: Int, width: Int, expected: UInt64, timeout: Double) throws -> WaitRegistration {
        try state.withLock { state in
            if Self.bits(state.bytes,offset,width,true) != expected { return .immediate("not-equal") }
            if timeout == 0 { return .immediate("timed-out") }
            state.waiters.removeAll { $0.ticket.poll() != nil }
            guard state.waiters.count < 100_000 else { throw Problem.limit("atomic waiters") }
            let ticket = WaitTicket(timeout:timeout)
            state.waiters.append((offset,ticket))
            return .pending(ticket)
        }
    }
    func notify(at offset: Int, count: Double) -> Int {
        state.withLock { state in
            var notified = 0
            state.waiters.removeAll { entry in
                if entry.ticket.poll() != nil { return true }
                if entry.offset == offset, Double(notified) < count, entry.ticket.finish("ok") {
                    notified += 1; return true
                }
                return false
            }
            return notified
        }
    }

    func waiterCount(at offset: Int) -> Int {
        state.withLock { state in
            state.waiters.removeAll { $0.ticket.poll() != nil }
            return state.waiters.count { $0.offset == offset }
        }
    }
}
