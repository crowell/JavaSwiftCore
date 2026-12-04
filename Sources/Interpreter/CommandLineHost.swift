import Dispatch
import Foundation

extension JavaScriptRealm {
    static var shellClockNanoseconds: UInt64 {
#if canImport(Darwin)
        clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
#else
        AgentClock.now
#endif
    }

    // Native stack availability differs between embedding threads. The standalone
    // hosts reserve their own stack before enabling a deeper recursive grammar.
    package static func runOnCommandLine(_ action: @escaping @Sendable (JavaScriptRealm) -> Void) {
        let finished = DispatchSemaphore(value:0)
        startOnHostThread { realm in
            defer { finished.signal() }
            action(realm)
        }
        finished.wait()
    }

    static func startOnHostThread(_ action: @escaping @Sendable (JavaScriptRealm) -> Void) {
        let thread = Thread {
            let realm = JavaScriptRealm()
            realm.parserNestingLimit = 128
            realm.callbackNestingLimit = 96
            action(realm)
        }
        thread.stackSize = 32 * 1024 * 1024
        thread.start()
    }
}
