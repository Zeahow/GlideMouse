import AppKit
import MouseCore

/// The tap submits value snapshots only. Filtering, timers, event construction and
/// posting live on this independent serial queue, never under the ingress lock.
final class ScrollOutputWorker {
    private struct Context: Equatable {
        var point: CGPoint
        var flags: CGEventFlags
    }
    private struct WheelInput {
        var dx: Double
        var dy: Double
        var time: TimeInterval
        var context: Context
        var generation: UInt64
    }
    private struct MiddleInput {
        var emission: ScrollEmission
        var context: Context
        var generation: UInt64
    }
    private enum Input {
        case wheel(WheelInput)
        case middle(MiddleInput)
    }
    private enum Stream { case wheel, middle }

    // A small, bounded mailbox preserves direction changes and target/modifier
    // boundaries instead of coalescing unrelated input into a different target.
    private static let capacity = 16
    private static let maximumDisplacement = Double(Int32.max)
    private let queue: DispatchQueue
    private let ingressLock = NSLock()
    private var pending: [Input] = []
    private var drainScheduled = false
    private var dirty = false
    private var wheelGeneration: UInt64 = 0
    private var middleGeneration: UInt64 = 0
    private var stopped = false
    private let clock: () -> TimeInterval
    private let isLocked: () -> Bool
    private let flagsSource: () -> CGEventFlags
    private let liveLocation: () -> CGPoint?
    private let postEvent: (CGEvent) -> Void
    private let automaticTicks: Bool

    // Output-queue-owned state, including the actual posted native lifecycles.
    private var session = SmoothScrollSession()
    private var wheelBuilder = ScrollEventBuilder()
    private var middleBuilder = ScrollEventBuilder()
    private var timer: DispatchSourceTimer?
    private var outputWheelGeneration: UInt64 = 0
    private var outputMiddleGeneration: UInt64 = 0
    private var wheelContext = Context(point: .zero, flags: [])
    private var middleContext = Context(point: .zero, flags: [])
    private var wheelPhase: ScrollEmissionPhase?
    private var middleActive = false
    private var remainingX = 0.0
    private var remainingY = 0.0

    convenience init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                     isLocked: @escaping () -> Bool = { SessionAccessState.screenIsLocked },
                     flagsSource: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) },
                     liveLocation: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
                     postEvent: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.init(queue: DispatchQueue(label: "local.GlideMouse.scroll-output", qos: .userInteractive),
                  automaticTicks: true, clock: clock, isLocked: isLocked,
                  flagsSource: flagsSource, liveLocation: liveLocation, postEvent: postEvent)
    }

    private init(queue: DispatchQueue, automaticTicks: Bool, clock: @escaping () -> TimeInterval,
                 isLocked: @escaping () -> Bool, flagsSource: @escaping () -> CGEventFlags,
                 liveLocation: @escaping () -> CGPoint?, postEvent: @escaping (CGEvent) -> Void) {
        self.queue = queue
        self.automaticTicks = automaticTicks
        self.clock = clock
        self.isLocked = isLocked
        self.flagsSource = flagsSource
        self.liveLocation = liveLocation
        self.postEvent = postEvent
        pending.reserveCapacity(Self.capacity)
    }

    deinit { timer?.cancel() }

    func feedWheel(dx: Double, dy: Double, at time: TimeInterval,
                   point: CGPoint, flags: CGEventFlags) {
        guard Self.valid(dx: dx, dy: dy, point: point), time.isFinite,
              dx != 0 || dy != 0 else { return }
        ingressLock.lock()
        defer { ingressLock.unlock() }
        guard !stopped else { return }
        let context = Context(point: point, flags: flags)
        if let last = pending.last, case var .wheel(input) = last,
           input.context == context, input.generation == wheelGeneration,
           Self.sameDirection(input.dx, dx), Self.sameDirection(input.dy, dy) {
            let x = input.dx + dx
            let y = input.dy + dy
            guard Self.valid(dx: x, dy: y, point: point) else { return }
            input.dx = x; input.dy = y; input.time = max(input.time, time)
            pending[pending.count - 1] = .wheel(input)
        } else {
            // Reject mailbox overflow rather than retaining an unbounded stream
            // or silently moving old displacement to a new cursor target.
            guard pending.count < Self.capacity else { return }
            pending.append(.wheel(WheelInput(dx: dx, dy: dy, time: time,
                                            context: context, generation: wheelGeneration)))
        }
        wakeLocked()
    }

    func cancelWheel() {
        ingressLock.lock()
        defer { ingressLock.unlock() }
        guard !stopped else { return }
        wheelGeneration &+= 1
        pending.removeAll { if case .wheel = $0 { return true }; return false }
        wakeLocked()
    }

    func middle(dx: Double, dy: Double, phase: ScrollEmissionPhase,
                at point: CGPoint, flags: CGEventFlags) {
        guard Self.valid(dx: dx, dy: dy, point: point) else { return }
        switch phase {
        case .began, .changed, .ended, .cancelled: break
        default: return // Middle dragging has no independent momentum lifecycle.
        }
        ingressLock.lock()
        defer { ingressLock.unlock() }
        guard !stopped else { return }
        let context = Context(point: point, flags: flags)
        if phase == .changed, let last = pending.last, case var .middle(input) = last,
           input.generation == middleGeneration, input.context == context,
           input.emission.phase == .began || input.emission.phase == .changed {
            let x = input.emission.dx + dx
            let y = input.emission.dy + dy
            guard Self.valid(dx: x, dy: y, point: point) else { return }
            input.emission.dx = x; input.emission.dy = y
            pending[pending.count - 1] = .middle(input)
        } else {
            if pending.count == Self.capacity {
                // In particular, NEVER drop a terminal phase and leave a posted
                // begin hanging. Retire this middle generation on backpressure.
                middleGeneration &+= 1
                pending.removeAll { if case .middle = $0 { return true }; return false }
                // A mailbox containing only wheels has no middle begin to retire.
                // Reserve room for its terminal/begin by retiring wheel backlog.
                if pending.count == Self.capacity {
                    wheelGeneration &+= 1
                    pending.removeAll()
                }
            }
            pending.append(.middle(MiddleInput(emission: ScrollEmission(dx: dx, dy: dy, phase: phase),
                                              context: context, generation: middleGeneration)))
        }
        wakeLocked()
    }

    func cancelAll() { invalidateAll(shutdown: false) }
    func shutdown() { invalidateAll(shutdown: true) }

    private func invalidateAll(shutdown: Bool) {
        ingressLock.lock()
        defer { ingressLock.unlock() }
        guard !stopped else { return }
        stopped = shutdown
        wheelGeneration &+= 1
        middleGeneration &+= 1
        pending.removeAll(keepingCapacity: true)
        wakeLocked()
    }

    // Called only under the short numeric ingress lock. The latch stays set
    // throughout a drain, even if a post blocks, so producers enqueue no work items.
    private func wakeLocked() {
        dirty = true
        guard !drainScheduled else { return }
        drainScheduled = true
        queue.async { self.drain() }
    }

    private func drain() {
        dispatchPrecondition(condition: .onQueue(queue))
        ingressLock.lock()
        let inputs = pending
        pending.removeAll(keepingCapacity: true)
        dirty = false
        ingressLock.unlock()
        reconcileCancellation()
        for input in inputs {
            switch input {
            case let .wheel(value): consume(value)
            case let .middle(value): consume(value)
            }
        }
        // Catch invalidation during a blocked post before accepting the next batch.
        reconcileCancellation()
        updateTimer()
        ingressLock.lock()
        if dirty {
            queue.async { self.drain() }
        } else {
            drainScheduled = false
        }
        ingressLock.unlock()
    }

    private func consume(_ input: WheelInput) {
        guard allowed(input.generation, stream: .wheel), unlocked() else { return }
        reconcileCancellation()
        guard allowed(input.generation, stream: .wheel) else { return }
        // Mirror the session's per-axis opposing-tail cancellation and reject
        // accumulated output overflow, not just overflow in the ingress mailbox.
        let x = Self.sameDirection(remainingX, input.dx) ? remainingX + input.dx : input.dx
        let y = Self.sameDirection(remainingY, input.dy) ? remainingY + input.dy : input.dy
        guard Self.valid(dx: x, dy: y, point: input.context.point) else { return }
        remainingX = x; remainingY = y
        let transitions = session.feed(dx: input.dx, dy: input.dy, at: input.time)
        // Preserve the old momentum's flags and saved-point fallback before
        // adopting new input context; actual output still samples the live pointer.
        for emission in transitions { emitWheel(emission, generation: input.generation) }
        wheelContext = input.context
    }

    private func consume(_ input: MiddleInput) {
        guard allowed(input.generation, stream: .middle), unlocked() else { return }
        reconcileCancellation()
        guard allowed(input.generation, stream: .middle) else { return }
        if input.emission.phase == .began, middleActive {
            closeMiddle(generation: input.generation)
        }
        var emission = input.emission
        if emission.phase == .changed, !middleActive { emission.phase = .began }
        if emission.phase == .ended || emission.phase == .cancelled {
            guard middleActive else { return }
        }
        middleContext = input.context
        emitMiddle(emission, generation: input.generation)
    }

    private func tick(at time: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(queue))
        reconcileCancellation()
        guard session.isActive, unlocked() else { updateTimer(); return }
        if !flagsSource().intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty {
            cancelWheel()
            reconcileCancellation()
            return
        }
        let generation = outputWheelGeneration
        for emission in session.advance(to: time) {
            remainingX -= emission.dx; remainingY -= emission.dy
            emitWheel(emission, generation: generation)
        }
        if !session.isActive { remainingX = 0; remainingY = 0 }
        reconcileCancellation()
        updateTimer()
    }

    private func updateTimer() {
        if !session.isActive {
            timer?.cancel()
            timer = nil
        } else if automaticTicks, timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + .nanoseconds(8_333_333),
                            repeating: .nanoseconds(8_333_333), leeway: .milliseconds(1))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.tick(at: self.clock())
            }
            timer = source
            source.resume()
        }
    }

    private func reconcileCancellation() {
        ingressLock.lock()
        let wheel = wheelGeneration
        let middle = middleGeneration
        ingressLock.unlock()
        if outputWheelGeneration != wheel {
            outputWheelGeneration = wheel
            _ = session.cancel()
            remainingX = 0; remainingY = 0
            updateTimer()
            closeWheel(generation: wheel)
            wheelBuilder.reset()
        }
        if outputMiddleGeneration != middle {
            outputMiddleGeneration = middle
            closeMiddle(generation: middle)
            middleBuilder.reset()
        }
    }

    private func closeWheel(generation: UInt64) {
        guard let phase = wheelPhase else { return }
        let end: ScrollEmissionPhase = phase == .began || phase == .changed ? .cancelled : .momentumEnded
        emitWheel(ScrollEmission(phase: end), generation: generation, closing: true)
    }

    private func closeMiddle(generation: UInt64) {
        guard middleActive else { return }
        emitMiddle(ScrollEmission(phase: .cancelled), generation: generation, closing: true)
    }

    private func emitWheel(_ original: ScrollEmission, generation: UInt64, closing: Bool = false) {
        guard allowed(generation, stream: .wheel, closing: closing), unlocked() else { return }
        var emission = original
        if emission.phase == .changed, wheelPhase == nil { emission.phase = .began }
        if emission.phase == .momentumChanged, wheelPhase == nil { emission.phase = .momentumBegan }
        if emission.phase == .ended || emission.phase == .cancelled || emission.phase == .momentumEnded {
            guard wheelPhase != nil else { return }
        }
        guard let event = wheelBuilder.event(for: emission, at: outputPoint(fallback: wheelContext.point),
                                             flags: wheelContext.flags),
              unlocked(), allowed(generation, stream: .wheel, closing: closing) else { return }
        // Cancellation never waits on this call. Once committed here a post is
        // in flight; a later cancellation closes it on this queue, not the tap.
        postEvent(event)
        switch emission.phase {
        case .began, .changed, .momentumBegan, .momentumChanged: wheelPhase = emission.phase
        case .ended, .cancelled, .momentumEnded: wheelPhase = nil
        }
    }

    private func emitMiddle(_ emission: ScrollEmission, generation: UInt64, closing: Bool = false) {
        guard allowed(generation, stream: .middle, closing: closing), unlocked(),
              let event = middleBuilder.event(for: emission, at: outputPoint(fallback: middleContext.point),
                                              flags: middleContext.flags),
              unlocked(), allowed(generation, stream: .middle, closing: closing) else { return }
        postEvent(event)
        middleActive = emission.phase == .began || emission.phase == .changed
        if !middleActive { middleBuilder.reset() }
    }

    // Fresh synthetic scrolls follow the current pointer, not a possibly stale
    // input location. Sampling (including its CGEvent construction) is output-only;
    // the immutable ingress snapshot remains a deterministic fallback.
    private func outputPoint(fallback: CGPoint) -> CGPoint {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let point = liveLocation(), point.x.isFinite, point.y.isFinite else { return fallback }
        return point
    }

    private func allowed(_ generation: UInt64, stream: Stream, closing: Bool = false) -> Bool {
        ingressLock.lock()
        defer { ingressLock.unlock() }
        let current = stream == .wheel ? wheelGeneration : middleGeneration
        return generation == current && (closing || !stopped)
    }

    // Lock-state queries are also output-only. Discard both active and queued
    // motion while locked so unlocking cannot replay the old session's tail.
    private func unlocked() -> Bool {
        guard isLocked() else { return true }
        ingressLock.lock()
        wheelGeneration &+= 1
        middleGeneration &+= 1
        pending.removeAll(keepingCapacity: true)
        outputWheelGeneration = wheelGeneration
        outputMiddleGeneration = middleGeneration
        ingressLock.unlock()
        _ = session.cancel()
        wheelBuilder.reset(); middleBuilder.reset()
        wheelPhase = nil; middleActive = false
        remainingX = 0; remainingY = 0
        updateTimer()
        return false
    }

    private static func valid(dx: Double, dy: Double, point: CGPoint) -> Bool {
        dx.isFinite && dy.isFinite && point.x.isFinite && point.y.isFinite
            && abs(dx) <= maximumDisplacement && abs(dy) <= maximumDisplacement
    }
    private static func sameDirection(_ a: Double, _ b: Double) -> Bool {
        a == 0 || b == 0 || a.sign == b.sign
    }

    #if GLIDE_ENABLE_TEST_HOOKS
    /// Construction-only tests inject a serial queue, all system sources and a
    /// recorder instead of CGEvent.post. The real worker always enables its timer.
    convenience init(testQueue: DispatchQueue, clock: @escaping () -> TimeInterval = { 0 },
                     isLocked: @escaping () -> Bool = { false },
                     flagsSource: @escaping () -> CGEventFlags = { [] },
                     liveLocation: @escaping () -> CGPoint? = { nil },
                     postEvent: @escaping (CGEvent) -> Void) {
        self.init(queue: testQueue, automaticTicks: false, clock: clock, isLocked: isLocked,
                  flagsSource: flagsSource, liveLocation: liveLocation, postEvent: postEvent)
    }
    var testIngress: (pending: Int, scheduledDrains: Int, capacity: Int) {
        ingressLock.lock()
        defer { ingressLock.unlock() }
        return (pending.count, drainScheduled ? 1 : 0, Self.capacity)
    }
    func testAdvance(to time: TimeInterval) { queue.async { self.tick(at: time) } }
    func testBarrier() { queue.sync {} }
    var testSessionActive: Bool { queue.sync { session.isActive } }
    var testTimerActive: Bool { queue.sync { timer != nil } }
    #endif
}
