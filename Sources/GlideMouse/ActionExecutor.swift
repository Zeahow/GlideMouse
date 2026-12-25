import AppKit
import MouseCore

let glideEventMarker: Int64 = 0x474C4944454D4F55

final class ActionExecutor {
    enum Outcome: Equatable { case submitted, cancelled, targetChanged, unavailable, sessionLocked }
    private let queue = DispatchQueue(label: "local.GlideMouse.actions", qos: .userInteractive)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var acceptingActions = true
    private let schedule: ((@escaping () -> Void) -> Void)?
    private let currentPID: () -> pid_t?
    private let isLocked: () -> Bool
    private let postEvent: (CGEvent) -> Void

    init(schedule: ((@escaping () -> Void) -> Void)? = nil,
         currentPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         isLocked: @escaping () -> Bool = { SessionAccessState.screenIsLocked },
         postEvent: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.schedule = schedule
        self.currentPID = currentPID
        self.isLocked = isLocked
        self.postEvent = postEvent
    }

    /// Lifecycle changes retire queued work. A committed pair completes without
    /// making the caller wait for system posting.
    func invalidatePending() {
        lock.lock()
        generation &+= 1
        lock.unlock()
    }

    func setAcceptingActions(_ enabled: Bool) {
        lock.lock()
        acceptingActions = enabled
        generation &+= 1
        lock.unlock()
    }

    /// Run outside the event-tap callback: no scripting, disk I/O, or waits in that callback.
    func execute(_ action: MouseAction, at point: CGPoint, targetPID: pid_t?,
                 completion: @escaping (Outcome) -> Void = { _ in }) {
        lock.lock()
        let token = generation
        lock.unlock()
        let operation = {
            let events = Self.events(for: action, at: point)
            // System queries and posting may block: NEVER hold the cancellation
            // lock across them. Commit a complete pair under a short numeric lock.
            let contextFailure: Outcome?
            if self.isLocked() { contextFailure = .sessionLocked }
            else if (action == .back || action == .forward || action == .middleClick)
                && (targetPID == nil || self.currentPID() != targetPID) { contextFailure = .targetChanged }
            else if events.count != 2 { contextFailure = .unavailable }
            else { contextFailure = nil }
            self.lock.lock()
            let outcome: Outcome = token != self.generation || !self.acceptingActions
                ? .cancelled : contextFailure ?? .submitted
            self.lock.unlock()
            // Once committed, finish both events even if cancellation occurs in
            // between. Already committed input cannot be retracted safely.
            if outcome == .submitted { for event in events { self.postEvent(event) } }
            completion(outcome)
        }
        if let schedule { schedule(operation) }
        else { queue.async(execute: DispatchWorkItem(block: operation)) }
    }

    /// Construction is shared by release code and non-posting regression tests.
    static func events(for action: MouseAction, at point: CGPoint) -> [CGEvent] {
        if action == .middleClick {
            guard let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(mouseEventSource: source, mouseType: .otherMouseDown,
                                     mouseCursorPosition: point, mouseButton: .center),
                  let up = CGEvent(mouseEventSource: source, mouseType: .otherMouseUp,
                                   mouseCursorPosition: point, mouseButton: .center) else { return [] }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.setIntegerValueField(.eventSourceUserData, value: glideEventMarker)
            }
            return [down, up]
        }
        let key: CGKeyCode
        let flags: CGEventFlags
        switch action {
        case .previousSpace: key = 123; flags = .maskControl
        case .nextSpace: key = 124; flags = .maskControl
        case .missionControl: key = 126; flags = .maskControl
        case .back: key = 33; flags = .maskCommand
        case .forward: key = 30; flags = .maskCommand
        case .middleClick: return []
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return [] }
        for event in [down, up] {
            // Arrow keys carry Function/NumericPad identity bits from Quartz.
            // Replacing the entire flags value with Control erases that identity.
            let identity = (key == 123 || key == 124 || key == 126)
                ? event.flags.intersection([.maskSecondaryFn, .maskNumericPad]) : []
            event.flags = flags.union(identity)
            event.setIntegerValueField(.eventSourceUserData, value: glideEventMarker)
        }
        return [down, up]
    }
}
