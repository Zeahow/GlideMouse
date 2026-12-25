import AppKit

/// Filtering owns only paired button suppression, never gesture displacement.
struct ButtonCaptureFilter {
    private(set) var capturedButton: Int?
    private(set) var suppressedButtons: Set<Int> = []
    private(set) var primaryButtons: Set<Int> = []

    mutating func primary(_ button: Int, down: Bool) {
        if down { primaryButtons.insert(button) }
        else { primaryButtons.remove(button) }
    }

    mutating func down(_ button: Int, eligible: Bool) -> Bool {
        if capturedButton == button && eligible { return true }
        // A new native press retires an old lost release, even while capture is canceled.
        suppressedButtons.remove(button)
        if capturedButton == button { capturedButton = nil }
        guard eligible, capturedButton == nil else { return false }
        capturedButton = button
        suppressedButtons.insert(button)
        return true
    }

    mutating func up(_ button: Int) -> Bool {
        if capturedButton == button { capturedButton = nil }
        return suppressedButtons.remove(button) != nil
    }

    mutating func cancel() { capturedButton = nil }
    mutating func retire(_ button: Int) {
        if capturedButton == button { capturedButton = nil }
        suppressedButtons.remove(button)
    }
    mutating func reset() { self = Self() }
}
