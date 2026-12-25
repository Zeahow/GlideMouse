import AppKit

/// Freeze routing/direction from touch begin through its native momentum tail.
/// Resolution may finish asynchronously, but must only affect the next gesture.
struct NativeScrollRouting {
    struct Decision: Equatable {
        var handles: Bool
        var reverseVertical: Bool
        var reverseHorizontal: Bool
    }
    private struct Stream {
        var decision: Decision
        var lastEvent: Double
    }
    private var streams: [UInt64: Stream] = [:]

    mutating func reset() { streams.removeAll() }

    mutating func decision(senderID: UInt64, phase: Int64, momentum: Int64,
                           proposed: Decision, at time: Double) -> Decision {
        let begins = phase & (1 | 128) != 0
        // No-phase discrete input has no native lifecycle to pin.
        guard phase != 0 || momentum != 0 else { return proposed }
        if begins || streams[senderID].map({ time - $0.lastEvent > 1.0 }) == true {
            streams.removeValue(forKey: senderID)
        }
        let selected = streams[senderID]?.decision ?? proposed
        streams[senderID] = Stream(decision: selected, lastEvent: time)
        if phase & 8 != 0 || momentum == 3 { streams.removeValue(forKey: senderID) }
        // Touch ended remains pinned for subsequent momentum. Bounded, in-memory only.
        if streams.count > 32, let oldest = streams.min(by: { $0.value.lastEvent < $1.value.lastEvent })?.key {
            streams.removeValue(forKey: oldest)
        }
        return selected
    }
}
