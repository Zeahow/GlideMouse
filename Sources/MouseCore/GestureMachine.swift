import Foundation

public struct PointerPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum MouseAction: String, Codable, CaseIterable, Sendable {
    case previousSpace
    case nextSpace
    case missionControl
    case back
    case forward
    case middleClick
}

public struct GestureConfiguration: Sendable {
    public var sideButtonsEnabled: Bool
    public var middleDragEnabled: Bool
    /// Distances below one point clamp to one; nonfinite values use 18 points.
    public var threshold: Double {
        didSet { threshold = Self.validThreshold(threshold) }
    }
    public var invertSpaceDirection: Bool

    public init(
        sideButtonsEnabled: Bool = true,
        middleDragEnabled: Bool = true,
        threshold: Double = 18,
        invertSpaceDirection: Bool = true
    ) {
        self.sideButtonsEnabled = sideButtonsEnabled
        self.middleDragEnabled = middleDragEnabled
        self.threshold = Self.validThreshold(threshold)
        self.invertSpaceDirection = invertSpaceDirection
    }

    private static func validThreshold(_ value: Double) -> Double {
        value.isFinite ? max(1, value) : 18
    }
}

public enum MouseInput {
    case down(button: Int, point: PointerPoint)
    case move(point: PointerPoint)
    case up(button: Int, point: PointerPoint)
}

public enum GestureResult: Equatable {
    case passThrough
    case consume
    case action(MouseAction)
    case scroll(dx: Double, dy: Double)
}

public struct GestureMachine {
    public var configuration: GestureConfiguration
    public var isTracking: Bool { tracking != nil }

    private struct Tracking {
        var button: Int
        var origin: PointerPoint
        var farthestOffset = PointerPoint(x: 0, y: 0)
        var maximumExcursion: Double = 0
        var lastScrollPoint: PointerPoint
        var scrolling = false
        // Configuration changes apply to the next press, not an active gesture.
        var threshold: Double
        var invertSpaceDirection: Bool

        mutating func observe(_ point: PointerPoint) {
            let offset = PointerPoint(x: point.x - origin.x, y: point.y - origin.y)
            let distance = hypot(offset.x, offset.y)
            // The earliest farthest point wins ties. Returning toward the origin
            // or ending in a smaller opposite direction does not change intent.
            if distance > maximumExcursion {
                maximumExcursion = distance
                farthestOffset = offset
            }
        }

        var crossedThreshold: Bool { maximumExcursion >= threshold }
    }

    private var tracking: Tracking?

    public init(configuration: GestureConfiguration = .init()) {
        self.configuration = configuration
    }

    public mutating func reset() {
        tracking = nil
    }

    public mutating func handle(_ input: MouseInput) -> GestureResult {
        switch input {
        case let .down(button, point):
            if let active = tracking {
                // Neither overlapping nor duplicate presses restart a capture.
                return button == active.button ? .consume : .passThrough
            }
            let capturesSide = configuration.sideButtonsEnabled && (button == 3 || button == 4)
            let capturesMiddle = configuration.middleDragEnabled && button == 2
            guard capturesSide || capturesMiddle else { return .passThrough }
            tracking = Tracking(
                button: button,
                origin: point,
                lastScrollPoint: point,
                threshold: configuration.threshold,
                invertSpaceDirection: configuration.invertSpaceDirection
            )
            return .consume

        case let .move(point):
            guard var active = tracking else { return .passThrough }
            active.observe(point)
            if active.button == 2 && (active.scrolling || active.crossedThreshold) {
                active.scrolling = true
                // Until activation lastScrollPoint remains the press location,
                // so the first scroll includes all motion below the threshold.
                let dx = point.x - active.lastScrollPoint.x
                let dy = point.y - active.lastScrollPoint.y
                active.lastScrollPoint = point
                tracking = active
                return .scroll(dx: dx, dy: dy)
            }
            tracking = active
            return .consume

        case let .up(button, point):
            guard var active = tracking, active.button == button else { return .passThrough }
            active.observe(point)
            tracking = nil

            if button == 2 {
                return active.crossedThreshold || active.scrolling ? .consume : .action(.middleClick)
            }
            guard active.crossedThreshold else {
                return .action(button == 3 ? .back : .forward)
            }

            let offset = active.farthestOffset
            // Horizontal wins a diagonal tie. A later strictly farther point
            // can change direction, including to the opposite side.
            if abs(offset.x) >= abs(offset.y) {
                let right = offset.x > 0
                let previous = right == active.invertSpaceDirection
                return .action(previous ? .previousSpace : .nextSpace)
            }
            if button == 4 && offset.y < 0 {
                return .action(.missionControl)
            }
            return .consume
        }
    }
}
