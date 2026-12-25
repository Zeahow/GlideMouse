import AppKit
import MouseCore

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
    checks += 1
}

for accessibility in [false, true] {
    for refused in [false, true] {
        for input in [false, true] {
            let expected: InputAuthorizationRequest = !accessibility ? .accessibility :
                (refused && !input ? .inputMonitoring : .none)
            check(InputAuthorizationPolicy.request(accessibilityGranted: accessibility,
                                                    activeTapWasRefused: refused,
                                                    inputMonitoringGranted: input) == expected, "minimal permission request")
        }
    }
}

for dt in [1.0 / 30, 1.0 / 60, 1.0 / 120, 1.0 / 240] {
    var engine = SmoothScrollEngine()
    var frames = engine.input([ScrollSample(dx: 75.25, dy: -120.75, time: 0)])
    check(frames.first?.phase == .began, "input emits its first frame immediately")
    var time = 0.0
    for _ in 0..<2000 {
        time += dt
        frames += engine.advance(to: time)
        if !engine.isActive { break }
    }
    check(!engine.isActive, "scroll lifecycle terminates")
    check(frames.reduce(0) { $0 + Int($1.dx) } == 75, "horizontal displacement conserved to the nearest pixel")
    check(frames.reduce(0) { $0 + Int($1.dy) } == -121, "vertical displacement conserved to the nearest pixel")
    check(frames.first?.phase == .began, "scroll begins first")
    check(frames.filter { $0.phase == .began }.count == 1, "one begin")
    check(frames.filter { $0.phase == .ended }.count == 1, "one touch end")
    check(frames.filter { $0.phase == .momentumBegan }.count == 1, "one momentum begin")
    check(frames.last?.phase == .momentumEnded, "momentum paired with end")
}
var engine = SmoothScrollEngine()
check(engine.input([ScrollSample(dx: .nan, dy: 10, time: 0)]).isEmpty && !engine.isActive, "nonfinite input rejected")
let opened = engine.input([ScrollSample(dx: 0, dy: 100, time: 1)])
check(opened.count == 1 && opened[0].phase == .began, "input opens the gesture immediately")
check(engine.advance(to: 1).isEmpty, "zero time freezes")
_ = engine.advance(to: 1.01)
_ = engine.input([ScrollSample(dx: 0, dy: -10, time: 1.02)])
let reversed = engine.advance(to: 1.03)
check(reversed.reduce(0) { $0 + Int($1.dy) } < 0, "opposing input brakes old tail")
check(engine.cancel().map(\.phase) == [.cancelled], "cancel pairs touch")
check(engine.cancel().isEmpty && !engine.isActive, "cancellation idempotent")
_ = engine.input([ScrollSample(dx: 0, dy: 100, time: 2)])
_ = engine.advance(to: 2.01)
_ = engine.advance(to: 2.10)
let reengaged = engine.input([ScrollSample(dx: 0, dy: 20, time: 2.11)])
check(reengaged.contains { $0.phase == .momentumEnded }, "new touch ends prior momentum")
check(reengaged.last?.phase == .began, "reengagement has fresh begin")
var primed = SmoothScrollEngine()
let first = primed.input([ScrollSample(dx: 0, dy: 70, time: 10)])
check(first.count == 1 && first[0].phase == .began && first[0].dy > 0, "fresh input emits its first frame immediately")
check(!primed.awaitingFirstFrame, "first frame consumes the awaiting state")
check(primed.advance(to: 10).isEmpty, "first frame leaves the frame clock at input time")
let afterFirst = primed.advance(to: 10 + 1.0 / 120.0)
check(afterFirst.first?.phase == .changed && afterFirst.first!.dy < first[0].dy, "next tick continues with real elapsed time")
var primedTotal = Int(first.reduce(0) { $0 + $1.dy }) + Int(afterFirst.reduce(0) { $0 + $1.dy })
var primedTime = 10 + 1.0 / 120.0
var primedPhases = first.map(\.phase) + afterFirst.map(\.phase)
while primed.isActive && primedTime < 20 {
    primedTime += 1.0 / 120.0
    let step = primed.advance(to: primedTime)
    primedTotal += Int(step.reduce(0) { $0 + $1.dy })
    primedPhases += step.map(\.phase)
}
check(primedTotal == 70, "primed gesture still conserves displacement")
check(primedPhases.first == .began && primedPhases.last == .momentumEnded, "primed lifecycle remains paired")
var tiny = SmoothScrollEngine()
let tinyFrames = tiny.input([ScrollSample(dx: 0, dy: 0.001, time: 0)])
check(tinyFrames.isEmpty && !tiny.isActive, "sub-pixel gesture closes without posting a frame")
var momentumEngine = SmoothScrollEngine()
_ = momentumEngine.input([ScrollSample(dx: 0, dy: 100, time: 0)])
_ = momentumEngine.advance(to: 0.01); _ = momentumEngine.advance(to: 0.1)
let endedPrior = momentumEngine.input([ScrollSample(dx: 0, dy: 50, time: 0.11)])
check(endedPrior.contains { $0.phase == .momentumEnded } && endedPrior.last?.phase == .began,
      "reengagement closes momentum and begins immediately")

let mouse: [String: Any] = ["Product": "Test Mouse", "PrimaryUsagePage": 1, "PrimaryUsage": 2]
let trackpad: [String: Any] = ["Product": "Touch Device", "DeviceUsagePairs": [["DeviceUsagePage": 13, "DeviceUsage": 5]]]
check(ScrollDeviceResolver.classify(propertyChain: [mouse]).kind == .mouse, "mouse HID usage")
check(ScrollDeviceResolver.classify(propertyChain: [mouse, trackpad]).kind == .trackpad, "trackpad takes precedence")
check(ScrollDeviceResolver.classify(propertyChain: [["VendorID": 0x05AC, "ProductID": 0x0340], mouse]).kind == .trackpad,
      "known built-in trackpad protected")
check(ScrollDeviceResolver.classify(propertyChain: [["VendorID": 0x05AC, "ProductID": 0x030D], trackpad]).kind == .mouse,
      "Magic Mouse exception")
check(ScrollDeviceResolver.classify(propertyChain: [[:]]).kind == .unknown, "unknown not guessed as mouse")
for continuous in [false, true] {
    check(ScrollEventTransform.shouldHandle(kind: .mouse, continuous: continuous, allowUnidentifiedDiscreteWheels: false),
          "identified mouse handles both event kinds")
    check(!ScrollEventTransform.shouldHandle(kind: .trackpad, continuous: continuous, allowUnidentifiedDiscreteWheels: true),
          "identified trackpad passes")
    check(!ScrollEventTransform.shouldHandle(kind: .unknown, continuous: continuous, allowUnidentifiedDiscreteWheels: false),
          "strict unknown passes")
}
check(!ScrollEventTransform.shouldHandle(kind: .unknown, continuous: true, allowUnidentifiedDiscreteWheels: true),
      "continuous unknown cannot leak into compatibility")
check(ScrollEventTransform.shouldHandle(kind: .unknown, continuous: false, allowUnidentifiedDiscreteWheels: true),
      "discrete compatibility opt in")

let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 17, wheel2: -9, wheel3: 0)!
event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
event.setIntegerValueField(.eventSourceUserData, value: 123)
let yFields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1]
let xFields: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2]
for y in [false, true] {
    for x in [false, true] {
        let reversed = ScrollEventTransform.reverse(event, vertical: y, horizontal: x)
        for field in yFields { check(reversed.getIntegerValueField(field) == event.getIntegerValueField(field) * (y ? -1 : 1), "all vertical representations reverse") }
        for field in xFields { check(reversed.getIntegerValueField(field) == event.getIntegerValueField(field) * (x ? -1 : 1), "horizontal field \(field.rawValue), actual \(reversed.getIntegerValueField(field)), expected \(event.getIntegerValueField(field) * (x ? -1 : 1)), reverse x=\(x) y=\(y)") }
        let metadata: [CGEventField] = [.scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase, .eventSourceUserData]
        for field in metadata {
            check(reversed.getIntegerValueField(field) == event.getIntegerValueField(field), "metadata preserved")
        }
    }
}
check(ScrollEventTransform.isNativeGesture(event), "native phase detected")
check(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 17, "original event is unchanged")
// Discrete wheel steps are lines: WebKit/Blink scroll 40 px per line, so smoothing
// must convert lines at that step instead of reusing the 10 px CGEvent field scale.
let discreteWheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -1, wheel2: 2, wheel3: 0)!
let discreteDistance = ScrollEventTransform.scrollDistance(discreteWheel)
check(discreteDistance.dy == -40 && discreteDistance.dx == 80, "discrete wheel scales 40px per line on both axes")
let fractionalWheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)!
fractionalWheel.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.25)
check(ScrollEventTransform.scrollDistance(fractionalWheel).dy == 10, "fractional line delta scales at 40px per line")
let integerOnlyWheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)!
integerOnlyWheel.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 3)
check(ScrollEventTransform.scrollDistance(integerOnlyWheel).dy == 120, "integer line delta fallback when fixed field is empty")
let preciseWheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 12, wheel2: 0, wheel3: 0)!
preciseWheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
check(ScrollEventTransform.scrollDistance(preciseWheel).dy == 12, "continuous precise event keeps pixel distance")

let factory = ScrollEventFactory()
let phases: [(ScrollPhase, Int64, Int64)] = [(.began, 1, 0), (.changed, 2, 0), (.ended, 4, 0),
                                             (.cancelled, 8, 0), (.momentumBegan, 0, 1),
                                             (.momentumChanged, 0, 2), (.momentumEnded, 0, 3)]
for (phase, scroll, momentum) in phases {
    let active = scroll == 1 || scroll == 2 || momentum == 1 || momentum == 2
    let frame = active ? ScrollFrame(dx: 1, dy: 1, phase: phase) : ScrollFrame(phase: phase)
    let output = factory.event(for: frame, at: .zero)!
    check(output.getIntegerValueField(.scrollWheelEventScrollPhase) == scroll, "native scroll phase encoding")
    check(output.getIntegerValueField(.scrollWheelEventMomentumPhase) == momentum, "native momentum phase encoding")
    check(output.getIntegerValueField(.eventSourceUserData) == glideEventMarker, "synthetic loop marker")
    if !active {
        check(output.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0
              && output.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 0,
              "terminal phase never carries displacement")
    }
}
let built = factory.event(for: ScrollFrame(dx: 12, dy: -23, phase: .began), at: CGPoint(x: 100, y: 200),
                          timestamp: 7_000_000_000)!
check(built.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -23, "factory vertical pixels actual \(built.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))")
check(built.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 12, "factory horizontal pixels")
check(built.location == CGPoint(x: 100, y: 200), "original scroll location retained")
check(built.timestamp == 7_000_000_000, "synthetic event carries a real nanosecond timestamp")
var pixels = PixelScrollAccumulator()
check(pixels.take(dx: 0.2, dy: 0.3) == nil,
      "sub-pixel frame is skipped instead of posting a no-op wheel event")
check(pixels.take(dx: 0.6, dy: 0) == nil, "skipped fraction carries into the next frame")
let accumulated = pixels.take(dx: 0.6, dy: 0)
check(accumulated?.dx == 1 && accumulated?.dy == 0, "accumulated fraction is eventually emitted")
check(pixels.take(dx: 0.4, dy: 0) == nil, "fraction below one pixel still skipped")
let settled = pixels.settle()
check(settled?.dx == 1 && settled?.dy == 0, "terminal settle rounds the carried fraction")
check(pixels.settle() == nil, "settle does not repeat the same pixel")
check(pixels.take(dx: .infinity, dy: 1) == nil, "nonfinite frame rejected")
let oldSettings = Data("{\"scrollSpeed\":3.5,\"reverseVertical\":false,\"enabled\":false}".utf8)
let migrated = try JSONDecoder().decode(AppSettings.self, from: oldSettings)
check(migrated.scrollSpeed == 3.5 && !migrated.reverseVertical && !migrated.enabled, "existing settings survive new fields")
check(migrated.allowUnidentifiedDiscreteWheels, "new field has migration default")
check(PointerGestureInput.activeEventMask & PointerGestureInput.movementMask == 0,
      "active filter NEVER subscribes to pointer movement")
check(PointerGestureInput.observationMask & PointerGestureInput.movementMask == PointerGestureInput.movementMask,
      "one passive stream owns full gesture recognition")
check(PointerGestureInput.movementMask & (CGEventMask(1) << CGEventType.scrollWheel.rawValue) == 0,
      "passive pointer tap cannot interfere with wheel filtering")
for button in [3, 4] {
    var adapter = PointerGestureInput()
    var gesture = GestureMachine()
    let origin = CGPoint(x: 800, y: 500)
    let down = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                       mouseCursorPosition: origin, mouseButton: .center)!
    down.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
    check(gesture.handle(.down(button: button, point: adapter.point(for: .otherMouseDown, event: down))) == .consume,
          "native side press captured")
    adapter.begin(button: button, at: origin)
    let movementTypes: [CGEventType] = [.mouseMoved, .otherMouseDragged]
    for type in movementTypes {
        let moved = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: origin, mouseButton: .center)!
        moved.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        moved.setIntegerValueField(.mouseEventDeltaX, value: 12)
        moved.setIntegerValueField(.mouseEventDeltaY, value: 0)
        check(gesture.handle(.move(point: adapter.point(for: type, event: moved))) == .consume, "relative motion tracks")
        let forward = PointerGestureInput.forwardMovement(type: type, event: moved, captured: true)
        let received = forward.takeUnretainedValue()
        check(received === moved && received.type == type, "exact original pointer event forwarded, never copied/retyped/swallowed")
        check(received.location == origin, "no pointer warp")
        check(received.getIntegerValueField(.mouseEventDeltaX) == 12, "forwarded motion delta preserved")
    }
    let up = down.copy()!
    up.type = .otherMouseUp
    check(gesture.handle(.up(button: button, point: adapter.point(for: .otherMouseUp, event: up))) == .action(.previousSpace),
          "side gesture works even when system cursor location stays clamped")
    adapter.reset()
    check(adapter.button == nil, "release clears pointer adapter")
}
var relative = PointerGestureInput()
relative.begin(button: 3, at: .zero)
let unrelated = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDragged,
                        mouseCursorPosition: .zero, mouseButton: .center)!
unrelated.setIntegerValueField(.mouseEventButtonNumber, value: 4)
unrelated.setIntegerValueField(.mouseEventDeltaX, value: 100)
check(relative.point(for: .otherMouseDragged, event: unrelated).x == 0, "other button cannot move active gesture")
check(PointerGestureInput.forwardMovement(type: .otherMouseDragged, event: unrelated, captured: false).takeUnretainedValue() === unrelated,
      "uncaptured native drag unchanged")
// Regression tests exercise the actual service callback without installing any tap.
func mouseEvent(_ type: CGEventType, button: Int = 3, dx: Int64 = 0, flags: CGEventFlags = []) -> CGEvent {
    let event = CGEvent(mouseEventSource: nil, mouseType: type,
                        mouseCursorPosition: CGPoint(x: 800, y: 500), mouseButton: .center)!
    event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
    event.setIntegerValueField(.mouseEventDeltaX, value: dx)
    event.flags = flags
    return event
}
var work: [() -> Void] = []
var posted: [CGEvent] = []
var focus: pid_t? = 42
var locked = false
var physical: [Int: Bool] = [0: false, 1: false, 3: true, 4: true]
var clock = 0.0
let executor = ActionExecutor(schedule: { work.append($0) }, currentPID: { focus },
                              isLocked: { locked }, postEvent: { posted.append($0) })
func drainActions() {
    let current = work
    work.removeAll()
    for operation in current { operation() }
}
func freshService() -> MouseEventService {
    let service = MouseEventService(testExecutor: executor, physicalButtonDown: { physical[$0] }, uptime: { clock })
    service.testConfigure(AppSettings())
    return service
}
for button in [3, 4] {
    posted.removeAll()
    let service = freshService()
    check(service.testReceive(mouseEvent(.otherMouseDown, button: button)) == nil, "ordered capture swallows down")
    for type in [CGEventType.mouseMoved, .otherMouseDragged] {
        let motion = mouseEvent(type, button: button, dx: 12)
        check(service.testReceive(motion)?.takeUnretainedValue() === motion, "service forwards original movement")
    }
    check(service.testReceive(mouseEvent(.otherMouseUp, button: button)) == nil, "ordered release swallowed")
    drainActions()
    check(posted.count == 2 && posted.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 123 },
          "fast ordered drag produces space shortcut, never navigation")
    check(!service.testIsTracking && service.testSwallowedButtons.isEmpty, "release clears capture")
}
let lost = freshService()
_ = lost.testReceive(mouseEvent(.otherMouseDown))
physical[3] = false
lost.testReleaseWatchdog()
check(lost.testIsTracking, "short press has fixed physical-state propagation grace")
clock += 3
for _ in 0..<20 { _ = lost.testReceive(mouseEvent(.mouseMoved, dx: 1)) }
lost.testReleaseWatchdog()
check(!lost.testIsTracking && lost.testSwallowedButtons.isEmpty, "lost release recovered despite continuous movement")
let nativeDown = mouseEvent(.otherMouseDown, flags: .maskCommand)
check(lost.testReceive(nativeDown)?.takeUnretainedValue() === nativeDown, "next modified down passes")
let nativeUp = mouseEvent(.otherMouseUp, flags: .maskCommand)
check(lost.testReceive(nativeUp)?.takeUnretainedValue() === nativeUp, "next modified up not swallowed by stale state")
physical[3] = true
let canceled = freshService()
_ = canceled.testReceive(mouseEvent(.otherMouseDown))
_ = canceled.testReceive(mouseEvent(.mouseMoved, dx: 24))
_ = canceled.testReceive(mouseEvent(.otherMouseUp), type: .tapDisabledByTimeout)
check(!canceled.testIsTracking, "tap timeout immediately cancels gesture")
check(canceled.testReceive(mouseEvent(.otherMouseUp)) == nil, "canceled capture release remains suppressed")
check(work.isEmpty, "timeout cannot turn drag into navigation")
let userDisabled = freshService()
_ = userDisabled.testReceive(mouseEvent(.otherMouseDown))
_ = userDisabled.testReceive(mouseEvent(.mouseMoved, dx: 24))
_ = userDisabled.testReceive(mouseEvent(.otherMouseUp), type: .tapDisabledByUserInput)
check(!userDisabled.testIsTracking, "user-input disable immediately cancels capture")
check(userDisabled.testReceive(mouseEvent(.otherMouseUp)) == nil && work.isEmpty,
      "disabled tap cannot produce an accidental click")
let modifierMovement = freshService()
_ = modifierMovement.testReceive(mouseEvent(.otherMouseDown))
let modifiedMotion = mouseEvent(.mouseMoved, dx: 24, flags: .maskCommand)
check(modifierMovement.testReceive(modifiedMotion)?.takeUnretainedValue() === modifiedMotion,
      "modifier cancellation still forwards exact original movement")
check(!modifierMovement.testIsTracking, "modifier cancels recognition without moving pointer")
_ = modifierMovement.testReceive(mouseEvent(.otherMouseUp))
let stale = freshService()
_ = stale.testReceive(mouseEvent(.otherMouseDown))
_ = stale.testReceive(mouseEvent(.leftMouseDown))
check(stale.testSwallowedButtons.contains(3), "cancellation retains suppression for original release")
let chordDown = mouseEvent(.otherMouseDown, flags: .maskCommand)
let chordUp = mouseEvent(.otherMouseUp, flags: .maskCommand)
check(stale.testReceive(chordDown)?.takeUnretainedValue() === chordDown, "new native down retires stale suppression")
check(stale.testReceive(chordUp)?.takeUnretainedValue() === chordUp, "new native up paired")
let beforeWatchdog = freshService()
_ = beforeWatchdog.testReceive(mouseEvent(.otherMouseDown))
let earlyNativeDown = mouseEvent(.otherMouseDown, flags: .maskCommand)
let earlyNativeUp = mouseEvent(.otherMouseUp, flags: .maskCommand)
check(beforeWatchdog.testReceive(earlyNativeDown)?.takeUnretainedValue() === earlyNativeDown,
      "native new press passes even before lost-release watchdog fires")
check(beforeWatchdog.testReceive(earlyNativeUp)?.takeUnretainedValue() === earlyNativeUp,
      "native new release before watchdog is not eaten")
physical[0] = true
let primaryChord = freshService()
let sideDown = mouseEvent(.otherMouseDown)
let sideUp = mouseEvent(.otherMouseUp)
check(primaryChord.testReceive(sideDown)?.takeUnretainedValue() === sideDown, "primary-held side chord passes down")
check(primaryChord.testReceive(sideUp)?.takeUnretainedValue() === sideUp, "primary-held side chord passes up")
check(!primaryChord.testIsTracking && work.isEmpty, "primary-held drag cannot misrecognize back")
physical[0] = false
let unknownState = freshService()
_ = unknownState.testReceive(mouseEvent(.otherMouseDown))
physical[3] = nil
clock += 3
unknownState.testReleaseWatchdog()
check(unknownState.testIsTracking, "unknown physical state must not guess release")
_ = unknownState.testReceive(mouseEvent(.otherMouseUp))
drainActions()
physical[3] = true
for action in MouseAction.allCases {
    posted.removeAll()
    var outcome: ActionExecutor.Outcome?
    executor.execute(action, at: .zero, targetPID: 42) { outcome = $0 }
    executor.invalidatePending()
    drainActions()
    check(posted.isEmpty && outcome == .cancelled, "all pending action types cancel on lifecycle change")
}
for action in [MouseAction.back, .forward, .middleClick] {
    posted.removeAll()
    executor.execute(action, at: .zero, targetPID: 42)
    focus = 43
    drainActions()
    check(posted.isEmpty, "navigation and middle click validate target at posting time")
    focus = 42
}
executor.setAcceptingActions(false)
executor.execute(.nextSpace, at: .zero, targetPID: 42)
drainActions()
check(posted.isEmpty, "disabled executor refuses newly queued actions too")
executor.setAcceptingActions(true)
locked = true
executor.execute(.nextSpace, at: .zero, targetPID: 42)
drainActions()
check(posted.isEmpty, "locked session blocks system actions")
locked = false
let middle = ActionExecutor.events(for: .middleClick, at: CGPoint(x: 100, y: 200))
check(middle.count == 2, "middle click constructs paired events")
for event in middle {
    check(event.getIntegerValueField(.mouseEventClickState) == 1, "middle click sets click state on down AND up")
    check(NSEvent(cgEvent: event)?.clickCount == 1, "AppKit observes click count on both events")
    check(event.getIntegerValueField(.eventSourceUserData) == glideEventMarker, "middle pair is marked")
}
let actionPostingQueue = DispatchQueue(label: "test.blocked-action-post")
let actionPostEntered = DispatchSemaphore(value: 0)
let actionPostRelease = DispatchSemaphore(value: 0)
var committedPairCount = 0
let blockedAction = ActionExecutor(schedule: { actionPostingQueue.async(execute: DispatchWorkItem(block: $0)) },
    currentPID: { 42 }, isLocked: { false }, postEvent: { _ in
        committedPairCount += 1
        if committedPairCount == 1 {
            actionPostEntered.signal()
            _ = actionPostRelease.wait(timeout: .now() + 3)
        }
    })
blockedAction.execute(.nextSpace, at: .zero, targetPID: 42)
check(actionPostEntered.wait(timeout: .now() + 2) == .success, "action post reaches injected blocked output")
let cancellationStart = ProcessInfo.processInfo.systemUptime
blockedAction.invalidatePending()
check(ProcessInfo.processInfo.systemUptime - cancellationStart < 0.5,
      "input cancellation NEVER waits for an action's blocked system post")
actionPostRelease.signal()
actionPostingQueue.sync {}
check(committedPairCount == 2, "already committed key pair finishes without stranded key-down")
for action in [MouseAction.previousSpace, .nextSpace, .missionControl] {
    let events = ActionExecutor.events(for: action, at: .zero)
    check(events.count == 2, "system shortcut constructs paired events")
    for event in events {
        check(event.flags.contains(.maskControl), "system shortcut keeps requested control modifier")
        check(event.flags.contains(.maskSecondaryFn), "system shortcut preserves Quartz arrow Function identity")
        check(event.flags.contains(.maskNumericPad), "system shortcut preserves Quartz arrow NumericPad identity")
    }
}
for action in [MouseAction.back, .forward] {
    check(ActionExecutor.events(for: action, at: .zero).allSatisfy { $0.flags == .maskCommand },
          "navigation does not inherit unrelated identity/user modifiers")
}
for lifecycle in ["pause", "suspend", "focus"] {
    posted.removeAll()
    let service = freshService()
    _ = service.testReceive(mouseEvent(.otherMouseDown))
    _ = service.testReceive(mouseEvent(.mouseMoved, dx: 24))
    _ = service.testReceive(mouseEvent(.otherMouseUp))
    if lifecycle == "pause" { var settings = AppSettings(); settings.enabled = false; service.configure(settings) }
    else if lifecycle == "suspend" { service.suspend() }
    else { service.frontmostChanged(pid: 43, bundleID: "test.other") }
    drainActions()
    check(posted.isEmpty, "service lifecycle cancels queued space shortcut: \(lifecycle)")
    executor.setAcceptingActions(true)
}
// Cross-port delivery order must never be used as recognition order.
// Recognition resolves on the observer's own release; filter order cannot delay it
// or execute it twice.
for order in ["filter-first", "observer-first", "complete-before-filter", "filter-complete-first"] {
    posted.removeAll()
    let service = freshService()
    let observedDown = mouseEvent(.otherMouseDown)
    let filteredDown = observedDown.copy()!
    // Quartz can restamp between HID and session: identity must not depend on timestamp.
    observedDown.timestamp = 100
    filteredDown.timestamp = 900
    let up = mouseEvent(.otherMouseUp)
    let motions = [mouseEvent(.mouseMoved, dx: 12), mouseEvent(.otherMouseDragged, dx: 12)]
    if order == "filter-first" || order == "filter-complete-first" {
        check(service.testFilter(filteredDown) == nil, "filter independently reserves side press")
        if order == "filter-complete-first" { _ = service.testFilter(up) }
    }
    service.testObserve(observedDown)
    for motion in motions { service.testObserve(motion) }
    if order == "observer-first" { _ = service.testFilter(filteredDown) }
    service.testObserve(up)
    if order == "complete-before-filter" { _ = service.testFilter(filteredDown) }
    drainActions()
    if order == "observer-first" || order == "complete-before-filter" {
        check(posted.count == 2, "observer release executes immediately without waiting for filter callback: \(order)")
    }
    if order != "filter-complete-first" { _ = service.testFilter(up) }
    drainActions()
    check(posted.count == 2 && posted.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 123 },
          "full passive sequence recognizes space exactly once with restamped timestamps: \(order)")
    check(!service.testIsTracking && service.testSwallowedButtons.isEmpty, "both streams release independently")
}
posted.removeAll()
let modifiedObserver = freshService()
let modifiedDown = mouseEvent(.otherMouseDown, flags: .maskCommand)
let modifiedUp = mouseEvent(.otherMouseUp, flags: .maskCommand)
check(modifiedObserver.testReceive(modifiedDown)?.takeUnretainedValue() === modifiedDown,
      "modified side press stays native in filter")
_ = modifiedObserver.testReceive(mouseEvent(.mouseMoved, dx: 24, flags: .maskCommand))
check(modifiedObserver.testReceive(modifiedUp)?.takeUnretainedValue() === modifiedUp,
      "modified side release stays native in filter")
drainActions()
check(work.isEmpty && posted.isEmpty, "observer itself rejects modifier-held presses without cross-port confirmation")
let primaryHeld = freshService()
_ = primaryHeld.testReceive(mouseEvent(.leftMouseDown, button: 0))
physical[0] = true
let primarySideDown = mouseEvent(.otherMouseDown)
let primarySideUp = mouseEvent(.otherMouseUp)
check(primaryHeld.testReceive(primarySideDown)?.takeUnretainedValue() === primarySideDown,
      "observer primary latch refuses side capture while primary held")
_ = primaryHeld.testReceive(mouseEvent(.mouseMoved, dx: 24))
check(primaryHeld.testReceive(primarySideUp)?.takeUnretainedValue() === primarySideUp,
      "observer primary-held side release passes natively")
drainActions()
check(!primaryHeld.testIsTracking && work.isEmpty, "primary-held swipe cannot synthesize an action")
_ = primaryHeld.testReceive(mouseEvent(.leftMouseUp, button: 0))
physical[0] = false
_ = primaryHeld.testReceive(mouseEvent(.otherMouseDown))
_ = primaryHeld.testReceive(mouseEvent(.mouseMoved, dx: 24))
_ = primaryHeld.testReceive(mouseEvent(.otherMouseUp))
drainActions()
check(posted.count == 2, "primary release restores capture on the next side gesture")
// Regression: one port missing a press must not shift later gestures by one press.
for missingPort in ["filter-missed-down", "observer-missed-down"] {
    posted.removeAll()
    let service = freshService()
    if missingPort == "filter-missed-down" {
        // Observer sees an extra complete press that filter never saw.
        service.testObserve(mouseEvent(.otherMouseDown))
        service.testObserve(mouseEvent(.mouseMoved, dx: 24))
        service.testObserve(mouseEvent(.otherMouseUp))
    } else {
        // Filter sees a press that observer never saw.
        _ = service.testFilter(mouseEvent(.otherMouseDown))
        _ = service.testFilter(mouseEvent(.otherMouseUp))
    }
    drainActions()
    posted.removeAll()
    _ = service.testReceive(mouseEvent(.otherMouseDown))
    _ = service.testReceive(mouseEvent(.mouseMoved, dx: 24))
    _ = service.testReceive(mouseEvent(.otherMouseUp))
    drainActions()
    check(posted.count == 2 && posted.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 123 },
          "press after one-port miss executes on its own release, never on a later press: \(missingPort)")
    check(!service.testIsTracking && service.testSwallowedButtons.isEmpty, "state heals after asymmetric loss: \(missingPort)")
}
let observerLost = freshService()
_ = observerLost.testFilter(mouseEvent(.otherMouseDown))
observerLost.testObserve(mouseEvent(.otherMouseDown))
observerLost.testObserve(mouseEvent(.mouseMoved, dx: 24))
_ = observerLost.testFilter(mouseEvent(.otherMouseUp))
physical[3] = false; clock += 3
observerLost.testReleaseWatchdog()
check(!observerLost.testIsTracking, "observer-lost up recovers even when filter saw up")
physical[3] = true
for type in [CGEventType.leftMouseDragged, .rightMouseDragged] {
    posted.removeAll()
    let service = freshService()
    _ = service.testReceive(mouseEvent(.otherMouseDown))
    let motion = mouseEvent(type, button: 0, dx: 24)
    check(service.testReceive(motion)?.takeUnretainedValue() === motion, "all dragged types observed without active interception")
    _ = service.testReceive(mouseEvent(.otherMouseUp))
    drainActions()
    check(posted.count == 2, "alternate driver dragged typing still recognizes reserved side gesture")
}
var middleOutputs: [CGEvent] = []
let middleOutput = ScrollOutputWorker(testQueue: DispatchQueue(label: "test.middle-output"),
                                     postEvent: { middleOutputs.append($0) })
let middleService = MouseEventService(testExecutor: executor, output: middleOutput,
                                      physicalButtonDown: { physical[$0] }, uptime: { clock })
middleService.testConfigure(AppSettings())
middleService.testObserve(mouseEvent(.otherMouseDown, button: 2))
middleService.testObserve(mouseEvent(.otherMouseDragged, button: 2, dx: 24))
middleService.testObserve(mouseEvent(.otherMouseUp, button: 2))
middleOutput.testBarrier()
check(middleOutputs.map { $0.getIntegerValueField(.scrollWheelEventScrollPhase) } == [1, 4],
      "accepted middle drag emits paired begin/end on independent output queue on its own release")
check(middleOutputs.reduce(0) { $0 + $1.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) } == -24,
      "middle recognition conserves motion")
check(!middleService.testIsTracking && middleService.testSwallowedButtons.isEmpty, "observer alone releases middle state")
// Discrete wheel speed through the actual service and independent output worker.
var wheelClock = 0.0
var recordedWheel: [CGEvent] = []
let wheelOutput = ScrollOutputWorker(testQueue: DispatchQueue(label: "test.wheel-scaling-output"),
                                     clock: { wheelClock }, postEvent: { recordedWheel.append($0) })
let wheelService = MouseEventService(testExecutor: executor, output: wheelOutput,
                                     physicalButtonDown: { physical[$0] }, uptime: { wheelClock })
var wheelSettings = AppSettings()
wheelSettings.scrollSpeed = 1.75
wheelSettings.reverseVertical = true
wheelSettings.reverseHorizontal = false
wheelService.testConfigure(wheelSettings)
func drainWheelOutput() {
    wheelOutput.testBarrier()
    for tick in 1...600 { wheelOutput.testAdvance(to: Double(tick) / 120) }
    wheelOutput.testBarrier()
}
func pixelSum(_ events: [CGEvent], _ field: CGEventField) -> Int64 {
    events.reduce(0) { $0 + $1.getIntegerValueField(field) }
}
let hardwareWheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0)!
check(wheelService.testReceive(hardwareWheel) == nil, "discrete wheel captured for smoothing")
drainWheelOutput()
check(pixelSum(recordedWheel, .scrollWheelEventPointDeltaAxis1) == 70,
      "one discrete line notch scrolls 40px at 1x times speed 1.75 (actual \(pixelSum(recordedWheel, .scrollWheelEventPointDeltaAxis1)))")
_ = middleService.testFilter(mouseEvent(.otherMouseDown, button: 2))
_ = middleService.testFilter(mouseEvent(.otherMouseUp, button: 2))
middleOutput.testBarrier()
check(middleOutputs.count == 2, "later filter callbacks never duplicate an already executed middle gesture")
posted.removeAll()
physical[0] = true
let missingPrimaryUp = freshService()
_ = missingPrimaryUp.testReceive(mouseEvent(.leftMouseDown, button: 0))
physical[0] = false
check(missingPrimaryUp.testReceive(mouseEvent(.otherMouseDown)) == nil,
      "physical primary release repairs missing primary-up before new side press")
_ = missingPrimaryUp.testReceive(mouseEvent(.mouseMoved, dx: 24))
_ = missingPrimaryUp.testReceive(mouseEvent(.otherMouseUp))
drainActions()
check(posted.count == 2, "lost primary-up cannot disable subsequent side gesture")
physical[0] = true
let unknownPrimary = freshService()
physical[0] = nil
let unknownPrimaryDown = mouseEvent(.otherMouseDown)
check(unknownPrimary.testReceive(unknownPrimaryDown)?.takeUnretainedValue() === unknownPrimaryDown,
      "unknown primary state does not discard a genuinely held latch")
_ = unknownPrimary.testReceive(mouseEvent(.otherMouseUp))
physical[0] = false
var capture = ButtonCaptureFilter()
capture.primary(0, down: true)
check(!capture.primaryButtons.isEmpty, "primary press tracked locally")
capture.primary(0, down: false)
check(capture.primaryButtons.isEmpty, "primary release cannot leave capture permanently refused")
check(capture.down(3, eligible: true), "filter captures independently of recognition")
capture.cancel()
check(capture.up(3), "cancellation preserves original paired suppression")
check(!capture.down(3, eligible: false) && !capture.up(3), "native new press keeps both events native")
var routing = NativeScrollRouting()
let pass = NativeScrollRouting.Decision(handles: false, reverseVertical: true, reverseHorizontal: false)
let handle = NativeScrollRouting.Decision(handles: true, reverseVertical: true, reverseHorizontal: false)
let changedDirection = NativeScrollRouting.Decision(handles: true, reverseVertical: false, reverseHorizontal: true)
check(routing.decision(senderID: 7, phase: 1, momentum: 0, proposed: pass, at: 0) == pass, "unresolved native begin passes")
check(routing.decision(senderID: 7, phase: 2, momentum: 0, proposed: handle, at: 0.01) == pass, "resolved changed keeps begin routing")
check(routing.decision(senderID: 7, phase: 4, momentum: 0, proposed: handle, at: 0.02) == pass, "end keeps routing")
check(routing.decision(senderID: 7, phase: 0, momentum: 1, proposed: handle, at: 0.03) == pass, "momentum retains touch routing")
check(routing.decision(senderID: 7, phase: 0, momentum: 3, proposed: handle, at: 0.04) == pass, "momentum end retains routing")
check(routing.decision(senderID: 7, phase: 1, momentum: 0, proposed: handle, at: 0.05) == handle, "next native gesture uses resolved identity")
check(routing.decision(senderID: 7, phase: 2, momentum: 0, proposed: changedDirection, at: 0.06) == handle, "settings cannot reverse midstream")
check(routing.decision(senderID: 8, phase: 1, momentum: 0, proposed: pass, at: 0.07) == pass, "different sender isolated")
check(routing.decision(senderID: 7, phase: 8, momentum: 0, proposed: pass, at: 0.08) == handle, "cancel keeps old policy")
check(routing.decision(senderID: 7, phase: 2, momentum: 0, proposed: changedDirection, at: 0.09) == changedDirection, "cancel releases policy")
check(routing.decision(senderID: 7, phase: 2, momentum: 0, proposed: handle, at: 2) == handle, "lost native end expires after inactivity")
// Session lifecycle regression: all clocks, scheduling and lock reads are injected.
// No lock/unlock operations, notifications, taps or system input are generated.
final class SessionRig {
    var locked = false
    var now = 0.0
    var reads = 0
    var states: [SessionLifecycleCoordinator.State] = []
    var scheduled: [(Double, () -> Void)] = []
    lazy var coordinator = SessionLifecycleCoordinator(isLocked: { [unowned self] in
        self.reads += 1
        return self.locked
    }, schedule: { [unowned self] delay, work in self.scheduled.append((self.now + delay, work)) })
    init() { coordinator.onChange = { [unowned self] in self.states.append($0) } }
    func advance(to deadline: Double) {
        while let index = scheduled.indices.min(by: { scheduled[$0].0 < scheduled[$1].0 }),
              scheduled[index].0 <= deadline {
            let (time, operation) = scheduled.remove(at: index)
            now = time
            operation()
        }
        now = deadline
    }
    var resumes: Int { states.filter { !$0.isBlocked }.count }
}
do {
    let rig = SessionRig()
    rig.coordinator.handle(.locked)
    check(rig.coordinator.state.isBlocked && rig.reads == 0, "lock notification pauses before cached lock query changes")
    rig.coordinator.handle(.unlocked)
    check(!rig.coordinator.state.isBlocked && rig.resumes == 1, "ready unlock resumes immediately without five-second poll")
    check(rig.scheduled.isEmpty, "ready unlock has no timer")
    for _ in 0..<20 { rig.coordinator.handle(.unlocked); rig.coordinator.handle(.becameActive) }
    check(rig.resumes == 1 && rig.scheduled.isEmpty, "duplicate ready events do not rebuild listeners repeatedly")
}
do {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.handle(.locked)
    rig.coordinator.handle(.unlocked)
    check(rig.coordinator.state.isBlocked && rig.scheduled.count == 1, "unlock notification cannot bypass still-locked query")
    for _ in 0..<20 { rig.coordinator.handle(.unlocked); rig.coordinator.handle(.becameActive) }
    check(rig.scheduled.count == 1, "duplicate readiness events share one finite retry chain")
    rig.advance(to: 0.1)
    check(rig.resumes == 0 && rig.scheduled.count == 1, "stale lock query keeps input paused")
    rig.locked = false
    rig.advance(to: 0.3 + 1e-9)
    check(!rig.coordinator.state.isBlocked && rig.resumes == 1, "delayed lock flag resumes on next short readiness check")
    check(rig.scheduled.isEmpty, "successful readiness retires timer immediately")
}
do {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.handle(.locked)
    rig.coordinator.handle(.unlocked)
    rig.advance(to: 10)
    check(rig.coordinator.state.isBlocked && rig.resumes == 0, "retry exhaustion never resumes a locked session")
    check(rig.scheduled.isEmpty && rig.reads == 6, "readiness checks stop after five short retries")
    rig.locked = false
    rig.coordinator.refresh()
    check(rig.resumes == 1 && rig.scheduled.isEmpty, "slow fallback recovers missing unlock notification")
}
do {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.handle(.locked)
    rig.coordinator.handle(.unlocked)
    rig.coordinator.handle(.locked)
    rig.locked = false
    rig.advance(to: 10)
    check(rig.coordinator.state.isBlocked && rig.resumes == 0, "new lock cancels stale readiness callback even if query later clears")
    check(rig.scheduled.isEmpty, "cancelled callback cannot extend retry chain")
    rig.coordinator.handle(.unlocked)
    check(rig.resumes == 1, "new unlock starts a fresh lifecycle")
}
let readinessOrders: [[SessionLifecycleCoordinator.Event]] = [
    [.unlocked, .didWake, .becameActive], [.unlocked, .becameActive, .didWake],
    [.didWake, .unlocked, .becameActive], [.didWake, .becameActive, .unlocked],
    [.becameActive, .unlocked, .didWake], [.becameActive, .didWake, .unlocked]
]
for order in readinessOrders {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.handle(.locked)
    rig.coordinator.handle(.willSleep)
    rig.coordinator.handle(.resignedActive)
    rig.locked = false
    rig.coordinator.refresh()
    check(rig.coordinator.state.isBlocked && rig.resumes == 0, "poll cannot clear sleep or inactive-session gates")
    for event in order { rig.coordinator.handle(event) }
    check(!rig.coordinator.state.isBlocked && rig.resumes == 1, "all unlock/wake/active delivery orders resume exactly once")
    check(rig.scheduled.isEmpty, "completed readiness order leaves no polling chain")
}
for event in [SessionLifecycleCoordinator.Event.willSleep, .resignedActive] {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.handle(.locked)
    rig.coordinator.handle(.unlocked)
    rig.coordinator.handle(event)
    rig.locked = false
    rig.advance(to: 10)
    check(rig.coordinator.state.isBlocked && rig.resumes == 0, "sleep/inactive cancels pending unlock retry")
    rig.coordinator.refresh()
    check(rig.coordinator.state.isBlocked, "fallback cannot reactivate an unavailable session")
}
do {
    let rig = SessionRig()
    rig.locked = true
    rig.coordinator.refresh()
    check(rig.coordinator.state.locked && rig.resumes == 0, "startup inside locked session remains blocked")
    rig.coordinator.handle(.willSleep)
    rig.coordinator.handle(.didWake)
    check(rig.coordinator.state.isBlocked && rig.resumes == 0, "wake never briefly resumes still-locked session")
}
do {
    let rig = SessionRig()
    rig.coordinator.handle(.resignedActive)
    rig.coordinator.handle(.becameActive)
    check(rig.resumes == 1 && !rig.coordinator.state.isBlocked, "fast user switch without screen lock resumes immediately")
    rig.coordinator.handle(.willSleep)
    rig.coordinator.handle(.didWake)
    check(rig.resumes == 2 && rig.scheduled.isEmpty, "unlocked wake resumes without fixed delay")
}
do {
    var disabled = AppSettings()
    disabled.enabled = false
    let service = MouseEventService(testExecutor: executor, physicalButtonDown: { _ in false })
    service.testConfigure(disabled)
    service.suspend()
    check(service.testIsSuspended, "worker suspension is latched")
    service.recover() // desiredEnabled is false: no tap creation or AX query.
    check(!service.testIsSuspended, "disabled resume clears suspension before enabled guard")
}
print("Passed \(checks) native scroll, pointer-motion, device-routing, lifecycle and authorization-policy assertions")
print("Optional HID identity SPI available: \(ScrollDeviceResolver().supportsExactIdentity)")
