import AppKit
import IOKit
import Darwin

/// Identity-based routing, informed by LinearMouse's documented HID-sender approach.
/// No upstream implementation is copied. SPI is resolved at runtime, never assumed present.
final class ScrollDeviceResolver {
    enum Kind: String { case mouse, trackpad, unknown }
    struct Identity {
        var kind: Kind
        var name: String
        var senderID: UInt64
    }
    private typealias CopyHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias HIDSenderID = @convention(c) (CFTypeRef) -> UInt64
    private typealias RawButtonState = @convention(c) (Int32, UInt32) -> Bool
    private static let rawButtonState: RawButtonState? = {
        guard let framework = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let symbol = dlsym(framework, "CGEventSourceButtonState") else { return nil }
        return unsafeBitCast(symbol, to: RawButtonState.self)
    }()
    // Swift's CGMouseButton enum has only 0/1/2, but the public C API accepts side-button numbers.
    static func isPhysicalButtonDown(_ rawButton: Int) -> Bool? {
        guard (0...31).contains(rawButton), let rawButtonState else { return nil }
        return rawButtonState(Int32(CGEventSourceStateID.hidSystemState.rawValue), UInt32(rawButton))
    }
    private let copyHIDEvent: CopyHIDEvent?
    private let hidSenderID: HIDSenderID?
    private let queue = DispatchQueue(label: "local.GlideMouse.device-resolution", qos: .utility)
    private let lock = NSLock()
    private var cache: [UInt64: Identity] = [:]
    private var pending: Set<UInt64> = []
    private var generation: UInt64 = 0

    var supportsExactIdentity: Bool { copyHIDEvent != nil && hidSenderID != nil }

    init() {
        let graphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        let hid = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        copyHIDEvent = graphics.flatMap { dlsym($0, "CGEventCopyIOHIDEvent") }
            .map { unsafeBitCast($0, to: CopyHIDEvent.self) }
        hidSenderID = hid.flatMap { dlsym($0, "IOHIDEventGetSenderID") }
            .map { unsafeBitCast($0, to: HIDSenderID.self) }
        // Framework handles intentionally remain loaded for this process's lifetime.
    }

    func reset() {
        lock.lock()
        generation &+= 1
        cache.removeAll()
        pending.removeAll()
        lock.unlock()
    }

    func identity(for event: CGEvent) -> Identity {
        guard let copyHIDEvent, let hidSenderID,
              let unmanaged = copyHIDEvent(event) else {
            return Identity(kind: .unknown, name: "设备身份不可用", senderID: 0)
        }
        let hidEvent = unmanaged.takeRetainedValue()
        let sender = hidSenderID(hidEvent)
        guard sender != 0 else { return Identity(kind: .unknown, name: "无设备来源", senderID: 0) }
        lock.lock()
        if let found = cache[sender] { lock.unlock(); return found }
        let expectedGeneration = generation
        let shouldResolve = pending.insert(sender).inserted
        lock.unlock()
        if shouldResolve {
            // Registry traversal must not run inside the event-tap callback.
            queue.async { [weak self] in
                let resolved = Self.resolve(senderID: sender)
                guard let self else { return }
                self.lock.lock()
                if self.generation == expectedGeneration {
                    self.cache[sender] = resolved
                    self.pending.remove(sender)
                }
                self.lock.unlock()
            }
        }
        return Identity(kind: .unknown, name: "正在识别设备", senderID: sender)
    }

    private static func resolve(senderID: UInt64) -> Identity {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(senderID))
        guard service != 0 else { return Identity(kind: .unknown, name: "未找到 HID 设备", senderID: senderID) }
        var entry = service
        var chain: [[String: Any]] = []
        for _ in 0..<10 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let properties {
                chain.append(properties.takeRetainedValue() as NSDictionary as? [String: Any] ?? [:])
            }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            if result != KERN_SUCCESS || parent == 0 { entry = 0; break }
            entry = parent
        }
        if entry != 0 { IOObjectRelease(entry) }
        let classification = classify(propertyChain: chain)
        return Identity(kind: classification.kind, name: classification.name, senderID: senderID)
    }

    /// Pure property classification is separately tested without live input or SPI.
    static func classify(propertyChain: [[String: Any]]) -> (kind: Kind, name: String) {
        var mouse = false
        var trackpad = false
        var magicMouse = false
        var name = "未知设备"
        for properties in propertyChain {
            if name == "未知设备", let product = properties["Product"] as? String { name = product }
            let vendor = (properties["VendorID"] as? NSNumber)?.intValue
            let product = (properties["ProductID"] as? NSNumber)?.intValue
            if [0x004C, 0x05AC].contains(vendor ?? -1), [0x0269, 0x030D].contains(product ?? -1) {
                magicMouse = true
            }
            if vendor == 0x05AC, [0x0273, 0x0276, 0x0278, 0x0340].contains(product ?? -1) {
                trackpad = true
            }
            if let productName = properties["Product"] as? String,
               productName.localizedCaseInsensitiveContains("trackpad") { trackpad = true }
            var pairs = properties["DeviceUsagePairs"] as? [[String: Any]] ?? []
            pairs.append(["DeviceUsagePage": properties["PrimaryUsagePage"] ?? -1,
                          "DeviceUsage": properties["PrimaryUsage"] ?? -1])
            for pair in pairs {
                let page = (pair["DeviceUsagePage"] as? NSNumber)?.intValue ?? -1
                let usage = (pair["DeviceUsage"] as? NSNumber)?.intValue ?? -1
                if page == 0x0D && usage == 0x05 { trackpad = true }
                if page == 0x01 && [0x01, 0x02].contains(usage) { mouse = true }
            }
        }
        if magicMouse { return (.mouse, name) }
        if trackpad { return (.trackpad, name) }
        return (mouse ? .mouse : .unknown, name)
    }
}
