import Foundation

public enum ScrollEmissionPhase: Equatable {
    case began, changed, ended, cancelled, momentumBegan, momentumChanged, momentumEnded
}

public struct ScrollEmission: Equatable {
    public var dx: Double
    public var dy: Double
    public var phase: ScrollEmissionPhase
    public init(dx: Double = 0, dy: Double = 0, phase: ScrollEmissionPhase) {
        self.dx = dx; self.dy = dy; self.phase = phase
    }
}

/// An independent displacement-conserving filter with explicit native scroll lifecycle.
/// It does not add a second velocity/acceleration model to OS-accelerated wheel input.
public struct SmoothScrollSession {
    private enum State { case idle, touching, momentum }
    private var state = State.idle
    private var smoother = ScrollSmoother()
    private var lastInput = 0.0
    private var lastTick = 0.0
    private var emittedBegin = false
    private var emittedMomentumBegin = false
    private let inputGrace = 0.080

    public init() {}
    public var isActive: Bool { state != .idle }

    @discardableResult
    public mutating func feed(dx: Double, dy: Double, at time: Double) -> [ScrollEmission] {
        guard dx.isFinite, dy.isFinite, time.isFinite, dx != 0 || dy != 0 else { return [] }
        var transitions: [ScrollEmission] = []
        if state == .momentum {
            transitions.append(ScrollEmission(phase: .momentumEnded))
            state = .touching
            emittedBegin = false
            emittedMomentumBegin = false
        }
        if state == .idle {
            state = .touching
            emittedBegin = false
            lastTick = time
        }
        smoother.cancelOpposing(dx: dx, dy: dy)
        smoother.add(dx: dx, dy: dy)
        lastInput = max(lastInput, time)
        return transitions
    }

    public mutating func advance(to time: Double) -> [ScrollEmission] {
        guard isActive, time.isFinite, time >= lastTick else { return [] }
        let dt = min(0.05, max(0, time - lastTick))
        guard dt > 0 else { return [] }
        lastTick = time
        var output: [ScrollEmission] = []
        if state == .touching, emittedBegin, time - lastInput >= inputGrace {
            output.append(ScrollEmission(phase: .ended))
            state = .momentum
            emittedMomentumBegin = false
        }
        if smoother.hasPending {
            let step = smoother.step(deltaTime: dt)
            if state == .touching {
                output.append(ScrollEmission(dx: step.dx, dy: step.dy,
                                             phase: emittedBegin ? .changed : .began))
                emittedBegin = true
            } else {
                output.append(ScrollEmission(dx: step.dx, dy: step.dy,
                                             phase: emittedMomentumBegin ? .momentumChanged : .momentumBegan))
                emittedMomentumBegin = true
            }
        }
        if !smoother.hasPending {
            if state == .touching, emittedBegin { output.append(ScrollEmission(phase: .ended)) }
            if state == .momentum { output.append(ScrollEmission(phase: .momentumEnded)) }
            reset()
        }
        return output
    }

    public mutating func cancel() -> [ScrollEmission] {
        let phase: ScrollEmissionPhase?
        switch state {
        case .idle: phase = nil
        case .touching: phase = emittedBegin ? .cancelled : nil
        case .momentum: phase = emittedMomentumBegin ? .momentumEnded : nil
        }
        reset()
        return phase.map { [ScrollEmission(phase: $0)] } ?? []
    }

    private mutating func reset() {
        smoother.reset()
        state = .idle
        emittedBegin = false
        emittedMomentumBegin = false
        lastInput = 0
        lastTick = 0
    }
}
