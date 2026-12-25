import Foundation

/// Main-thread owned. Notifications drive transitions; the existing slow refresh is
/// only a fallback. Readiness retries are finite and never create taps while locked.
final class SessionLifecycleCoordinator {
    struct State: Equatable {
        var locked = false
        var sleeping = false
        var inactive = false
        var isBlocked: Bool { locked || sleeping || inactive }
    }
    enum Event { case locked, unlocked, willSleep, didWake, resignedActive, becameActive }

    private(set) var state = State()
    var onChange: ((State) -> Void)?
    private let isLocked: () -> Bool
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let retryDelays: [TimeInterval] = [0.1, 0.2, 0.4, 0.8, 1.5]
    private var generation: UInt64 = 0
    private var retryScheduled = false

    init(isLocked: @escaping () -> Bool = { SessionAccessState.screenIsLocked },
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.isLocked = isLocked
        self.schedule = schedule
    }

    func handle(_ event: Event) {
        var next = state
        switch event {
        case .locked: next.locked = true
        case .willSleep: next.sleeping = true
        case .resignedActive: next.inactive = true
        case .unlocked: break // Never trust a notification alone as permission to resume.
        case .didWake: next.sleeping = false
        case .becameActive: next.inactive = false
        }
        switch event {
        case .locked, .willSleep, .resignedActive:
            cancelRetries()
            publish(next)
        case .unlocked, .didWake, .becameActive:
            // Reconcile before publishing, so a wake cannot briefly resume a locked session.
            next.locked = isLocked()
            publish(next)
            if !next.isBlocked { cancelRetries() }
            else if !next.sleeping && !next.inactive && !retryScheduled { retry(index: 0) }
        }
    }

    func refresh() {
        var next = state
        next.locked = isLocked()
        publish(next)
        if !next.isBlocked { cancelRetries() }
        // This slow fallback also handles a missing unlock notification. Sleep and
        // inactive-session gates are only cleared by their matching events.
    }

    private func retry(index: Int) {
        guard index < retryDelays.count else { return }
        retryScheduled = true
        let expected = generation
        schedule(retryDelays[index]) { [weak self] in
            guard let self, expected == self.generation else { return }
            self.retryScheduled = false
            var next = self.state
            next.locked = self.isLocked()
            self.publish(next)
            if !next.isBlocked { self.cancelRetries() }
            else if !next.sleeping && !next.inactive { self.retry(index: index + 1) }
        }
    }

    private func cancelRetries() {
        generation &+= 1
        retryScheduled = false
    }
    private func publish(_ next: State) {
        guard next != state else { return }
        state = next
        onChange?(next)
    }
}
