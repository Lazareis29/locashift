import Foundation

struct LinkSettings: Equatable {
    static let defaultIP = "10.7.0.1"
    var deviceIP = defaultIP
    var port: UInt16?

    static func load(_ defaults: UserDefaults = .standard) -> Self {
        let ip = defaults.string(forKey: "deviceIP")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let number = defaults.integer(forKey: "pairingPort")
        return Self(deviceIP: ip.isEmpty ? defaultIP : ip,
                    port: number == 0 ? nil : UInt16(exactly: number) ?? 0)
    }

    func cachedPort(_ defaults: UserDefaults = .standard) -> UInt16? {
        guard port == nil, defaults.string(forKey: "verifiedIP") == deviceIP,
              let value = UInt16(exactly: defaults.integer(forKey: "verifiedPort")), value > 0
        else { return nil }
        return value
    }

    func remember(_ verified: UInt16, in defaults: UserDefaults = .standard) {
        guard port == nil else { return }
        defaults.set(deviceIP, forKey: "verifiedIP")
        defaults.set(Int(verified), forKey: "verifiedPort")
    }

    static func forgetPort(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: "verifiedIP")
        defaults.removeObject(forKey: "verifiedPort")
    }

    // A manual override always wins. Don't guess between multiple nearby devices.
    func candidate(cached: UInt16?, local: Set<UInt16>, advertised: Set<UInt16>,
                   failed: Set<UInt16>) -> UInt16 {
        if let port { return port }
        let choices = local.isEmpty ? advertised : local
        let fresh = choices.count == 1 ? choices.first : nil
        let ordered: [UInt16] = [fresh, cached, 49152].compactMap { $0 }
        return ordered.first(where: { !failed.contains($0) }) ?? ordered[0]
    }
}

enum LinkFailure: LocalizedError {
    case configuration(String)
    case transient(String)

    var errorDescription: String? {
        switch self {
        case .configuration(let message), .transient(let message): return message
        }
    }

    var retryable: Bool {
        if case .transient = self { return true }
        return false
    }
}

/// One operation on the serial device queue. Cancellation also wakes a pending retry.
final class LinkRequest: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    var isCancelled: Bool {
        condition.lock()
        defer { condition.unlock() }
        return cancelled
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }

    func run<T>(delays: [TimeInterval] = [0, 1, 2],
                progress: (String) -> Void,
                attempt: (Int) throws -> T) throws -> T {
        for (index, delay) in delays.enumerated() {
            try check()
            if delay > 0 {
                condition.lock()
                let end = Date().addingTimeInterval(delay)
                while !cancelled && condition.wait(until: end) {}
                condition.unlock()
                try check()
            }
            do {
                return try attempt(index)
            } catch let error as LinkFailure where error.retryable && index + 1 < delays.count {
                progress("Retrying \(index + 2) of \(delays.count) · \(error.localizedDescription)")
            }
        }
        throw CancellationError()
    }
}
