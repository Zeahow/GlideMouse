import AppKit
import MouseCore

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
    checks += 1
}

@MainActor
final class Fixture {
    var locked = false
    var lockOnQuery: Int?
    var lockQueries = 0
    var posts = [CGEventType]()
    var warps = [CGPoint]()
    var completions = 0
    let destination = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("GlideMouse-SelfTestSmoke-\(UUID().uuidString).json")
    private let service: MouseEventService
    lazy var test = GestureEndToEndTest(service: service, destination: destination,
        testHooks: .init(isLocked: { [unowned self] in
            lockQueries += 1
            return locked || lockOnQuery.map { lockQueries >= $0 } == true
        }, recordPost: { [unowned self] in posts.append($0.type) },
        recordWarp: { [unowned self] in warps.append($0); return .success }),
        completion: { [unowned self] in completions += 1 })

    init() {
        let executor = ActionExecutor(schedule: { _ in
            preconditionFailure("Self-test guard smoke must never schedule actions")
        }, currentPID: { nil }, isLocked: { true }, postEvent: { _ in
            preconditionFailure("Self-test guard smoke must never post executor input")
        })
        service = MouseEventService(testExecutor: executor, physicalButtonDown: { _ in nil })
    }
}

func event(_ type: CGEventType = .mouseMoved) -> CGEvent {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                              mouseCursorPosition: CGPoint(x: 10, y: 20),
                              mouseButton: .center) else {
        preconditionFailure("Could not construct a non-posted test event")
    }
    return event
}

@MainActor
func drainMainQueue() {
    // A finite timer keeps the default run loop alive to service scheduled main-queue work.
    let loop = CFRunLoopGetCurrent()
    let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.14,
                                               0, 0, 0) { _ in CFRunLoopStop(loop) }!
    CFRunLoopAddTimer(loop, timer, .defaultMode)
    CFRunLoopRunInMode(.defaultMode, 0.24, false)
    CFRunLoopTimerInvalidate(timer)
}

@MainActor
func checkFinished(_ fixture: Fixture, posts: Int, warps: Int, label: String) {
    check(fixture.test.testIsFinished, "\(label): terminal state")
    check(fixture.completions == 1, "\(label): completion exactly once")
    check(fixture.posts.count == posts, "\(label): expected recorded posts")
    check(fixture.warps.count == warps, "\(label): expected recorded warps")
    check(fixture.test.testPendingCallbackCount == 0, "\(label): pending work cleared")
    check(fixture.test.testProbeStopCount == 1, "\(label): probe stopped on finish")
    check(fixture.test.testResult["postedEventCount"] as? Int == posts,
          "\(label): report counts posts rather than scheduled events")
    let probe = fixture.test.testResult["pointerTransmission"] as? [String: Any]
    check(probe?["probeAvailable"] as? Bool == false, "\(label): no probe tap started")
    check(!FileManager.default.fileExists(atPath: fixture.destination.path),
          "\(label): hook mode does not write a result file")
}

@MainActor
func checkLocked(_ fixture: Fixture, skipped: Bool, label: String) {
    check(fixture.test.testResult["sessionLocked"] as? Bool == true, "\(label): lock recorded")
    check(fixture.test.testResult["skipped"] as? Bool == skipped, "\(label): accurate skipped result")
    check(fixture.test.testResult["aborted"] as? Bool == !skipped, "\(label): accurate aborted result")
    check(fixture.test.testResult["pointerRestored"] as? Bool == false,
          "\(label): no restoration success claimed")
    check(fixture.test.testResult["pointerRestorationSkipped"] as? Bool == true,
          "\(label): restoration explicitly skipped")
    check(fixture.test.testResult["desktopRestored"] is NSNull,
          "\(label): desktop restoration remains unknown")
    check(fixture.test.testResult["error"] as? String != nil, "\(label): lock error recorded")
}

@MainActor
func checkTerminalNoOps(_ fixture: Fixture, label: String) {
    let before = NSDictionary(dictionary: fixture.test.testResult)
    let queryCount = fixture.lockQueries
    fixture.test.testDeliverLateCallbacks(event())
    fixture.test.testScheduleInput(event(.otherMouseUp), after: 0)
    fixture.test.testFinish()
    fixture.test.testFinish(error: "late error", sessionLocked: true)
    drainMainQueue()
    check(before.isEqual(to: fixture.test.testResult), "\(label): late callbacks cannot mutate report")
    check(fixture.lockQueries == queryCount, "\(label): terminal callbacks no-op before lock query")
    check(fixture.completions == 1, "\(label): duplicate finish cannot complete again")
    check(fixture.test.testProbeStopCount == 1, "\(label): duplicate finish cannot stop again")
}

MainActor.assumeIsolated {
    let initiallyLocked = Fixture()
    initiallyLocked.locked = true
    initiallyLocked.test.testScheduleInput(event(), after: 0.01)
    checkFinished(initiallyLocked, posts: 0, warps: 0, label: "initial lock")
    checkLocked(initiallyLocked, skipped: true, label: "initial lock")
    initiallyLocked.locked = false
    checkTerminalNoOps(initiallyLocked, label: "initial lock remains terminal after unlock")

    let sequence = Fixture()
    sequence.test.testScheduleInput(event(.otherMouseDown), after: 0)
    sequence.test.testScheduleInput(event(.otherMouseDragged), after: 0.04)
    sequence.test.testScheduleInput(event(.otherMouseUp), after: 0.08)
    check(sequence.test.testPendingCallbackCount == 3, "sequence queues all events before lock")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { sequence.locked = true }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { sequence.locked = false }
    drainMainQueue()
    checkFinished(sequence, posts: 1, warps: 0, label: "lock during sequence")
    check(sequence.posts == [.otherMouseDown], "lock cancels movement and paired button-up")
    checkLocked(sequence, skipped: false, label: "lock during sequence")
    checkTerminalNoOps(sequence, label: "aborted sequence cannot resume after unlock")

    let errorFinish = Fixture()
    errorFinish.test.testScheduleInput(event(), after: 0.02)
    errorFinish.test.testScheduleInput(event(.otherMouseUp), after: 0.04)
    errorFinish.test.testFinish(error: "construction-only diagnostic failure")
    drainMainQueue()
    checkFinished(errorFinish, posts: 0, warps: 0, label: "error finish")
    check(errorFinish.test.testResult["error"] as? String == "construction-only diagnostic failure",
          "error finish preserves error")
    checkTerminalNoOps(errorFinish, label: "error finish retires all callbacks")

    let unlockedFinish = Fixture()
    unlockedFinish.test.testScheduleInput(event(), after: 0.02)
    unlockedFinish.test.testFinish()
    drainMainQueue()
    checkFinished(unlockedFinish, posts: 0, warps: 1, label: "unlocked finish")
    check(unlockedFinish.test.testResult["pointerRestored"] as? Bool == true,
          "unlocked finish records successful hook restoration")
    check(unlockedFinish.warps == [.zero], "hook records original restoration point without warping")
    checkTerminalNoOps(unlockedFinish, label: "successful finish retires all callbacks")

    let lockedFinish = Fixture()
    lockedFinish.locked = true
    lockedFinish.test.testFinish(error: "superseded diagnostic error")
    checkFinished(lockedFinish, posts: 0, warps: 0, label: "locked finish")
    checkLocked(lockedFinish, skipped: true, label: "locked finish")
    check(lockedFinish.test.testResult["error"] as? String != "superseded diagnostic error",
          "lock finish accurately overrides unrelated error")

    let restorationBoundary = Fixture()
    restorationBoundary.lockOnQuery = 2
    restorationBoundary.test.testFinish()
    checkFinished(restorationBoundary, posts: 0, warps: 0, label: "restoration boundary lock")
    check(restorationBoundary.lockQueries == 2, "finish rechecks lock immediately before restoration")
    checkLocked(restorationBoundary, skipped: true, label: "restoration boundary lock")

    let postingBoundary = Fixture()
    postingBoundary.lockOnQuery = 4
    postingBoundary.test.testScheduleInput(event(), after: 0)
    drainMainQueue()
    checkFinished(postingBoundary, posts: 0, warps: 0, label: "posting boundary lock")
    check(postingBoundary.lockQueries == 4, "post rechecks lock after scheduling and callback guards")
    checkLocked(postingBoundary, skipped: true, label: "posting boundary lock")

    let notifiedLock = Fixture()
    notifiedLock.test.testScheduleInput(event(), after: 0)
    drainMainQueue()
    check(notifiedLock.posts.count == 1, "unlocked hook records a scheduled post")
    check(notifiedLock.completions == 0, "scheduled input alone does not finish")
    // Simulate the observer's terminal call; never broadcast a real lock notification.
    notifiedLock.test.testFinish(sessionLocked: true)
    checkFinished(notifiedLock, posts: 1, warps: 0, label: "latched lock notification")
    checkLocked(notifiedLock, skipped: false, label: "latched lock notification")
    checkTerminalNoOps(notifiedLock, label: "notification lock remains terminal while query is unlocked")
}

print("\(checks) self-test guard checks passed (construction-only; no input, taps, or report writes)")
