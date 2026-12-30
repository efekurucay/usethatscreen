import Foundation

/// Decides which devices to connect to over Wi-Fi without being asked, by `device_id` (hex).
/// Times are seconds on any clock that only goes forward.
public struct LinkPolicy {
    /// How long after losing a stream the same device is still picked up again.
    static let window = 60.0
    static let retryDelay = 5.0

    private var lostUntil: [String: Double] = [:]
    private var retryAfter: [String: Double] = [:]
    /// Disconnected on purpose: left alone until chosen again or plugged in again.
    private var paused = Set<String>()

    public init() {}

    public mutating func streaming(_ id: String) {
        lostUntil[id] = nil
        retryAfter[id] = nil
        paused.remove(id)
    }

    /// The connection broke, or an attempt failed. Only a device that was streaming gets a new window.
    public mutating func dropped(_ id: String, wasStreaming: Bool, now: Double) {
        guard !paused.contains(id) else { return }
        if wasStreaming { lostUntil[id] = now + Self.window }
        retryAfter[id] = wasStreaming ? nil : now + Self.retryDelay
    }

    public mutating func endedOnPurpose(_ id: String) {
        paused.insert(id)
        lostUntil[id] = nil
        retryAfter[id] = nil
    }

    public mutating func resume(_ id: String) {
        paused.remove(id)
        retryAfter[id] = nil
    }

    public func isPaused(_ id: String) -> Bool { paused.contains(id) }

    /// - Parameters:
    ///   - visible: paired devices found on the network.
    ///   - active: devices with a session, whatever its state.
    ///   - attached: devices adb can reach, which connect that way.
    ///   - followCable: pick up a device whose stream was just lost.
    ///   - always: connect to every paired device.
    public func wifiTargets(visible: [String], active: Set<String>, attached: Set<String>,
                            followCable: Bool, always: Bool, now: Double) -> [String] {
        var seen = active
        return visible.filter { id in
            guard seen.insert(id).inserted, !attached.contains(id), !paused.contains(id), now >= retryAfter[id] ?? now else { return false }
            return always || (followCable && now < lostUntil[id] ?? now)
        }
    }
}

/// Waits longer each time a device reached through wireless debugging does not answer. Such a device stays
/// listed all day, with the client closed or not even installed.
public struct RetryDelay {
    static let first = 5.0
    static let longest = 60.0

    private var failures: [String: Int] = [:]

    public init() {}

    public mutating func delay(afterFailing id: String) -> Double {
        let n = failures[id, default: 0]
        failures[id] = n + 1
        return min(Self.first * pow(2, Double(min(n, 10))), Self.longest)
    }

    public mutating func reset(_ id: String) { failures[id] = nil }
}
