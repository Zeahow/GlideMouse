import AppKit
import MouseCore

/// Recognition is fed ONLY by a passive HID port's complete button/movement sequence.
/// A downstream session port filters buttons/wheels independently. Scroll output owns
/// its own queue; neither input callback constructs or posts animated scroll events.
final class MouseEventService {
    enum Status: Equatable {
        case stopped, running, permissionRequired, inputMonitoringRequired, recovering
        var title: String {
            switch self {
            case .stopped: return "已暂停"
            case .running: return "监听正常"
            case .permissionRequired: return "需要辅助功能权限"
            case .inputMonitoringRequired: return "实际监听被拒绝，检查输入监控"
            case .recovering: return "正在恢复监听"
            }
        }
    }
    var onStatus: ((Status) -> Void)?
    var onActivity: ((String) -> Void)?
    var onRecovery: (() -> Void)?
    var onScrollDevice: ((String) -> Void)?

    private let executor: ActionExecutor
    private let output: ScrollOutputWorker
    private let physicalButtonDown: (Int) -> Bool?
    private let uptime: () -> TimeInterval
    private let devices = ScrollDeviceResolver()
    private let probeQueue = DispatchQueue(label: "local.GlideMouse.capability-probe", qos: .utility)
    private let startupLock = NSLock()
    private var workerLoop: CFRunLoop?
    private var pending: [() -> Void] = []
    private var worker: Thread?
    private var filterTap: CFMachPort?
    private var filterSource: CFRunLoopSource?
    private var observerTap: CFMachPort?
    private var observerSource: CFRunLoopSource?
    private var healthTimer: CFRunLoopTimer?
    private var settings = AppSettings()
    private var desiredEnabled = false
    private var isSuspended = false
    private var machine = GestureMachine()
    private var pointerInput = PointerGestureInput()
    private var filter = ButtonCaptureFilter()
    // Observer-side latch mirrors the filter's eligibility rule from the same physical
    // button stream. State-based (no cross-port counters), so one missed event on either
    // tap can never shift later presses onto a stale decision.
    private var observedPrimaryButtons: Set<Int> = []
    private var needsTopologyRebuild = false
    private var observedPressStartedAt = 0.0
    private var currentPress: Int?
    private var gestureTargetPID: pid_t?
    private var deferredMiddle = DeferredMiddle()
    private var middleScrollActive = false
    private struct DeferredMiddle {
        var dx = 0.0
        var dy = 0.0
        var point = CGPoint.zero
        var flags: CGEventFlags = []
        var hasMotion: Bool { dx != 0 || dy != 0 }
    }
    private struct Completion {
        var result: GestureResult
        var point: CGPoint
        var targetPID: pid_t?
        var middle: DeferredMiddle
        var middleStarted: Bool
    }
    private var nativeRouting = NativeScrollRouting()
    private var filterPressStartedAt = 0.0
    private var frontmostPID: pid_t?
    private var excluded = false
    private var lastStatus: Status?
    private var lastDeviceDescription = ""
    private var recoveryEpisode = false
    private var healthTick = 0
    private var generation: UInt64 = 0
    private var actionGeneration: UInt64 = 0
    private var probeInFlight = false
    private var nextTapAttempt = 0.0
    private var tapRetryDelay = 1.0
    // Fixed bounded memory counters, not an input log.
    private var buttonDownCounts: [Int: UInt64] = [:]
    private var buttonUpCounts: [Int: UInt64] = [:]
    private var observedDownCounts: [Int: UInt64] = [:]
    private var observedUpCounts: [Int: UInt64] = [:]
    private var movementCount: UInt64 = 0
    private var actionsRecognized: UInt64 = 0
    private var actionsSubmitted: UInt64 = 0
    private var lastRecognizedAction = "none"
    private var lastGestureReset = "startup"
    private var lastFilterDecision = "none"
    private var lastInputFlags: UInt64 = 0
    private var maximumGestureDistance = 0.0
    private var gestureOrigin: CGPoint?

    init(executor: ActionExecutor = ActionExecutor(), output: ScrollOutputWorker = ScrollOutputWorker(),
         physicalButtonDown: @escaping (Int) -> Bool? = ScrollDeviceResolver.isPhysicalButtonDown,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.executor = executor
        self.output = output
        self.physicalButtonDown = physicalButtonDown
        self.uptime = uptime
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "GlideMouse.Input"
        thread.qualityOfService = .userInteractive
        worker = thread
        thread.start()
    }

    #if GLIDE_ENABLE_TEST_HOOKS
    private var constructionTest = false
    init(testExecutor: ActionExecutor, output: ScrollOutputWorker = ScrollOutputWorker(),
         physicalButtonDown: @escaping (Int) -> Bool?,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        executor = testExecutor
        self.output = output
        self.physicalButtonDown = physicalButtonDown
        self.uptime = uptime
        constructionTest = true
    }
    func testConfigure(_ settings: AppSettings, pid: pid_t = 42) {
        self.settings = settings.validated()
        desiredEnabled = settings.enabled
        frontmostPID = pid
        applyGestureConfiguration()
        seedPrimaryButtons()
    }
    func testReceive(_ event: CGEvent, type: CGEventType? = nil) -> Unmanaged<CGEvent>? {
        let type = type ?? event.type
        if type == .mouseMoved || type == .otherMouseDragged || type == .leftMouseDragged || type == .rightMouseDragged {
            observe(type: type, event: event); return Unmanaged.passUnretained(event)
        }
        let result = filterEvent(type: type, event: event)
        observe(type: type, event: event)
        return result
    }
    func testObserve(_ event: CGEvent) { observe(type: event.type, event: event) }
    func testFilter(_ event: CGEvent) -> Unmanaged<CGEvent>? { filterEvent(type: event.type, event: event) }
    func testReleaseWatchdog() { retireReleasedButtons() }
    var testIsTracking: Bool { machine.isTracking }
    var testIsSuspended: Bool { isSuspended }
    var testSwallowedButtons: Set<Int> { filter.suppressedButtons }
    #endif

    private func applyGestureConfiguration() {
        machine.configuration = GestureConfiguration(sideButtonsEnabled: settings.sideButtonsEnabled,
            middleDragEnabled: settings.middleDragEnabled, threshold: settings.gestureThreshold,
            invertSpaceDirection: settings.invertSpaceDirection)
    }
    func configure(_ newSettings: AppSettings) {
        executor.setAcceptingActions(newSettings.enabled)
        output.cancelAll()
        submit { [weak self] in
            guard let self else { return }
            let validated = newSettings.validated()
            if self.settings != validated { self.resetMotion(reason: "settings-changed") }
            self.settings = validated
            self.applyGestureConfiguration()
            self.desiredEnabled = validated.enabled
            if !validated.enabled { self.destroyTaps(); self.publish(.stopped) }
            else if self.filterTap == nil { self.createTaps() }
        }
    }
    func frontmostChanged(pid: pid_t?, bundleID: String?) {
        executor.invalidatePending()
        output.cancelAll()
        submit { [weak self] in
            guard let self else { return }
            if self.frontmostPID != pid { self.resetMotion(reason: "foreground-changed") }
            self.frontmostPID = pid
            self.excluded = bundleID.map { self.settings.excludedBundleIDs.contains($0) } ?? false
        }
    }
    func recover() {
        executor.invalidatePending()
        output.cancelAll()
        submit { [weak self] in
            guard let self else { return }
            // A resume must retire suspension even while the effective/user setting
            // is disabled, otherwise later enabling can leave the worker stuck.
            self.isSuspended = false
            guard self.desiredEnabled else { return }
            self.nextTapAttempt = 0
            self.tapRetryDelay = 1
            self.destroyTaps()
            self.devices.reset()
            self.createTaps()
        }
    }
    func suspend() {
        executor.setAcceptingActions(false)
        output.cancelAll()
        submit { [weak self] in
            guard let self else { return }
            self.isSuspended = true
            self.destroyTaps()
            self.publish(.stopped)
        }
    }
    func shutdown() {
        executor.setAcceptingActions(false)
        output.shutdown()
        submit { [weak self] in
            guard let self else { return }
            self.desiredEnabled = false
            self.destroyTaps()
            if let timer = self.healthTimer { CFRunLoopTimerInvalidate(timer) }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }
    func diagnosticSnapshot(_ completion: @escaping ([String: String]) -> Void) {
        submit { [weak self] in
            guard let self else { return }
            let snapshot = [
                "tapEnabled": String(self.portEnabled(self.filterTap)),
                "pointerListenerEnabled": String(self.portEnabled(self.observerTap)),
                "pointerListenerMode": "HID listenOnly full sequence; session filter excludes motion",
                "desiredEnabled": String(self.desiredEnabled), "suspended": String(self.isSuspended),
                "excluded": String(self.excluded), "machineTracking": String(self.machine.isTracking),
                "buttonDownCounts": self.counts(self.buttonDownCounts), "buttonUpCounts": self.counts(self.buttonUpCounts),
                "observedDownCounts": self.counts(self.observedDownCounts), "observedUpCounts": self.counts(self.observedUpCounts),
                "trackingMovements": String(self.movementCount), "actionsRecognized": String(self.actionsRecognized),
                "actionsSubmitted": String(self.actionsSubmitted), "lastRecognizedAction": self.lastRecognizedAction,
                "lastGestureReset": self.lastGestureReset, "lastFilterDecision": self.lastFilterDecision,
                "lastInputFlags": String(self.lastInputFlags), "maximumGestureDistance": String(self.maximumGestureDistance),
                "primaryButtons": self.filter.primaryButtons.sorted().map(String.init).joined(separator: ","),
                "physicalPrimaryButtons": [0, 1].map { "\($0):\(self.physicalButtonDown($0).map(String.init) ?? "unknown")" }.joined(separator: ",")
            ]
            DispatchQueue.main.async { completion(snapshot) }
        }
    }
    private func counts(_ values: [Int: UInt64]) -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }
    private func submit(_ operation: @escaping () -> Void) {
        #if GLIDE_ENABLE_TEST_HOOKS
        if constructionTest { operation(); return }
        #endif
        startupLock.lock()
        guard let loop = workerLoop else { pending.append(operation); startupLock.unlock(); return }
        startupLock.unlock()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, operation)
        CFRunLoopWakeUp(loop)
    }
    private func run() {
        let loop = CFRunLoopGetCurrent()!
        healthTimer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1, 1, 0, 0) { [weak self] _ in self?.healthCheck() }
        if let timer = healthTimer { CFRunLoopAddTimer(loop, timer, .defaultMode) }
        startupLock.lock()
        workerLoop = loop
        let operations = pending
        pending.removeAll()
        startupLock.unlock()
        for operation in operations { operation() }
        CFRunLoopRun()
        startupLock.lock(); workerLoop = nil; startupLock.unlock()
    }
    private func portEnabled(_ port: CFMachPort?) -> Bool {
        port.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false
    }
    private func observerOperational() -> Bool {
        #if GLIDE_ENABLE_TEST_HOOKS
        if constructionTest { return !needsTopologyRebuild }
        #endif
        return !needsTopologyRebuild && portEnabled(observerTap)
    }
    private func seedPrimaryButtons() {
        for button in [0, 1] {
            let down = physicalButtonDown(button) == true
            filter.primary(button, down: down)
            if down { observedPrimaryButtons.insert(button) } else { observedPrimaryButtons.remove(button) }
        }
    }
    private func createTaps() {
        guard desiredEnabled, !isSuspended, filterTap == nil, uptime() >= nextTapAttempt else { return }
        // Session readiness is not a permission/tap failure. Do not grow the
        // 1/2/4/8/15-second failure backoff while waiting for an unlock transition.
        if SessionAccessState.screenIsLocked { nextTapAttempt = uptime() + 0.1; publish(.stopped); return }
        guard AXIsProcessTrusted() else { deferTapRetry(); publish(.permissionRequired); return }
        let observerCallback: CGEventTapCallBack = { _, type, event, context in
            if let context { Unmanaged<MouseEventService>.fromOpaque(context).takeUnretainedValue().observe(type: type, event: event) }
            return Unmanaged.passUnretained(event)
        }
        guard let observer = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: PointerGestureInput.observationMask, callback: observerCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { tapCreationFailed(); return }
        let filterCallback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<MouseEventService>.fromOpaque(context).takeUnretainedValue().filterEvent(type: type, event: event)
        }
        // A distinct DOWNSTREAM location, not head/tail guesses at the same location.
        guard let active = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: PointerGestureInput.activeEventMask, callback: filterCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            CFMachPortInvalidate(observer); tapCreationFailed(); return
        }
        guard let os = CFMachPortCreateRunLoopSource(nil, observer, 0),
              let fs = CFMachPortCreateRunLoopSource(nil, active, 0) else {
            CFMachPortInvalidate(observer); CFMachPortInvalidate(active); deferTapRetry(); publish(.recovering); return
        }
        observerTap = observer; observerSource = os
        filterTap = active; filterSource = fs
        seedPrimaryButtons()
        CFRunLoopAddSource(CFRunLoopGetCurrent(), os, .defaultMode)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), fs, .defaultMode)
        CGEvent.tapEnable(tap: observer, enable: true)
        CGEvent.tapEnable(tap: active, enable: true)
        executor.setAcceptingActions(true)
        needsTopologyRebuild = false
        recoveryEpisode = false; tapRetryDelay = 1; nextTapAttempt = 0
        publish(.running)
    }
    private func tapCreationFailed() {
        deferTapRetry()
        publish(CGPreflightListenEventAccess() ? .recovering : .inputMonitoringRequired)
    }
    private func deferTapRetry() { nextTapAttempt = uptime() + tapRetryDelay; tapRetryDelay = min(15, tapRetryDelay * 2) }
    private func destroyTaps() {
        generation &+= 1
        resetMotion(reason: "listener-rebuild")
        for port in [filterTap, observerTap].compactMap({ $0 }) { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        for source in [filterSource, observerSource].compactMap({ $0 }) { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        filterTap = nil; filterSource = nil; observerTap = nil; observerSource = nil
        filter.reset(); nativeRouting.reset()
        observedPrimaryButtons.removeAll()
    }
    private func resetMotion(reason: String) {
        executor.invalidatePending(); actionGeneration &+= 1
        output.cancelAll()
        if machine.isTracking || currentPress != nil { lastGestureReset = reason }
        machine.reset(); pointerInput.reset(); currentPress = nil; gestureOrigin = nil
        deferredMiddle = DeferredMiddle(); middleScrollActive = false
        filter.cancel()
    }
    private func publish(_ status: Status) {
        guard status != lastStatus else { return }; lastStatus = status
        DispatchQueue.main.async { [weak self] in self?.onStatus?(status) }
    }
    private func activity(_ text: String) { DispatchQueue.main.async { [weak self] in self?.onActivity?(text) } }
    private func reportRecovery() {
        guard !recoveryEpisode else { return }; recoveryEpisode = true
        DispatchQueue.main.async { [weak self] in self?.onRecovery?() }
    }
    private func refreshPrimaryButtons() {
        // A dropped primary-up must not refuse every subsequent reserved-button press.
        // Unknown state retains the latch; known released state retires it.
        for button in filter.primaryButtons where physicalButtonDown(button) == false {
            filter.primary(button, down: false)
        }
    }
    private func refreshObservedPrimaryButtons() {
        let released = observedPrimaryButtons.filter { physicalButtonDown($0) == false }
        guard !released.isEmpty else { return }
        observedPrimaryButtons.subtract(released)
    }
    private func retireReleasedButtons() {
        refreshPrimaryButtons()
        refreshObservedPrimaryButtons()
        if let press = currentPress, uptime() - observedPressStartedAt >= 2,
           physicalButtonDown(press) == false {
            resetMotion(reason: "missing-observed-release")
        }
        let released = filter.suppressedButtons.filter { button in
            if filter.capturedButton == button, uptime() - filterPressStartedAt < 2 { return false }
            return physicalButtonDown(button) == false
        }
        if let button = filter.capturedButton, released.contains(button) { resetMotion(reason: "missing-physical-release") }
        for button in released { filter.retire(button) }
    }
    private func healthCheck() {
        guard desiredEnabled, !isSuspended else { return }
        retireReleasedButtons()
        guard filterTap != nil else { createTaps(); return }
        guard !needsTopologyRebuild, portEnabled(filterTap), portEnabled(observerTap) else {
            reportRecovery(); destroyTaps(); createTaps(); return
        }
        publish(.running)
        healthTick += 1
        if healthTick % 10 == 0 { probeCapability() }
    }
    private func probeCapability() {
        guard !probeInFlight else { return }; probeInFlight = true
        let expected = generation
        probeQueue.async { [weak self] in
            let probe = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
                eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
            let available = probe != nil
            if let probe { CFMachPortInvalidate(probe) }
            self?.submit { [weak self] in
                guard let self else { return }; self.probeInFlight = false
                guard expected == self.generation, self.desiredEnabled, !self.isSuspended else { return }
                if !available { self.reportRecovery(); self.destroyTaps(); self.createTaps() }
                else { self.recoveryEpisode = false }
            }
        }
    }
    private func disabled(type: CGEventType, observer: Bool) {
        needsTopologyRebuild = true
        resetMotion(reason: observer ? "observer-disabled" : "filter-disabled")
        reportRecovery(); publish(.recovering)
        // Rebuild both streams on the next health tick. No captures are accepted
        // from a partially disabled topology.
    }
    private func filterEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            disabled(type: type, observer: false); return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == glideEventMarker || !desiredEnabled || isSuspended { return Unmanaged.passUnretained(event) }
        if type == .scrollWheel { return handleWheel(event) }
        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if type == .leftMouseDown || type == .leftMouseUp || type == .rightMouseDown || type == .rightMouseUp {
            filter.primary(type == .leftMouseDown || type == .leftMouseUp ? 0 : 1,
                           down: type == .leftMouseDown || type == .rightMouseDown)
            if type == .leftMouseDown || type == .rightMouseDown { resetMotion(reason: "primary-button") }
            return Unmanaged.passUnretained(event)
        }
        if type == .otherMouseDown {
            refreshPrimaryButtons()
            if (2...31).contains(button) { buttonDownCounts[button, default: 0] &+= 1 }
            lastInputFlags = event.flags.rawValue
            let supported = (button == 2 && settings.middleDragEnabled) || ((button == 3 || button == 4) && settings.sideButtonsEnabled)
            let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            let eligible = supported && !excluded && modifiers.isEmpty && filter.primaryButtons.isEmpty && observerOperational()
            let previous = filter.capturedButton
            let accepted = filter.down(button, eligible: eligible)
            lastFilterDecision = accepted ? "captured" : !supported ? "unsupported-button" : excluded ? "application-excluded" : !modifiers.isEmpty ? "modifier-held" : !filter.primaryButtons.isEmpty ? "primary-held" : !observerOperational() ? "observer-unavailable" : "overlapping-button"
            if accepted && previous != button { filterPressStartedAt = uptime(); output.cancelWheel() }
            return accepted ? nil : Unmanaged.passUnretained(event)
        }
        if type == .otherMouseUp {
            if (2...31).contains(button) { buttonUpCounts[button, default: 0] &+= 1 }
            return filter.up(button) ? nil : Unmanaged.passUnretained(event)
        }
        return Unmanaged.passUnretained(event)
    }
    private func observe(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { disabled(type: type, observer: true); return }
        guard desiredEnabled, !isSuspended, event.getIntegerValueField(.eventSourceUserData) != glideEventMarker else { return }
        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if type == .otherMouseDown, (2...31).contains(button) {
            observedDownCounts[button, default: 0] &+= 1
        }
        if type == .otherMouseUp, (2...31).contains(button) { observedUpCounts[button, default: 0] &+= 1 }
        if type == .leftMouseDown || type == .rightMouseDown {
            observedPrimaryButtons.insert(type == .leftMouseDown ? 0 : 1)
            resetMotion(reason: "primary-button-observed"); return
        }
        if type == .leftMouseUp || type == .rightMouseUp {
            observedPrimaryButtons.remove(type == .leftMouseUp ? 0 : 1); return
        }
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        if excluded || !modifiers.isEmpty {
            resetMotion(reason: excluded ? "application-excluded" : "modifier-held"); return
        }
        if type == .otherMouseDragged, let press = currentPress, press != button { return }
        // Recognition is authoritative here. It applies the same capture rules as the
        // active filter from the same physical event, so no per-port counters need
        // to agree across Mach ports; each press resolves on its own release.
        if type == .otherMouseDown, !machine.isTracking {
            refreshObservedPrimaryButtons()
            guard observedPrimaryButtons.isEmpty, observerOperational() else { return }
        }
        let point = pointerInput.point(for: type, event: event)
        let input: MouseInput
        switch type {
        case .otherMouseDown: input = .down(button: button, point: point)
        case .otherMouseUp: input = .up(button: button, point: point)
        case .mouseMoved, .otherMouseDragged, .leftMouseDragged, .rightMouseDragged: input = .move(point: point)
        default: return
        }
        let wasTracking = machine.isTracking
        let result = machine.handle(input)
        if type == .otherMouseDown, !wasTracking, result != .passThrough {
            currentPress = button
            gestureTargetPID = frontmostPID
            observedPressStartedAt = uptime()
            pointerInput.begin(button: button, at: event.location)
            gestureOrigin = event.location; maximumGestureDistance = 0; lastGestureReset = "none"
            deferredMiddle = DeferredMiddle(); middleScrollActive = false
            activity("观察到鼠标第 \(button + 1) 键")
        }
        if (type == .mouseMoved || type == .otherMouseDragged || type == .leftMouseDragged || type == .rightMouseDragged), wasTracking {
            movementCount &+= 1
            if let origin = gestureOrigin { maximumGestureDistance = max(maximumGestureDistance, hypot(event.location.x - origin.x, event.location.y - origin.y)) }
        }
        guard let press = currentPress else { return }
        if case let .scroll(dx, dy) = result {
            deferredMiddle.dx -= dx; deferredMiddle.dy -= dy
            deferredMiddle.point = event.location; deferredMiddle.flags = event.flags
            flushMiddle()
        }
        if type == .otherMouseUp, press == button {
            let completion = Completion(result: result, point: event.location, targetPID: gestureTargetPID,
                middle: deferredMiddle, middleStarted: middleScrollActive)
            currentPress = nil; pointerInput.reset(); gestureOrigin = nil
            deferredMiddle = DeferredMiddle(); middleScrollActive = false
            finish(completion)
        }
    }
    private func flushMiddle() {
        guard deferredMiddle.hasMotion else { return }
        output.middle(dx: deferredMiddle.dx, dy: deferredMiddle.dy,
            phase: middleScrollActive ? .changed : .began, at: deferredMiddle.point, flags: deferredMiddle.flags)
        middleScrollActive = true
        deferredMiddle.dx = 0; deferredMiddle.dy = 0
    }
    private func finish(_ completion: Completion) {
        if completion.middle.hasMotion {
            output.middle(dx: completion.middle.dx, dy: completion.middle.dy,
                phase: completion.middleStarted ? .changed : .began, at: completion.middle.point, flags: completion.middle.flags)
        }
        if completion.middleStarted || completion.middle.hasMotion {
            output.middle(dx: 0, dy: 0, phase: .ended, at: completion.point, flags: [])
        }
        if case let .action(action) = completion.result { executeAction(action, at: completion.point, targetPID: completion.targetPID) }
    }
    private func executeAction(_ action: MouseAction, at point: CGPoint, targetPID: pid_t?) {
        actionsRecognized &+= 1; lastRecognizedAction = action.rawValue
        let expected = actionGeneration
        activity("已识别：\(action.chineseTitle)")
        executor.execute(action, at: point, targetPID: targetPID) { [weak self] outcome in
            self?.submit { [weak self] in
                guard let self, self.actionGeneration == expected, self.desiredEnabled, !self.isSuspended else { return }
                switch outcome {
                case .submitted: self.actionsSubmitted &+= 1; self.activity("已提交：\(action.chineseTitle)")
                case .cancelled: self.activity("动作已取消：\(action.chineseTitle)")
                case .targetChanged: self.activity("目标已变化，未提交：\(action.chineseTitle)")
                case .sessionLocked: self.activity("会话已锁定，未提交：\(action.chineseTitle)")
                case .unavailable: self.activity("无法创建动作事件：\(action.chineseTitle)")
                }
            }
        }
    }
    private func handleWheel(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let identity = devices.identity(for: event)
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let proposed = NativeScrollRouting.Decision(handles: ScrollEventTransform.shouldHandle(kind: identity.kind,
            continuous: continuous, allowUnidentifiedDiscreteWheels: settings.allowUnidentifiedDiscreteWheels),
            reverseVertical: settings.reverseVertical, reverseHorizontal: settings.reverseHorizontal)
        let decision = nativeRouting.decision(senderID: identity.senderID,
            phase: event.getIntegerValueField(.scrollWheelEventScrollPhase), momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
            proposed: proposed, at: uptime())
        let route = identity.kind == .unknown && decision.handles ? "非连续兼容模式" : identity.kind.rawValue
        let description = "\(identity.name) · \(route) · \(continuous ? "连续" : "刻度")"
        if description != lastDeviceDescription {
            lastDeviceDescription = description
            DispatchQueue.main.async { [weak self] in self?.onScrollDevice?(description) }
        }
        guard decision.handles else { output.cancelWheel(); return Unmanaged.passUnretained(event) }
        if !event.flags.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty { output.cancelWheel(); return Unmanaged.passUnretained(event) }
        if !settings.smoothScrollEnabled || ScrollEventTransform.isNativeGesture(event) {
            output.cancelWheel()
            let transformed = ScrollEventTransform.reverse(event, vertical: decision.reverseVertical, horizontal: decision.reverseHorizontal)
            return transformed === event ? Unmanaged.passUnretained(event) : Unmanaged.passRetained(transformed)
        }
        // Numeric extraction only: no synthetic CGEvent construction/post on input thread.
        // Discrete wheel steps use the platform line step; continuous events keep pixels.
        let delta = ScrollEventTransform.scrollDistance(event)
        let dx = delta.dx * settings.scrollSpeed * (decision.reverseHorizontal ? -1 : 1)
        let dy = delta.dy * settings.scrollSpeed * (decision.reverseVertical ? -1 : 1)
        guard dx.isFinite, dy.isFinite else { return Unmanaged.passUnretained(event) }
        output.feedWheel(dx: dx, dy: dy, at: uptime(), point: event.location, flags: event.flags)
        return nil
    }
}

extension MouseAction {
    var chineseTitle: String {
        switch self {
        case .previousSpace: return "向左移动一个空间"
        case .nextSpace: return "向右移动一个空间"
        case .missionControl: return "调度中心"
        case .back: return "返回"
        case .forward: return "前进"
        case .middleClick: return "中键点击"
        }
    }
}
