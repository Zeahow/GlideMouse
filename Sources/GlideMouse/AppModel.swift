import AppKit
import Combine
import SwiftUI
import MouseCore

@MainActor
final class AppModel: ObservableObject {
    // Strong process lifetime also covers menu-only launches and delayed permission requests.
    static let shared = AppModel()
    @Published var settings = SettingsStore.load() {
        didSet {
            applySettings()
            do { try SettingsStore.save(settings) }
            catch { message = "保存设置失败：\(error.localizedDescription)" }
        }
    }
    @Published private(set) var status: MouseEventService.Status = .stopped
    @Published private(set) var lastActivity = "尚未收到侧键操作"
    @Published private(set) var recoveryCount = 0
    @Published private(set) var lastScrollDevice = "尚未收到滚轮事件"
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var screenIsLocked = false
    @Published private(set) var sessionIsBlocked = false
    private let sessionLifecycle = SessionLifecycleCoordinator()
    private var sessionObservers: [NSObjectProtocol] = []
    @Published var message: String?
    @Published var selectedSettingsTab = 0
    private let service = MouseEventService()
    private let diagnosticEndpoint = DiagnosticEndpoint()
    private var cachedServiceDiagnostic: [String: String] = [:]
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastApplied: AppSettings?
    private var settingsWindow: NSWindowController?
    private var didRequestPermissionsThisLaunch = false
    private var didRequestInputMonitoringThisLaunch = false
    private var permissionRequestInProgress = false
    private var diagnosticSignal: DispatchSourceSignal?
    #if GLIDE_ENABLE_SELF_TEST
    private var endToEndTest: GestureEndToEndTest?
    #endif

    var statusTitle: String {
        if screenIsLocked { return "会话锁定，已暂停" }
        if sessionIsBlocked { return "会话未就绪，已暂停" }
        return status.title
    }
    var isRunning: Bool { !sessionIsBlocked && status == .running }

    init() {
        service.onStatus = { [weak self] in self?.handleStatus($0) }
        service.onScrollDevice = { [weak self] in self?.lastScrollDevice = $0 }
        service.onActivity = { [weak self] in self?.lastActivity = $0 }
        service.onRecovery = { [weak self] in self?.recoveryCount += 1 }
        diagnosticEndpoint.onRequest = { [weak self] in self?.updateDiagnosticSnapshot() }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFrontmost() }
        })
        sessionLifecycle.onChange = { [weak self] state in self?.sessionStateChanged(state) }
        let workspaceEvents: [(Notification.Name, SessionLifecycleCoordinator.Event)] = [
            (NSWorkspace.willSleepNotification, .willSleep),
            (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.sessionDidResignActiveNotification, .resignedActive),
            (NSWorkspace.sessionDidBecomeActiveNotification, .becameActive)
        ]
        for (name, event) in workspaceEvents {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sessionLifecycle.handle(event) }
            })
        }
        let distributed = DistributedNotificationCenter.default()
        for (name, event) in [("com.apple.screenIsLocked", SessionLifecycleCoordinator.Event.locked),
                              ("com.apple.screenIsUnlocked", SessionLifecycleCoordinator.Event.unlocked)] {
            sessionObservers.append(distributed.addObserver(forName: Notification.Name(name), object: nil,
                                                            queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sessionLifecycle.handle(event) }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.service.shutdown() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
        updateFrontmost()
        enableOneShotDiagnosticIfRequested()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            // Wait until the application has a foreground/window identity before asking TCC.
            let automaticRequest = self.settings.enabled && !self.sessionIsBlocked
                && !CommandLine.arguments.contains("--no-permission-prompt")
                && (!self.accessibilityGranted || self.status == .inputMonitoringRequired)
            if automaticRequest { self.selectedSettingsTab = 2 }
            if automaticRequest || CommandLine.arguments.contains("--settings") {
                self.showSettings()
                self.scheduleOwnWindowSnapshot()
            }
            if automaticRequest && !self.didRequestPermissionsThisLaunch {
                self.requestPermissions()
            }
        }
        #if GLIDE_ENABLE_SELF_TEST
        if let index = CommandLine.arguments.firstIndex(of: "--self-test-output"),
           CommandLine.arguments.indices.contains(index + 1) {
            let destination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.endToEndTest = GestureEndToEndTest(service: self.service, destination: destination) { [weak self] in
                    guard let self, !self.sessionIsBlocked else { return }
                    self.selectedSettingsTab = 2
                    self.showSettings()
                    self.scheduleOwnWindowSnapshot()
                }
                self.endToEndTest?.run()
            }
        }
        #endif
    }

    private func enableOneShotDiagnosticIfRequested() {
        guard let index = CommandLine.arguments.firstIndex(of: "--diagnostics-output"),
              CommandLine.arguments.indices.contains(index + 1) else { return }
        let destination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.service.diagnosticSnapshot { [weak self] counters in
                guard let self else { return }
                var snapshot = counters
                snapshot["status"] = self.statusTitle
                snapshot["lastActivity"] = self.lastActivity
                snapshot["postEventPermission"] = String(CGPreflightPostEventAccess())
                snapshot["accessibilityPermission"] = String(AXIsProcessTrusted())
                snapshot["inputMonitoringPermission"] = String(CGPreflightListenEventAccess())
                do {
                    let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                    // A single explicit snapshot, < several KB; never append or poll-write.
                    try data.write(to: destination, options: .withoutOverwriting)
                    self.diagnosticSignal?.cancel()
                } catch { self.message = "单次诊断保存失败：\(error.localizedDescription)" }
            }
        }
        diagnosticSignal = source
        source.resume()
    }

    func showGestureDiagnostic() {
        service.diagnosticSnapshot { [weak self] counters in
            guard let self else { return }
            self.message = "监听：\(counters["tapEnabled"] ?? "?")\n"
                + "侧键按下（原始编号）：\(counters["buttonDownCounts"] ?? "")\n"
                + "侧键松开：\(counters["buttonUpCounts"] ?? "")\n"
                + "跟踪移动次数：\(counters["trackingMovements"] ?? "0")\n"
                + "最近最大位移：\(counters["maximumGestureDistance"] ?? "0")\n"
                + "识别动作：\(counters["lastRecognizedAction"] ?? "none")\n"
                + "最近取消原因：\(counters["lastGestureReset"] ?? "none")\n"
                + "系统允许发送事件：\(CGPreflightPostEventAccess())\n"
                + "这些是固定大小的内存计数，不写日志文件。"
        }
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 540),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "GlideMouse · 设置"
            window.contentView = NSHostingView(rootView: SettingsView(model: self))
            window.center()
            settingsWindow = NSWindowController(window: window)
        }
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Optional local UI smoke-test capture: only our own view, never other windows.
    private func scheduleOwnWindowSnapshot() {
        guard let index = CommandLine.arguments.firstIndex(of: "--snapshot"),
              CommandLine.arguments.indices.contains(index + 1) else { return }
        let destination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let view = self?.settingsWindow?.window?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
            do { try png.write(to: destination, options: .withoutOverwriting) }
            catch { self?.message = "窗口快照保存失败：\(error.localizedDescription)" }
        }
    }

    func requestPermissions() {
        guard !permissionRequestInProgress else { return }
        didRequestPermissionsThisLaunch = true
        selectedSettingsTab = 2
        NSApp.activate(ignoringOtherApps: true)
        switch InputAuthorizationPolicy.request(accessibilityGranted: AXIsProcessTrusted(),
                                                activeTapWasRefused: status == .inputMonitoringRequired,
                                                inputMonitoringGranted: CGPreflightListenEventAccess()) {
        case .accessibility:
            permissionRequestInProgress = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            permissionRequestInProgress = false
        case .inputMonitoring: requestInputMonitoring()
        case .none:
            // Check actual active-tap capability before asking for broader permissions.
            service.recover()
        }
        refresh()
    }

    private func handleStatus(_ newStatus: MouseEventService.Status) {
        status = newStatus
        guard newStatus == .inputMonitoringRequired, settings.enabled, !sessionIsBlocked,
              !didRequestInputMonitoringThisLaunch,
              !CommandLine.arguments.contains("--no-permission-prompt") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.sessionIsBlocked, self.settings.enabled,
                  self.status == .inputMonitoringRequired else { return }
            self.selectedSettingsTab = 2
            self.showSettings()
            self.requestInputMonitoring()
        }
    }

    private func requestInputMonitoring() {
        guard !permissionRequestInProgress, AXIsProcessTrusted(), !CGPreflightListenEventAccess() else { return }
        permissionRequestInProgress = true
        didRequestInputMonitoringThisLaunch = true
        _ = CGRequestListenEventAccess()
        permissionRequestInProgress = false
        refresh()
    }

    func openPrivacy(_ suffix: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(suffix)") else { return }
        NSWorkspace.shared.open(url)
    }

    func recover() {
        refresh()
        service.recover()
    }

    func setExcludedApplications(_ text: String) {
        settings.excludedBundleIDs = text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func sessionStateChanged(_ state: SessionLifecycleCoordinator.State) {
        let wasBlocked = sessionIsBlocked
        screenIsLocked = state.locked
        sessionIsBlocked = state.isBlocked
        guard wasBlocked != sessionIsBlocked else { return }
        // Cancel immediately on entry. On exit, enable the effective configuration
        // BEFORE recovery clears the worker's suspension latch and rebuilds both taps.
        if sessionIsBlocked { service.suspend() }
        applySettings()
        if !sessionIsBlocked { service.recover() }
        updateDiagnosticSnapshot()
    }

    private func refresh() {
        let previousAccessibility = accessibilityGranted
        let previousInput = inputMonitoringGranted
        sessionLifecycle.refresh()
        accessibilityGranted = AXIsProcessTrusted()
        inputMonitoringGranted = CGPreflightListenEventAccess()
        applySettings()
        if settings.enabled && !sessionIsBlocked &&
            ((accessibilityGranted && !previousAccessibility) || (inputMonitoringGranted && !previousInput)) {
            service.recover()
        }
        updateDiagnosticSnapshot()
    }

    private func updateDiagnosticSnapshot() {
        publishDiagnosticSnapshot(cachedServiceDiagnostic)
        service.diagnosticSnapshot { [weak self] snapshot in
            guard let self else { return }
            self.cachedServiceDiagnostic = snapshot
            self.publishDiagnosticSnapshot(snapshot)
        }
    }

    private func publishDiagnosticSnapshot(_ values: [String: String]) {
        var snapshot = values
        snapshot["version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        snapshot["status"] = statusTitle
        snapshot["lastActivity"] = lastActivity
        snapshot["recoveryCount"] = String(recoveryCount)
        snapshot["accessibilityGranted"] = String(accessibilityGranted)
        snapshot["inputMonitoringGranted"] = String(inputMonitoringGranted)
        snapshot["screenIsLocked"] = String(screenIsLocked)
        snapshot["sessionIsBlocked"] = String(sessionIsBlocked)
        snapshot["smoothScrollEnabled"] = String(settings.smoothScrollEnabled)
        diagnosticEndpoint.update(snapshot)
    }

    private func applySettings() {
        var effective = settings.validated()
        effective.enabled = effective.enabled && !sessionIsBlocked
        guard effective != lastApplied else { return }
        lastApplied = effective
        service.configure(effective)
        updateFrontmost()
    }

    private func updateFrontmost() {
        let app = NSWorkspace.shared.frontmostApplication
        service.frontmostChanged(pid: app?.processIdentifier, bundleID: app?.bundleIdentifier)
    }
}
