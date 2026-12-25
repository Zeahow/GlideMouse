import AppKit
import MouseCore

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
    checks += 1
}
func wait(_ semaphore: DispatchSemaphore, _ label: String) {
    check(semaphore.wait(timeout: .now() + 5) == .success, label)
}

let outputKey = DispatchSpecificKey<Int>()
let point = CGPoint(x: 300, y: 400)
final class Sources {
    private let lock = NSLock()
    private var lockedValue = false
    private var flagsValue: CGEventFlags = []
    private var locationValue: CGPoint?
    private var locationQueries = 0
    func setLocked(_ value: Bool) { lock.lock(); lockedValue = value; lock.unlock() }
    func setFlags(_ value: CGEventFlags) { lock.lock(); flagsValue = value; lock.unlock() }
    func setLocation(_ value: CGPoint?) { lock.lock(); locationValue = value; lock.unlock() }
    var locationQueryCount: Int { lock.lock(); defer { lock.unlock() }; return locationQueries }
    func location() -> CGPoint? {
        precondition(DispatchQueue.getSpecific(key: outputKey) != nil, "live location source is output-only")
        lock.lock(); defer { lock.unlock() }
        locationQueries += 1
        return locationValue
    }
    func locked() -> Bool {
        precondition(DispatchQueue.getSpecific(key: outputKey) != nil, "lock source is output-only")
        lock.lock(); defer { lock.unlock() }; return lockedValue
    }
    func flags() -> CGEventFlags {
        precondition(DispatchQueue.getSpecific(key: outputKey) != nil, "flags source is output-only")
        lock.lock(); defer { lock.unlock() }; return flagsValue
    }
}
final class Recorder {
    private let lock = NSLock()
    private var events: [CGEvent] = []
    let entered: DispatchSemaphore?
    let release: DispatchSemaphore?
    private var first = true
    init(blockFirst: Bool = false) {
        entered = blockFirst ? DispatchSemaphore(value: 0) : nil
        release = blockFirst ? DispatchSemaphore(value: 0) : nil
    }
    func post(_ event: CGEvent) {
        precondition(DispatchQueue.getSpecific(key: outputKey) != nil, "construction/posting is output-only")
        if first, let entered, let release {
            first = false
            entered.signal()
            precondition(release.wait(timeout: .now() + 10) == .success, "release blocked test post")
        }
        lock.lock(); events.append(event); lock.unlock()
    }
    var all: [CGEvent] { lock.lock(); defer { lock.unlock() }; return events }
}
final class Fixture {
    let queue = DispatchQueue(label: "scroll-output-smoke")
    let sources = Sources()
    let recorder: Recorder
    let worker: ScrollOutputWorker
    init(blockFirstPost: Bool = false) {
        queue.setSpecific(key: outputKey, value: 1)
        recorder = Recorder(blockFirst: blockFirstPost)
        worker = ScrollOutputWorker(testQueue: queue, clock: {
            precondition(DispatchQueue.getSpecific(key: outputKey) != nil, "clock is output-only")
            return 0
        }, isLocked: sources.locked, flagsSource: sources.flags,
           liveLocation: sources.location, postEvent: recorder.post)
    }
    func feed(_ dx: Double, _ dy: Double, time: Double = 0,
              at location: CGPoint = point, flags: CGEventFlags = .maskShift) {
        worker.feedWheel(dx: dx, dy: dy, at: time, point: location, flags: flags)
    }
    func advance(_ time: Double) { worker.testAdvance(to: time); worker.testBarrier() }
    func finish(from time: Double = 0) {
        for tick in 1...600 { worker.testAdvance(to: time + Double(tick) / 120) }
        worker.testBarrier()
    }
    func blockQueue() -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        queue.async {
            entered.signal()
            precondition(release.wait(timeout: .now() + 10) == .success, "release blocked output queue")
        }
        wait(entered, "output queue blocked")
        return release
    }
}
func scrollPhases(_ events: [CGEvent]) -> [Int64] {
    events.map { $0.getIntegerValueField(.scrollWheelEventScrollPhase) }
}
func momentumPhases(_ events: [CGEvent]) -> [Int64] {
    events.map { $0.getIntegerValueField(.scrollWheelEventMomentumPhase) }
}
func pixels(_ events: [CGEvent], _ field: CGEventField) -> Int64 {
    events.reduce(0) { $0 + $1.getIntegerValueField(field) }
}
func verifyPairs(_ events: [CGEvent]) {
    var touching = false
    var momentum = false
    for event in events {
        let scroll = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let mom = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        switch scroll {
        case 1: check(!touching && !momentum, "touch begin follows completed stream"); touching = true
        case 2: check(touching, "touch change has begin")
        case 4, 8: check(touching, "touch terminal has begin"); touching = false
        default: break
        }
        switch mom {
        case 1: check(!touching && !momentum, "momentum begin follows touch end"); momentum = true
        case 2: check(momentum, "momentum change has begin")
        case 3: check(momentum, "momentum terminal has begin"); momentum = false
        default: break
        }
        let x = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let y = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        if scroll == 4 || scroll == 8 || mom == 3 {
            check(x == 0 && y == 0, "terminal phase carries no displacement")
        } else if scroll == 1 || scroll == 2 || mom == 1 || mom == 2 {
            check(x != 0 || y != 0, "active phase carries visible displacement")
        }
    }
    check(!touching && !momentum, "all posted native phases are paired")
}

// A stopped output queue does not slow producers or accumulate dispatch blocks.
let coalesced = Fixture()
let coalescedRelease = coalesced.blockQueue()
let producerDone = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    for _ in 0..<20_000 { coalesced.feed(0.01, 0.02) }
    producerDone.signal()
}
wait(producerDone, "rapid feed returns while output queue is blocked")
check(coalesced.worker.testIngress.pending == 1, "20,000 feeds coalesce into one numeric input")
check(coalesced.worker.testIngress.scheduledDrains == 1, "only one scheduled drain")
check(coalesced.recorder.all.isEmpty, "tap ingress performs no construction or posting")
coalescedRelease.signal()
coalesced.worker.testBarrier()
check(coalesced.worker.testSessionActive, "smoothing starts on the output queue")
coalesced.finish()
let coalescedEvents = coalesced.recorder.all
check(pixels(coalescedEvents, .scrollWheelEventPointDeltaAxis2) == 200, "coalesced horizontal displacement conserved")
check(pixels(coalescedEvents, .scrollWheelEventPointDeltaAxis1) == 400, "coalesced vertical displacement conserved")
check(coalescedEvents.allSatisfy { $0.location == point && $0.flags == .maskShift }, "saved target point and flags retained")
check(coalescedEvents.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == glideEventMarker }, "every output carries loop marker")
check(!coalesced.worker.testSessionActive && !coalesced.worker.testTimerActive, "idle worker has no animation timer")
verifyPairs(coalescedEvents)
coalesced.worker.shutdown(); coalesced.worker.testBarrier()

// Invalidation clears pending numeric input before any delayed drain can feed it.
for cancellation in ["wheel", "settings", "focus", "pause", "shutdown"] {
    let fixture = Fixture()
    let release = fixture.blockQueue()
    for _ in 0..<10_000 { fixture.feed(1, 2) }
    if cancellation == "wheel" { fixture.worker.cancelWheel() }
    else if cancellation == "shutdown" { fixture.worker.shutdown() }
    else { fixture.worker.cancelAll() }
    check(fixture.worker.testIngress.pending == 0, "\(cancellation) clears pending feeds immediately")
    check(fixture.worker.testIngress.scheduledDrains == 1, "cancellation reuses scheduled drain")
    release.signal(); fixture.worker.testBarrier(); fixture.finish()
    check(fixture.recorder.all.isEmpty, "\(cancellation) never replays stale input")
    if cancellation == "shutdown" {
        fixture.feed(100, 100)
        fixture.worker.middle(dx: 1, dy: 1, phase: .began, at: point, flags: [])
        fixture.worker.testBarrier()
        check(fixture.recorder.all.isEmpty && fixture.worker.testIngress.pending == 0, "shutdown rejects new input")
    } else {
        fixture.feed(9, 15, time: 10); fixture.worker.testBarrier(); fixture.finish(from: 10)
        check(pixels(fixture.recorder.all, .scrollWheelEventPointDeltaAxis1) == 15, "new generation works after \(cancellation)")
        verifyPairs(fixture.recorder.all)
    }
    fixture.worker.shutdown(); fixture.worker.testBarrier()
}

// A post already in flight is allowed to finish; cancellation itself never waits
// on that post and closes the actually posted begin, without any queued feeds.
let blocked = Fixture(blockFirstPost: true)
blocked.feed(0, 100)
wait(blocked.recorder.entered!, "injected post blocks on output queue")
let cancelDone = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    for _ in 0..<30_000 { blocked.feed(1, 1, time: 0.02) }
    blocked.worker.cancelWheel()
    cancelDone.signal()
}
wait(cancelDone, "feeds and cancellation do not wait on an in-flight post")
check(blocked.worker.testIngress.pending == 0 && blocked.worker.testIngress.scheduledDrains == 1,
      "blocked post retains at most one drain and no cancelled feed")
blocked.recorder.release!.signal(); blocked.worker.testBarrier(); blocked.finish()
check(scrollPhases(blocked.recorder.all) == [1, 8], "in-flight begin receives cancellation, never stale changes")
verifyPairs(blocked.recorder.all)
blocked.worker.shutdown(); blocked.worker.testBarrier()

// A slow system lock-state source must not move the generation check away from
// the final posting boundary. Cancellation can invalidate during that query too.
let sourceQueue = DispatchQueue(label: "blocked-lock-source")
sourceQueue.setSpecific(key: outputKey, value: 1)
let sourceEntered = DispatchSemaphore(value: 0)
let sourceRelease = DispatchSemaphore(value: 0)
let sourceRecorder = Recorder()
var sourceQueries = 0 // Accessed exclusively on sourceQueue.
let sourceWorker = ScrollOutputWorker(testQueue: sourceQueue, isLocked: {
    sourceQueries += 1
    if sourceQueries == 3 {
        sourceEntered.signal()
        precondition(sourceRelease.wait(timeout: .now() + 10) == .success, "release blocked lock source")
    }
    return false
}, postEvent: sourceRecorder.post)
sourceWorker.feedWheel(dx: 0, dy: 100, at: 0, point: point, flags: [])
wait(sourceEntered, "output lock-state query can block independently of ingress")
sourceWorker.cancelAll()
sourceRelease.signal(); sourceWorker.testBarrier()
check(sourceRecorder.all.isEmpty, "generation is rechecked after the final system source query")
sourceWorker.shutdown(); sourceWorker.testBarrier()

// Preserve reversal order, rather than summing positive and negative wheel input.
let reversal = Fixture()
let reversalRelease = reversal.blockQueue()
reversal.feed(0, 100)
reversal.feed(0, -10, time: 0.001)
check(reversal.worker.testIngress.pending == 2, "opposing wheel samples retain their braking order")
reversalRelease.signal(); reversal.worker.testBarrier(); reversal.finish()
check(pixels(reversal.recorder.all, .scrollWheelEventPointDeltaAxis1) == -10, "opposing input brakes old tail")
verifyPairs(reversal.recorder.all)
reversal.worker.shutdown(); reversal.worker.testBarrier()

let invalid = Fixture()
let invalidRelease = invalid.blockQueue()
invalid.feed(.nan, 1); invalid.feed(1, .infinity)
invalid.feed(Double.greatestFiniteMagnitude, 0)
invalid.feed(1, 1, time: .nan)
invalid.feed(1, 1, at: CGPoint(x: CGFloat.infinity, y: 0))
invalid.worker.middle(dx: .nan, dy: 0, phase: .began, at: point, flags: [])
check(invalid.worker.testIngress.pending == 0 && invalid.worker.testIngress.scheduledDrains == 0,
      "nonfinite values and representational overflow rejected before scheduling")
invalid.feed(Double(Int32.max), 0)
invalid.feed(1, 0)
check(invalid.worker.testIngress.pending == 1, "coalesced arithmetic overflow rejects entire additional sample")
invalid.worker.cancelAll(); invalidRelease.signal(); invalid.worker.testBarrier()
check(invalid.recorder.all.isEmpty, "invalid values cannot contaminate later output")
invalid.worker.shutdown(); invalid.worker.testBarrier()

// Alternating targets/directions cannot create an unbounded backlog.
let bounded = Fixture()
let boundedRelease = bounded.blockQueue()
for index in 0..<10_000 {
    bounded.feed(0, index.isMultiple(of: 2) ? 1 : -1,
                 at: CGPoint(x: Double(index), y: 0))
}
check(bounded.worker.testIngress.pending == bounded.worker.testIngress.capacity, "incompatible wheel backlog is strictly bounded")
check(bounded.worker.testIngress.scheduledDrains == 1, "bounded backlog still schedules one drain")
bounded.worker.cancelAll(); boundedRelease.signal(); bounded.worker.testBarrier()
check(bounded.recorder.all.isEmpty, "bounded backlog invalidates without replay")
bounded.worker.shutdown(); bounded.worker.testBarrier()

let middle = Fixture()
let middleRelease = middle.blockQueue()
middle.worker.middle(dx: 0.25, dy: 0.25, phase: .began, at: point, flags: .maskShift)
for _ in 0..<10_000 {
    middle.worker.middle(dx: 0.01, dy: 0.02, phase: .changed, at: point, flags: .maskShift)
}
middle.worker.middle(dx: 0, dy: 0, phase: .ended, at: point, flags: .maskShift)
check(middle.worker.testIngress.pending == 2, "middle movement coalesces while preserving begin/end")
check(middle.recorder.all.isEmpty, "middle ingress never constructs or posts")
middleRelease.signal(); middle.worker.testBarrier()
check(scrollPhases(middle.recorder.all) == [1, 4], "middle native begin/end preserved")
check(pixels(middle.recorder.all, .scrollWheelEventPointDeltaAxis1) == 200, "middle subpixel remainder conserves displacement")
check(middle.recorder.all.allSatisfy { $0.location == point && $0.flags == .maskShift }, "middle captures point and flags")
check(!middle.worker.testSessionActive && !middle.worker.testTimerActive, "middle input never starts wheel animation")
verifyPairs(middle.recorder.all)
middle.worker.shutdown(); middle.worker.testBarrier()

for terminal in ["cancel", "shutdown", "overflow"] {
    let fixture = Fixture()
    fixture.worker.middle(dx: 1, dy: 2, phase: .began, at: point, flags: [])
    fixture.worker.testBarrier()
    let release = fixture.blockQueue()
    if terminal == "cancel" { fixture.worker.cancelAll() }
    else if terminal == "shutdown" { fixture.worker.shutdown() }
    else {
        for index in 0..<1_000 {
            fixture.worker.middle(dx: 1, dy: 1, phase: .changed,
                                  at: CGPoint(x: Double(index), y: 0), flags: [])
        }
        fixture.worker.middle(dx: 0, dy: 0, phase: .ended, at: point, flags: [])
        check(fixture.worker.testIngress.pending <= fixture.worker.testIngress.capacity, "middle overflow is bounded")
    }
    release.signal(); fixture.worker.testBarrier()
    check(scrollPhases(fixture.recorder.all).contains(8), "\(terminal) cancels posted middle begin")
    verifyPairs(fixture.recorder.all)
    fixture.worker.shutdown(); fixture.worker.testBarrier()
}

// A wheel cancellation leaves the independently ordered middle stream intact.
let independent = Fixture()
let independentRelease = independent.blockQueue()
independent.feed(0, 100)
independent.worker.middle(dx: 1, dy: 2, phase: .began, at: point, flags: [])
independent.worker.cancelWheel()
independent.worker.middle(dx: 0, dy: 0, phase: .ended, at: point, flags: [])
independentRelease.signal(); independent.worker.testBarrier()
check(scrollPhases(independent.recorder.all) == [1, 4], "wheel cancellation preserves pending middle lifecycle")
verifyPairs(independent.recorder.all)
independent.worker.shutdown(); independent.worker.testBarrier()

let momentumCancel = Fixture()
momentumCancel.feed(0, 100); momentumCancel.worker.testBarrier()
momentumCancel.advance(0.01); momentumCancel.advance(0.1)
check(momentumPhases(momentumCancel.recorder.all).contains(1), "test enters native momentum")
momentumCancel.worker.cancelAll(); momentumCancel.worker.testBarrier()
check(momentumPhases(momentumCancel.recorder.all).last == 3, "cancellation closes momentum instead of orphaned touch cancellation")
verifyPairs(momentumCancel.recorder.all)
momentumCancel.worker.shutdown(); momentumCancel.worker.testBarrier()

let retarget = Fixture()
retarget.feed(0, 100); retarget.worker.testBarrier()
retarget.advance(0.01); retarget.advance(0.1)
let newPoint = CGPoint(x: 800, y: 900)
retarget.feed(0, 20, time: 0.11, at: newPoint, flags: [])
retarget.worker.testBarrier(); retarget.finish(from: 0.11)
let oldMomentumEnd = retarget.recorder.all.first { $0.getIntegerValueField(.scrollWheelEventMomentumPhase) == 3 }
check(oldMomentumEnd?.location == point, "reengagement closes momentum at saved old target")
check(retarget.recorder.all.last?.location == newPoint, "new wheel input uses its own saved target")
verifyPairs(retarget.recorder.all)
retarget.worker.shutdown(); retarget.worker.testBarrier()

// Output follows the injected live pointer on every emission. The original
// native events remain immutable numeric-snapshot sources, never output objects.
let liveWheel = Fixture()
let originalWheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: 100, wheel2: 0, wheel3: 0)!
originalWheel.location = point
originalWheel.flags = .maskShift
let originalWheelDelta = originalWheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
let liveA = CGPoint(x: 500, y: 600)
let liveB = CGPoint(x: 700, y: 800)
let liveC = CGPoint(x: 900, y: 1_000)
liveWheel.sources.setLocation(liveA)
let liveWheelRelease = liveWheel.blockQueue()
liveWheel.feed(0, Double(originalWheelDelta), at: originalWheel.location, flags: originalWheel.flags)
check(liveWheel.sources.locationQueryCount == 0, "wheel ingress does not sample or construct live cursor events")
liveWheelRelease.signal(); liveWheel.worker.testBarrier()
check(liveWheel.recorder.all.last?.location == liveA, "wheel begin samples current pointer at emission, not at ingress")
liveWheel.sources.setLocation(liveB); liveWheel.advance(0.01)
check(liveWheel.recorder.all.last?.location == liveB, "wheel changed follows newly sampled pointer")
liveWheel.sources.setLocation(liveC); liveWheel.advance(0.02)
check(liveWheel.recorder.all.last?.location == liveC, "wheel changed follows live pointer")
liveWheel.sources.setLocation(liveA); liveWheel.worker.cancelWheel(); liveWheel.worker.testBarrier()
check(liveWheel.recorder.all.last?.location == liveA, "wheel cancellation also samples the current pointer")
check(liveWheel.recorder.all.allSatisfy { $0.flags == .maskShift }, "live location does not replace saved ingress modifiers")
check(originalWheel.location == point && originalWheel.flags == .maskShift
      && originalWheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == originalWheelDelta,
      "wheel input event remains unchanged while synthetic output follows pointer")
verifyPairs(liveWheel.recorder.all)
liveWheel.sources.setLocation(nil); liveWheel.feed(0, 100, time: 1); liveWheel.worker.testBarrier()
liveWheel.advance(1.01)
check(liveWheel.recorder.all.last?.location == point, "unavailable live pointer falls back to saved wheel input point")
liveWheel.sources.setLocation(CGPoint(x: CGFloat.nan, y: 1))
liveWheel.worker.cancelAll(); liveWheel.worker.testBarrier()
check(liveWheel.recorder.all.last?.location == point, "invalid live pointer also falls back without contaminating output")
verifyPairs(liveWheel.recorder.all)
liveWheel.worker.shutdown(); liveWheel.worker.testBarrier()

let liveMiddle = Fixture()
let originalMovement = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDragged,
                              mouseCursorPosition: point, mouseButton: .center)!
originalMovement.flags = .maskShift
originalMovement.setIntegerValueField(.mouseEventDeltaX, value: 3)
let liveMiddleRelease = liveMiddle.blockQueue()
liveMiddle.worker.middle(dx: 3, dy: 4, phase: .began, at: originalMovement.location, flags: originalMovement.flags)
check(liveMiddle.sources.locationQueryCount == 0, "middle ingress does not sample live cursor")
liveMiddle.sources.setLocation(liveA); liveMiddleRelease.signal(); liveMiddle.worker.testBarrier()
check(liveMiddle.recorder.all.last?.location == liveA, "middle begin samples live pointer on output queue")
liveMiddle.sources.setLocation(liveB)
liveMiddle.worker.middle(dx: 2, dy: 1, phase: .changed, at: point, flags: .maskShift)
liveMiddle.worker.testBarrier()
check(liveMiddle.recorder.all.last?.location == liveB, "middle changed follows live pointer")
liveMiddle.sources.setLocation(liveC)
liveMiddle.worker.middle(dx: 0, dy: 0, phase: .ended, at: point, flags: .maskShift)
liveMiddle.worker.testBarrier()
check(liveMiddle.recorder.all.last?.location == liveC, "middle end follows live pointer without losing terminal phase")
check(originalMovement.location == point && originalMovement.flags == .maskShift
      && originalMovement.type == .otherMouseDragged
      && originalMovement.getIntegerValueField(.mouseEventDeltaX) == 3,
      "original pointer movement is never warped, changed or reposted")
verifyPairs(liveMiddle.recorder.all)
liveMiddle.worker.shutdown(); liveMiddle.worker.testBarrier()

let liveSourceQueue = DispatchQueue(label: "blocked-live-location")
liveSourceQueue.setSpecific(key: outputKey, value: 1)
let liveSourceEntered = DispatchSemaphore(value: 0)
let liveSourceRelease = DispatchSemaphore(value: 0)
let liveSourceRecorder = Recorder()
let liveSourceWorker = ScrollOutputWorker(testQueue: liveSourceQueue, liveLocation: {
    liveSourceEntered.signal()
    precondition(liveSourceRelease.wait(timeout: .now() + 10) == .success, "release blocked live pointer source")
    return liveA
}, postEvent: liveSourceRecorder.post)
liveSourceWorker.feedWheel(dx: 0, dy: 100, at: 0, point: point, flags: [])
wait(liveSourceEntered, "live pointer source is independent of input callback")
liveSourceWorker.cancelAll()
liveSourceRelease.signal(); liveSourceWorker.testBarrier()
check(liveSourceRecorder.all.isEmpty, "cancellation during live pointer sampling suppresses stale output")
liveSourceWorker.shutdown(); liveSourceWorker.testBarrier()

for stream in ["wheel", "middle"] {
    let fixture = Fixture()
    fixture.sources.setLocked(true)
    fixture.feed(0, 100)
    fixture.worker.middle(dx: 1, dy: 2, phase: .began, at: point, flags: [])
    fixture.worker.testBarrier(); fixture.finish()
    check(fixture.recorder.all.isEmpty, "locked session skips every stream")
    check(fixture.sources.locationQueryCount == 0, "locked session never constructs a live pointer sample")
    fixture.sources.setLocked(false); fixture.finish(from: 10)
    check(fixture.recorder.all.isEmpty && !fixture.worker.testSessionActive, "unlock cannot replay locked input")
    if stream == "wheel" {
        fixture.feed(0, 100, time: 20); fixture.worker.testBarrier(); fixture.advance(20.01)
    } else {
        fixture.worker.middle(dx: 1, dy: 2, phase: .began, at: point, flags: [])
        fixture.worker.testBarrier()
    }
    let count = fixture.recorder.all.count
    fixture.sources.setLocked(true); fixture.worker.cancelAll(); fixture.worker.testBarrier()
    check(fixture.recorder.all.count == count, "locked session skips cancellation output too")
    fixture.sources.setLocked(false); fixture.finish(from: 21)
    check(fixture.recorder.all.count == count, "locked cancellation discards active tail")
    fixture.worker.shutdown(); fixture.worker.testBarrier()
}

let modifiers = Fixture()
modifiers.feed(0, 100); modifiers.worker.testBarrier(); modifiers.advance(0.01)
modifiers.sources.setFlags(.maskCommand); modifiers.advance(0.02)
check(scrollPhases(modifiers.recorder.all) == [1, 2, 8], "output frame independently cancels command-modified wheel tail")
verifyPairs(modifiers.recorder.all)
modifiers.worker.shutdown(); modifiers.worker.testBarrier()

// Fresh input posts its first frame as soon as the drain runs, without waiting
// for a timer tick; synthetic timestamps follow the monotonic clock in nanoseconds.
var stampClock = 12.5
let stampQueue = DispatchQueue(label: "timestamped-output")
stampQueue.setSpecific(key: outputKey, value: 1)
let stampRecorder = Recorder()
let stampWorker = ScrollOutputWorker(testQueue: stampQueue, clock: { stampClock },
                                     postEvent: stampRecorder.post)
stampWorker.feedWheel(dx: 0, dy: 70, at: 12.5, point: point, flags: [])
stampWorker.testBarrier()
check(stampRecorder.all.count == 1, "first frame is posted during drain, before any timer tick")
check(stampRecorder.all[0].getIntegerValueField(.scrollWheelEventScrollPhase) == 1,
      "immediate frame is the began phase")
check(stampRecorder.all[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) > 0,
      "immediate frame carries visible displacement")
check(stampRecorder.all[0].timestamp == 12_500_000_000, "synthetic frame timestamp uses monotonic nanoseconds")
stampClock = 12.5 + 1.0 / 120.0
stampWorker.testAdvance(to: stampClock); stampWorker.testBarrier()
check(stampRecorder.all.count == 2 && stampRecorder.all[1].timestamp == UInt64(stampClock * 1_000_000_000),
      "following frame carries its own timestamp")
check(stampRecorder.all[1].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) > 0,
      "following frame advances the gesture")
for _ in 0..<600 {
    stampClock += 1.0 / 120.0
    stampWorker.testAdvance(to: stampClock); stampWorker.testBarrier()
}
let stampEvents = stampRecorder.all
check(pixels(stampEvents, .scrollWheelEventPointDeltaAxis1) == 70, "immediate first frame conserves total displacement")
check(stampEvents.allSatisfy { $0.timestamp > 0 }, "every posted frame is timestamped")
verifyPairs(stampEvents)
stampWorker.shutdown(); stampWorker.testBarrier()

// Also exercise the real active-only 120 Hz dispatch timer with entirely injected
// clock, lock state, modifier state and posting; this still injects no system input.
let timerStarted = DispatchSemaphore(value: 0)
let timerFinished = DispatchSemaphore(value: 0)
let timerWorker = ScrollOutputWorker(clock: {
    precondition(!Thread.isMainThread, "timer clock runs off callback/main thread")
    return ProcessInfo.processInfo.systemUptime
}, isLocked: { false }, flagsSource: { [] }, liveLocation: { nil }, postEvent: { event in
    precondition(!Thread.isMainThread, "timer posts off callback/main thread")
    if event.getIntegerValueField(.scrollWheelEventScrollPhase) == 1 { timerStarted.signal() }
    if event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 3
        || event.getIntegerValueField(.scrollWheelEventScrollPhase) == 8 { timerFinished.signal() }
})
check(!timerWorker.testTimerActive, "production worker starts without an idle timer")
timerWorker.feedWheel(dx: 0, dy: 100, at: ProcessInfo.processInfo.systemUptime, point: point, flags: [])
wait(timerStarted, "real output timer starts active smoothing")
check(timerWorker.testTimerActive, "production worker has timer only during active session")
wait(timerFinished, "real output timer completes native lifecycle")
timerWorker.testBarrier()
check(!timerWorker.testTimerActive && !timerWorker.testSessionActive, "production timer stops automatically when idle")
timerWorker.shutdown(); timerWorker.testBarrier()

print("Passed \(checks) isolated scroll output, bounded ingress, cancellation, native phase and timer assertions (construction-only; no real input)")
