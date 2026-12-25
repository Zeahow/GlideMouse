import AppKit
import MouseCore

/// Device routing and direction conversion are independent of interpolation.
enum ScrollEventTransform {
    static func shouldHandle(kind: ScrollDeviceResolver.Kind, continuous: Bool,
                             allowUnidentifiedDiscreteWheels: Bool) -> Bool {
        switch kind {
        case .mouse: return true
        case .trackpad: return false
        case .unknown: return !continuous && allowUnidentifiedDiscreteWheels
        }
    }

    static func isNativeGesture(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
    }

    static func reverse(_ event: CGEvent, vertical: Bool, horizontal: Bool) -> CGEvent {
        guard vertical || horizontal, let copy = event.copy() else { return event }
        let y: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1]
        let x: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2]
        for field in (vertical ? y : []) + (horizontal ? x : []) {
            let value = event.getIntegerValueField(field)
            copy.setIntegerValueField(field, value: value == Int64.min ? Int64.max : -value)
        }
        // Fixed-point fields must use the double setter: the integer setter scales
        // its input as a whole line count, it does NOT accept the raw 16.16 bits.
        if vertical {
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1,
                                     value: -event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        }
        if horizontal {
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2,
                                     value: -event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
        }
        return copy
    }

    static func pixels(_ event: CGEvent) -> (dx: Double, dy: Double) {
        func axis(point: CGEventField, fixed: CGEventField, line: CGEventField) -> Double {
            let precise = event.getIntegerValueField(point)
            if precise != 0 { return Double(precise) }
            let fraction = event.getDoubleValueField(fixed)
            if fraction != 0 && fraction.isFinite { return fraction * 10 }
            return Double(event.getIntegerValueField(line)) * 10
        }
        return (axis(point: .scrollWheelEventPointDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2,
                     line: .scrollWheelEventDeltaAxis2),
                axis(point: .scrollWheelEventPointDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1,
                     line: .scrollWheelEventDeltaAxis1))
    }

    /// WebKit and Blink interpret one line of a discrete wheel step as 40 px.
    /// Precise (continuous) events already carry pixel distances and do not use this.
    static let lineStep: Double = 40

    /// Line amount of a discrete wheel event. `fixedPt` is the fractional line
    /// value (10 CGEvent pixels per line); the integer line delta is the fallback.
    static func lines(_ event: CGEvent) -> (dx: Double, dy: Double) {
        func axis(fixed: CGEventField, line: CGEventField) -> Double {
            let fraction = event.getDoubleValueField(fixed)
            if fraction != 0 && fraction.isFinite { return fraction }
            return Double(event.getIntegerValueField(line))
        }
        return (axis(fixed: .scrollWheelEventFixedPtDeltaAxis2, line: .scrollWheelEventDeltaAxis2),
                axis(fixed: .scrollWheelEventFixedPtDeltaAxis1, line: .scrollWheelEventDeltaAxis1))
    }

    /// Pixel distance submitted to the smoother. Discrete steps are converted
    /// from lines at the platform line step so 1× matches a native notch; precise
    /// continuous events keep their exact pixel delta.
    static func scrollDistance(_ event: CGEvent) -> (dx: Double, dy: Double) {
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return pixels(event) }
        let value = lines(event)
        if value.dx == 0 && value.dy == 0 { return pixels(event) }
        return (value.dx * lineStep, value.dy * lineStep)
    }
}

struct ScrollEventBuilder {
    private var remainderX = 0.0
    private var remainderY = 0.0
    mutating func reset() { remainderX = 0; remainderY = 0 }

    mutating func event(for emission: ScrollEmission, at point: CGPoint,
                        flags: CGEventFlags = []) -> CGEvent? {
        guard emission.dx.isFinite, emission.dy.isFinite else { return nil }
        remainderX += emission.dx
        remainderY += emission.dy
        let closes: Bool
        switch emission.phase {
        case .ended, .cancelled, .momentumEnded: closes = true
        default: closes = false
        }
        let rawX = closes ? remainderX.rounded() : remainderX.rounded(.towardZero)
        let rawY = closes ? remainderY.rounded() : remainderY.rounded(.towardZero)
        let x = Int32(min(Double(Int32.max), max(Double(Int32.min), rawX)))
        let y = Int32(min(Double(Int32.max), max(Double(Int32.min), rawY)))
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: y, wheel2: x, wheel3: 0) else { return nil }
        remainderX -= Double(x)
        remainderY -= Double(y)
        if emission.phase == .cancelled || emission.phase == .momentumEnded { reset() }
        event.location = point
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: glideEventMarker)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // The line setter also rewrites point/fixed fields (observed with real CGEvents).
        // Set line values FIRST, then restore precise fractions and pixels LAST.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((Double(y) / 10).rounded()))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((Double(x) / 10).rounded()))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(y) / 10)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(x) / 10)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(y))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(x))
        let phases: (scroll: Int64, momentum: Int64)
        switch emission.phase {
        case .began: phases = (1, 0)
        case .changed: phases = (2, 0)
        case .ended: phases = (4, 0)
        case .cancelled: phases = (8, 0)
        case .momentumBegan: phases = (0, 1)
        case .momentumChanged: phases = (0, 2)
        case .momentumEnded: phases = (0, 3)
        }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases.scroll)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phases.momentum)
        return event
    }
}
