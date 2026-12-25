#if GLIDE_ENABLE_SELF_TEST
import AppKit
import Darwin
import MouseCore

/// Explicit, finite app-driven test. Never observes keyboard input, page contents, or window titles.
/// Runs only with --self-test-output; injects two side drags and restores pointer/desktop state.
@MainActor
final class GestureEndToEndTest {
    private let service: MouseEventService
    private let destination: URL
    private let completion: () -> Void
    private let marker: Int64 = 0x474C494445544553
    private var report = [String: Any]()
    private var originalPointer = CGPoint.zero
    private var originalSpaces = [UInt64]()
    private var previousGestureChanged = false
    private var nextGestureChanged = false
    private let spaces = SpaceStateReader()
    private let pointerProbe = PointerTransmissionProbe()
    private var eventOrdinal: Int64 = 0
    private var postedEventCount = 0
    private var hasStarted = false
    private var hasFinished = false
    private var pendingCallbacks = [DispatchWorkItem]()
    private var lockObserver: NSObjectProtocol?
    #if GLIDE_ENABLE_TEST_HOOKS
    struct TestHooks {
        let isLocked: () -> Bool
        let recordPost: (CGEvent) -> Void
        let recordWarp: (CGPoint) -> CGError
    }
    private var testHooks: TestHooks?
    private(set) var testProbeStopCount = 0
    #endif
    private var sessionIsLocked: Bool {
        #if GLIDE_ENABLE_TEST_HOOKS
        if let testHooks { return testHooks.isLocked() }
        #endif
        return SessionAccessState.screenIsLocked
    }
    private var eventInterval: TimeInterval {
        guard let index = CommandLine.arguments.firstIndex(of: "--self-test-interval"),
              CommandLine.arguments.indices.contains(index + 1),
              let value = Double(CommandLine.arguments[index + 1]), value.isFinite else { return 0.07 }
        return min(0.1, max(0.001, value))
    }

    init(service: MouseEventService, destination: URL, completion: @escaping () -> Void) {
        self.service = service
        self.destination = destination
        self.completion = completion
    }

    #if GLIDE_ENABLE_TEST_HOOKS
    /// Construction-only tests never call run(), start a probe, or write a result file.
    convenience init(service: MouseEventService, destination: URL, testHooks: TestHooks,
                     completion: @escaping () -> Void) {
        self.init(service: service, destination: destination, completion: completion)
        self.testHooks = testHooks
    }
    var testResult: [String: Any] { report }
    var testIsFinished: Bool { hasFinished }
    var testPendingCallbackCount: Int { pendingCallbacks.count }
    func testScheduleInput(_ event: CGEvent, after delay: TimeInterval) {
        precondition(testHooks != nil)
        schedule(after: delay) {
            $0.post(event, marker: 1,
                    tracksMovement: event.type == .mouseMoved || event.type == .otherMouseDragged)
        }
    }
    func testFinish(error: String? = nil, sessionLocked: Bool = false) {
        precondition(testHooks != nil)
        finish(error: error, sessionLocked: sessionLocked)
    }
    func testDeliverLateCallbacks(_ event: CGEvent) {
        precondition(testHooks != nil && hasFinished)
        post(event, marker: 2, tracksMovement: true)
        afterPreviousGesture()
        afterNextGesture()
        ordinaryPointerMovement()
        drag(button: 3, dx: 12, dy: 0)
    }
    #endif

    func run() {
        #if GLIDE_ENABLE_TEST_HOOKS
        precondition(testHooks == nil, "Construction-only tests must not run live input tests.")
        #endif
        guard !hasStarted, !hasFinished else { return }
        hasStarted = true
        // Latch a lock even if the session unlocks before the next scheduled callback.
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(sessionLocked: true) }
        }
        guard canContinue() else { return }
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            finish(error: "App lacks current accessibility/post-event permission; no test input was injected.")
            return
        }
        guard canContinue() else { return }
        pointerProbe.start()
        report["injectedEventIntervalSeconds"] = eventInterval
        originalPointer = CGEvent(source: nil)?.location ?? .zero
        originalSpaces = spaces.currentIDs()
        report["originalSpaces"] = originalSpaces
        service.diagnosticSnapshot { [weak self] before in
            guard let self, self.canContinue() else { return }
            guard before["tapEnabled"] == "true" else {
                self.finish(error: "Actual event tap is not enabled; no test input was injected.")
                return
            }
            self.report["before"] = before
            self.ordinaryPointerMovement()
            self.schedule(after: 0.35) { test in
                test.drag(button: 3, dx: 12, dy: 0)
                test.schedule(after: 1.6) { $0.afterPreviousGesture() }
            }
        }
    }

    private func afterPreviousGesture() {
        guard canContinue() else { return }
        let current = spaces.currentIDs()
        previousGestureChanged = !originalSpaces.isEmpty && current != originalSpaces
        report["spacesAfterPrevious"] = current
        service.diagnosticSnapshot { [weak self] snapshot in
            guard let self, self.canContinue() else { return }
            self.report["afterPreviousGesture"] = snapshot
            self.drag(button: 4, dx: -12, dy: 0)
            self.schedule(after: 1.6) { $0.afterNextGesture() }
        }
    }

    private func afterNextGesture() {
        guard canContinue() else { return }
        let current = spaces.currentIDs()
        let previous = report["spacesAfterPrevious"] as? [UInt64] ?? []
        nextGestureChanged = !previous.isEmpty && current != previous
        report["spacesAfterNext"] = current
        service.diagnosticSnapshot { [weak self] snapshot in
            guard let self, self.canContinue() else { return }
            self.report["afterNextGesture"] = snapshot
            let after = UInt64(snapshot["actionsRecognized"] ?? "0") ?? 0
            let before = (self.report["before"] as? [String: String])?["actionsRecognized"] ?? "0"
            self.report["bothGesturesRecognized"] = after >= (UInt64(before) ?? 0) + 2
                && snapshot["lastRecognizedAction"] == "nextSpace"
            self.report["spaceProbeAvailable"] = !self.originalSpaces.isEmpty
            self.report["atLeastOneActualSpaceSwitch"] = self.previousGestureChanged || self.nextGestureChanged
            if !self.originalSpaces.isEmpty && current != self.originalSpaces {
                // If the first direction hit an edge, undo the second successful move.
                self.drag(button: 3, dx: 12, dy: 0)
                self.schedule(after: 1.6) { $0.finish() }
            } else { self.finish() }
        }
    }

    private func ordinaryPointerMovement() {
        guard canContinue() else { return }
        let origin = CGEvent(source: nil)?.location ?? originalPointer
        for step in 1...3 {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: CGPoint(x: origin.x + Double(step * 2), y: origin.y),
                                      mouseButton: .left) else { continue }
            event.flags = []
            event.setIntegerValueField(.mouseEventDeltaX, value: 2)
            event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            eventOrdinal += 1
            let eventMarker = marker + eventOrdinal
            event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
            schedule(after: Double(step) * eventInterval) {
                $0.post(event, marker: eventMarker, tracksMovement: true)
            }
        }
    }

    private func drag(button: Int, dx: Int64, dy: Int64) {
        guard canContinue() else { return }
        let location = CGEvent(source: nil)?.location ?? originalPointer
        let source = CGEventSource(stateID: .privateState)
        func make(_ type: CGEventType, step: Int) -> CGEvent? {
            let point = CGPoint(x: location.x + Double(dx) * Double(step),
                                y: location.y + Double(dy) * Double(step))
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .center) else { return nil }
            event.flags = []
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            if type == .mouseMoved || type == .otherMouseDragged {
                event.setIntegerValueField(.mouseEventDeltaX, value: dx)
                event.setIntegerValueField(.mouseEventDeltaY, value: dy)
            }
            return event
        }
        let sequence: [(CGEventType, Int)] = [(.otherMouseDown, 0), (.mouseMoved, 1),
                                              (.otherMouseDragged, 2), (.otherMouseDragged, 3), (.otherMouseUp, 3)]
        for (index, sample) in sequence.enumerated() {
            let event = make(sample.0, step: sample.1)
            eventOrdinal += 1
            let eventMarker = marker + eventOrdinal
            event?.setIntegerValueField(.eventSourceUserData, value: eventMarker)
            schedule(after: Double(index) * eventInterval) { test in
                guard let event else { return }
                test.post(event, marker: eventMarker,
                          tracksMovement: sample.0 == .mouseMoved || sample.0 == .otherMouseDragged)
            }
        }
    }

    private func canContinue() -> Bool {
        guard !hasFinished else { return false }
        guard !sessionIsLocked else {
            finish(sessionLocked: true)
            return false
        }
        return true
    }

    private func schedule(after delay: TimeInterval,
                          _ operation: @escaping @MainActor (GestureEndToEndTest) -> Void) {
        guard canContinue() else { return }
        let callback = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.canContinue() else { return }
                operation(self)
            }
        }
        pendingCallbacks.append(callback)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: callback)
    }

    private func post(_ event: CGEvent, marker: Int64, tracksMovement: Bool) {
        guard canContinue() else { return }
        if tracksMovement { pointerProbe.expect(event, marker: marker) }
        // Check at the posting boundary too, not just when this event was scheduled.
        guard canContinue() else { return }
        #if GLIDE_ENABLE_TEST_HOOKS
        if let testHooks { testHooks.recordPost(event) }
        else { event.post(tap: .cghidEventTap) }
        #else
        event.post(tap: .cghidEventTap)
        #endif
        postedEventCount += 1
    }

    private func recordLockedResult() {
        let skipped = postedEventCount == 0
        report["sessionLocked"] = true
        report["skipped"] = skipped
        report["aborted"] = !skipped
        report["pointerRestored"] = false
        report["pointerRestorationSkipped"] = true
        report["desktopRestored"] = NSNull()
        report["error"] = skipped
            ? "Session is locked; system input tests were skipped. No unlock or input injection attempted."
            : "Session locked during the test; aborted after posting \(postedEventCount) synthetic events. Pending input and restoration were canceled; no unlock attempted."
    }

    private func finish(error: String? = nil, sessionLocked: Bool = false) {
        guard !hasFinished else { return }
        // Terminal before canceling: already-enqueued work and diagnostic replies must no-op.
        hasFinished = true
        pendingCallbacks.forEach { $0.cancel() }
        pendingCallbacks.removeAll()
        if let lockObserver {
            DistributedNotificationCenter.default().removeObserver(lockObserver)
            self.lockObserver = nil
        }
        report["postedEventCount"] = postedEventCount
        report["pointerTransmission"] = pointerProbe.summary()
        pointerProbe.stop()
        #if GLIDE_ENABLE_TEST_HOOKS
        if testHooks != nil { testProbeStopCount += 1 }
        #endif
        if sessionLocked || sessionIsLocked {
            recordLockedResult()
        } else if let error {
            report["error"] = error
        } else {
            #if GLIDE_ENABLE_TEST_HOOKS
            let current = testHooks == nil ? spaces.currentIDs() : []
            #else
            let current = spaces.currentIDs()
            #endif
            report["finalSpaces"] = current
            report["desktopRestored"] = originalSpaces.isEmpty ? NSNull() : (current == originalSpaces) as Any
            // A lock can occur during terminal cleanup; never warp into a locked session.
            if sessionIsLocked {
                recordLockedResult()
            } else {
                #if GLIDE_ENABLE_TEST_HOOKS
                let restored = testHooks.map { $0.recordWarp(originalPointer) }
                    ?? CGWarpMouseCursorPosition(originalPointer)
                #else
                let restored = CGWarpMouseCursorPosition(originalPointer)
                #endif
                report["pointerRestored"] = restored == .success
            }
        }
        report["scope"] = "One finite test; no keyboard input/page/window content recorded. Synthetic input is not a physical-mouse test."
        #if GLIDE_ENABLE_TEST_HOOKS
        if testHooks != nil {
            completion()
            return
        }
        #endif
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            try data.write(to: destination, options: .withoutOverwriting)
        } catch { fputs("One-shot self-test result could not be saved.\n", stderr) }
        completion()
    }
}

/// Finite passive probe of test-generated pointer events only. Never subscribes to keys.
private final class PointerTransmissionProbe {
    private struct Expected {
        var type: CGEventType
        var point: CGPoint
        var dx: Int64
        var dy: Int64
        var timestamp: Double
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var expected = [Int64: Expected]()
    private var observed = Set<Int64>()
    private var changedEvents = 0
    private var maximumLatencyMS = 0.0

    func start() {
        let callback: CGEventTapCallBack = { _, _, event, context in
            if let context { Unmanaged<PointerTransmissionProbe>.fromOpaque(context).takeUnretainedValue().receive(event) }
            return Unmanaged.passUnretained(event)
        }
        tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
                                options: .listenOnly, eventsOfInterest: PointerGestureInput.movementMask,
                                callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) {
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }
    func expect(_ event: CGEvent, marker: Int64) {
        guard expected.count < 32 else { return }
        expected[marker] = Expected(type: event.type, point: event.location,
                                    dx: event.getIntegerValueField(.mouseEventDeltaX),
                                    dy: event.getIntegerValueField(.mouseEventDeltaY),
                                    timestamp: ProcessInfo.processInfo.systemUptime)
    }
    private func receive(_ event: CGEvent) {
        let marker = event.getIntegerValueField(.eventSourceUserData)
        guard let expected = expected[marker], observed.insert(marker).inserted else { return }
        if event.type != expected.type || event.location != expected.point
            || event.getIntegerValueField(.mouseEventDeltaX) != expected.dx
            || event.getIntegerValueField(.mouseEventDeltaY) != expected.dy { changedEvents += 1 }
        maximumLatencyMS = max(maximumLatencyMS, (ProcessInfo.processInfo.systemUptime - expected.timestamp) * 1000)
    }
    func summary() -> [String: Any] {
        ["probeAvailable": tap != nil, "expected": expected.count, "observed": observed.count,
         "missingEvents": expected.count - observed.count, "changedMovementEvents": changedEvents,
         "maxDeliveryLatencyMS": maximumLatencyMS]
    }
    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        tap = nil; source = nil
    }
}

/// Optional diagnostic SPI, only used to verify desktop IDs; no window content is read.
private final class SpaceStateReader {
    private typealias Connection = @convention(c) () -> UInt32
    private typealias Spaces = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private let connection: Connection?
    private let spaces: Spaces?
    init() {
        let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        connection = framework.flatMap { dlsym($0, "SLSMainConnectionID") ?? dlsym($0, "CGSMainConnectionID") }
            .map { unsafeBitCast($0, to: Connection.self) }
        spaces = framework.flatMap { dlsym($0, "SLSCopyManagedDisplaySpaces") ?? dlsym($0, "CGSCopyManagedDisplaySpaces") }
            .map { unsafeBitCast($0, to: Spaces.self) }
    }
    func currentIDs() -> [UInt64] {
        guard let connection, let spaces,
              let array = spaces(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return array.compactMap { item in
            let space = item["Current Space"] as? [String: Any]
            return (space?["ManagedSpaceID"] as? NSNumber)?.uint64Value
                ?? (space?["id64"] as? NSNumber)?.uint64Value
        }
    }
}
#endif
