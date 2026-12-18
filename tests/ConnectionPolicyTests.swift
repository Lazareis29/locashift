// From the repository root, run
// swiftc ios/LocaShift/ConnectionPolicy.swift tests/ConnectionPolicyTests.swift -o /tmp/locashift-tests && /tmp/locashift-tests
import Foundation

@main
struct ConnectionPolicyTests {
    static func main() throws {
        let name = "LocaShiftTests.\(UUID())"
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }
        let auto = LinkSettings.load(prefs)
        precondition(auto.deviceIP == "10.7.0.1" && auto.port == nil)
        precondition(auto.candidate(cached: nil, local: [], advertised: [], failed: []) == 49152)
        precondition(auto.candidate(cached: nil, local: [52282], advertised: [52282, 55000], failed: []) == 52282)
        precondition(auto.candidate(cached: nil, local: [], advertised: [52282, 55000], failed: []) == 49152)
        precondition(auto.candidate(cached: 51111, local: [], advertised: [52282], failed: [51111]) == 52282)
        precondition(auto.candidate(cached: 51111, local: [], advertised: [51111], failed: [51111]) == 49152)
        auto.remember(52282, in: prefs)
        precondition(auto.cachedPort(prefs) == 52282)
        precondition(LinkSettings(deviceIP: "10.7.0.2").cachedPort(prefs) == nil)
        prefs.set(50001, forKey: "pairingPort")
        let manual = LinkSettings.load(prefs)
        precondition(manual.candidate(cached: 52282, local: [55555], advertised: [], failed: [50001]) == 50001)
        manual.remember(50001, in: prefs)
        precondition(auto.cachedPort(prefs) == 52282)
        LinkSettings.forgetPort(prefs)
        precondition(auto.cachedPort(prefs) == nil)
        prefs.set(70000, forKey: "pairingPort")
        precondition(LinkSettings.load(prefs).port == 0)
        print("PASS port selection, manual override and per-address cache")

        var attempts = [Int]()
        var events = [String]()
        let result = try LinkRequest().run(delays: [0,0,0], progress: { events.append($0) }) { i -> Int in
            attempts.append(i)
            if i < 2 { throw LinkFailure.transient("Tunnel not ready") }
            return 52282
        }
        precondition(result == 52282 && attempts == [0,1,2] && events.count == 2)
        for retryable in [false,true] {
            attempts = []
            do {
                try LinkRequest().run(delays: [0,0,0], progress: { _ in }) { i -> Void in
                    attempts.append(i)
                    throw retryable ? LinkFailure.transient("Offline") : .configuration("Bad file")
                }
                fatalError("Expected failure")
            } catch is LinkFailure {
                precondition(attempts.count == (retryable ? 3 : 1))
            }
        }
        print("PASS transient recovery, retry bound and invalid configuration")
        let request = LinkRequest()
        attempts = []
        let start = Date()
        do {
            try request.run(delays: [0,10], progress: { _ in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { request.cancel() }
            }) { i -> Void in
                attempts.append(i)
                throw LinkFailure.transient("Disconnected")
            }
            fatalError("Expected cancellation")
        } catch is CancellationError {
            precondition(attempts == [0] && Date().timeIntervalSince(start) < 2)
        }
        print("PASS STOP interrupts retry delay")
    }
}
