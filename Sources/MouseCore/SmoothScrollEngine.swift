import Foundation

public enum ScrollPhase: Equatable {
    case began, changed, ended, cancelled, momentumBegan, momentumChanged, momentumEnded
}

/// One finished integer-pixel frame, ready to become a platform event.
public struct ScrollFrame: Equatable {
    public var dx: Int32
    public var dy: Int32
    public var phase: ScrollPhase
    public init(dx: Int32 = 0, dy: Int32 = 0, phase: ScrollPhase) {
        self.dx = dx; self.dy = dy; self.phase = phase
    }
}

public struct ScrollSample: Equatable {
    public var dx: Double
    public var dy: Double
    public var time: Double
    public init(dx: Double, dy: Double, time: Double) {
        self.dx = dx; self.dy = dy; self.time = time
    }
}

/// Converts fractional displacement into integer pixels while carrying the
/// fraction forward. Active frames never round to zero; terminal frames carry
/// no displacement at all.
public struct PixelScrollAccumulator {
    private var remainderX = 0.0
    private var remainderY = 0.0

    public init() {}

    /// Truncates toward zero, returning nil for a sub-pixel frame.
    public mutating func take(dx: Double, dy: Double) -> (dx: Int32, dy: Int32)? {
        guard dx.isFinite, dy.isFinite else { return nil }
        remainderX += dx
        remainderY += dy
        let x = Self.clamp(remainderX.rounded(.towardZero))
        let y = Self.clamp(remainderY.rounded(.towardZero))
        guard x != 0 || y != 0 else { return nil }
        remainderX -= Double(x)
        remainderY -= Double(y)
        return (x, y)
    }

    /// Rounds the carried fraction to the nearest pixel, leaving any sub-pixel
    /// residual in place so later phases keep the total exact.
    public mutating func settle() -> (dx: Int32, dy: Int32)? {
        let x = Self.clamp(remainderX.rounded())
        let y = Self.clamp(remainderY.rounded())
        guard x != 0 || y != 0 else { return nil }
        remainderX -= Double(x)
        remainderY -= Double(y)
        return (x, y)
    }

    public mutating func reset() {
        remainderX = 0
        remainderY = 0
    }

    private static func clamp(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(min(Double(Int32.max), max(Double(Int32.min), value)))
    }
}

/// Single owner of smoothed wheel output: pending displacement, sub-pixel
/// rounding, phase lifecycle and frame pacing. Inputs enter as a batch; every
/// method returns finished integer-pixel frames, so callers only transport and
/// post them. Nothing else mirrors this state.
public struct SmoothScrollEngine {
    private enum State { case idle, touching, momentum }

    private var state = State.idle
    private var smoother = ScrollSmoother()
    private var pixels = PixelScrollAccumulator()
    private var lastInput = 0.0
    private var lastTick = 0.0
    private var emittedBegin = false
    private var emittedMomentumBegin = false
    private static let inputGrace = 0.080
    private static let frameInterval = 1.0 / 120.0

    public init() {}

    public var isActive: Bool { state != .idle }
    public var awaitingFirstFrame: Bool { state == .touching && !emittedBegin }

    /// Applies a batch of wheel samples in arrival order. Returns any closing
    /// frames of an interrupted momentum tail plus the fresh first frame.
    public mutating func input(_ samples: [ScrollSample]) -> [ScrollFrame] {
        var frames: [ScrollFrame] = []
        var latestTime: Double?
        for sample in samples {
            guard sample.dx.isFinite, sample.dy.isFinite, sample.time.isFinite,
                  sample.dx != 0 || sample.dy != 0 else { continue }
            let pending = smoother.pending
            let nextX = Self.sameDirection(pending.dx, sample.dx) ? pending.dx + sample.dx : sample.dx
            let nextY = Self.sameDirection(pending.dy, sample.dy) ? pending.dy + sample.dy : sample.dy
            guard abs(nextX) <= Double(Int32.max), abs(nextY) <= Double(Int32.max) else { continue }
            if state == .momentum {
                // The tail's pending displacement continues under the new gesture;
                // only its lifecycle closes here.
                if emittedMomentumBegin {
                    if let settled = pixels.settle() {
                        frames.append(ScrollFrame(dx: settled.dx, dy: settled.dy, phase: .momentumChanged))
                    }
                    frames.append(ScrollFrame(phase: .momentumEnded))
                }
                state = .touching
                emittedBegin = false
                emittedMomentumBegin = false
            }
            if state == .idle {
                state = .touching
                emittedBegin = false
                lastTick = sample.time
            }
            smoother.cancelOpposing(dx: sample.dx, dy: sample.dy)
            smoother.add(dx: sample.dx, dy: sample.dy)
            lastInput = max(lastInput, sample.time)
            latestTime = sample.time
        }
        // Fresh input emits its first frame now instead of waiting for the next
        // timer tick. The frame clock stays at input time, so the following
        // advance measures only real elapsed time.
        guard let time = latestTime, awaitingFirstFrame, smoother.hasPending else { return frames }
        lastTick = time
        let step = smoother.step(deltaTime: Self.frameInterval)
        if let frame = activeFrame(dx: step.dx, dy: step.dy) { frames.append(frame) }
        if !smoother.hasPending { finishTouch(into: &frames) }
        return frames
    }

    /// Advances by real elapsed time, emitting changed/momentum/terminal frames.
    public mutating func advance(to time: Double) -> [ScrollFrame] {
        guard isActive, time.isFinite, time >= lastTick else { return [] }
        let dt = min(0.05, max(0, time - lastTick))
        guard dt > 0 else { return [] }
        lastTick = time
        var frames: [ScrollFrame] = []
        if state == .touching, emittedBegin, time - lastInput >= Self.inputGrace {
            if let settled = pixels.settle() {
                frames.append(ScrollFrame(dx: settled.dx, dy: settled.dy, phase: .changed))
            }
            frames.append(ScrollFrame(phase: .ended))
            state = .momentum
            emittedMomentumBegin = false
        }
        if smoother.hasPending {
            let step = smoother.step(deltaTime: dt)
            if let frame = activeFrame(dx: step.dx, dy: step.dy) { frames.append(frame) }
        }
        if !smoother.hasPending {
            if state == .touching {
                finishTouch(into: &frames)
            } else if state == .momentum {
                finishMomentum(into: &frames)
            }
        }
        return frames
    }

    /// Cancels the active gesture and returns its closing frame, if one is due.
    public mutating func cancel() -> [ScrollFrame] {
        var frames: [ScrollFrame] = []
        switch state {
        case .idle: break
        case .touching:
            if emittedBegin { frames.append(ScrollFrame(phase: .cancelled)) }
        case .momentum:
            if emittedMomentumBegin { frames.append(ScrollFrame(phase: .momentumEnded)) }
        }
        reset()
        return frames
    }

    private mutating func activeFrame(dx: Double, dy: Double) -> ScrollFrame? {
        guard let taken = pixels.take(dx: dx, dy: dy) else { return nil }
        let phase: ScrollPhase
        if state == .touching {
            phase = emittedBegin ? .changed : .began
            emittedBegin = true
        } else {
            phase = emittedMomentumBegin ? .momentumChanged : .momentumBegan
            emittedMomentumBegin = true
        }
        return ScrollFrame(dx: taken.dx, dy: taken.dy, phase: phase)
    }

    private mutating func finishTouch(into frames: inout [ScrollFrame]) {
        if emittedBegin {
            if let settled = pixels.settle() {
                frames.append(ScrollFrame(dx: settled.dx, dy: settled.dy, phase: .changed))
            }
            frames.append(ScrollFrame(phase: .ended))
        }
        reset()
    }

    private mutating func finishMomentum(into frames: inout [ScrollFrame]) {
        if emittedMomentumBegin {
            if let settled = pixels.settle() {
                frames.append(ScrollFrame(dx: settled.dx, dy: settled.dy, phase: .momentumChanged))
            }
            frames.append(ScrollFrame(phase: .momentumEnded))
        }
        reset()
    }

    private mutating func reset() {
        smoother.reset()
        pixels.reset()
        state = .idle
        emittedBegin = false
        emittedMomentumBegin = false
        lastInput = 0
        lastTick = 0
    }

    private static func sameDirection(_ a: Double, _ b: Double) -> Bool {
        a == 0 || b == 0 || a.sign == b.sign
    }
}
