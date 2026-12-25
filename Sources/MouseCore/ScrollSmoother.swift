import Foundation

/// Conserves queued displacement while draining it with a 65 ms time constant.
public struct ScrollSmoother {
    private var pendingX: Double = 0
    private var pendingY: Double = 0
    private static let timeConstant = 0.065
    private static let residualLimit = 0.001
    private static let maximumDeltaTime = 0.25

    public init() {}

    public var hasPending: Bool { pendingX != 0 || pendingY != 0 }
    public var pending: (dx: Double, dy: Double) { (pendingX, pendingY) }

    /// Rejects the entire sample if either component or its accumulated sum
    /// is nonfinite. Opposing input cancels pending displacement naturally.
    public mutating func add(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        let nextX = pendingX + dx
        let nextY = pendingY + dy
        guard nextX.isFinite, nextY.isFinite else { return }
        pendingX = nextX
        pendingY = nextY
    }

    /// Time is measured in seconds. Negative/nonfinite time does not advance
    /// the drain; long frame intervals clamp to 250 ms. The final tiny residual
    /// is emitted in full, once, rather than discarded.
    public mutating func step(deltaTime: Double) -> (dx: Double, dy: Double) {
        guard hasPending, deltaTime.isFinite else { return (0, 0) }
        let dt = min(Self.maximumDeltaTime, max(0, deltaTime))
        guard dt > 0 else { return (0, 0) }

        let fraction = -expm1(-dt / Self.timeConstant)
        let dx = pendingX * fraction
        let dy = pendingY * fraction
        let remainingX = pendingX - dx
        let remainingY = pendingY - dy

        if max(abs(remainingX), abs(remainingY)) <= Self.residualLimit {
            let final = (dx: pendingX, dy: pendingY)
            reset()
            return final
        }

        pendingX = remainingX
        pendingY = remainingY
        return (dx, dy)
    }

    /// Fresh opposite-direction wheel input brakes only that axis's old tail.
    public mutating func cancelOpposing(dx: Double, dy: Double) {
        if dx.isFinite && dx != 0 && pendingX != 0 && dx.sign != pendingX.sign { pendingX = 0 }
        if dy.isFinite && dy != 0 && pendingY != 0 && dy.sign != pendingY.sign { pendingY = 0 }
    }

    public mutating func reset() {
        pendingX = 0
        pendingY = 0
    }
}
