import AppKit

/// Read-only, same-login-session status endpoint. No event stream and no files.
/// A developer can request a bounded snapshot without special app launch arguments.
final class DiagnosticEndpoint {
    static var name: CFString { "local.GlideMouse.status.\(getuid())" as CFString }
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private var snapshot: [String: String] = ["status": "starting"]
    var onRequest: (() -> Void)?

    init() {
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: CFMessagePortCallBack = { _, message, _, info in
            guard message == 0, let info else { return nil }
            let endpoint = Unmanaged<DiagnosticEndpoint>.fromOpaque(info).takeUnretainedValue()
            endpoint.onRequest?()
            guard let data = try? JSONSerialization.data(withJSONObject: endpoint.snapshot,
                                                        options: [.sortedKeys]) else { return nil }
            return Unmanaged.passRetained(data as CFData)
        }
        var shouldFree: DarwinBoolean = false
        guard let port = CFMessagePortCreateLocal(nil, Self.name, callback, &context, &shouldFree),
              let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else { return }
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    /// Main-run-loop owned, same as the endpoint callback.
    func update(_ snapshot: [String: String]) { self.snapshot = snapshot }
    deinit {
        if let port { CFMessagePortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}
