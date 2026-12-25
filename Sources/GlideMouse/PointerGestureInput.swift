import AppKit
import MouseCore

/// Recognize relative hardware motion, independently of cursor clamping at screen edges.
/// This adapter never suppresses pointer motion or repositions the pointer.
struct PointerGestureInput {
    static let movementMask = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    // Only the passive HID observer recognizes the COMPLETE button/movement sequence.
    static let observationMask: CGEventMask = [CGEventType.otherMouseDown, .otherMouseUp,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        .reduce(movementMask) { $0 | (CGEventMask(1) << $1.rawValue) }
    // Session-level filtering never subscribes to movement.
    static let activeEventMask: CGEventMask = [CGEventType.otherMouseDown, .otherMouseUp, .scrollWheel,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    private(set) var button: Int?
    private var position = PointerPoint(x: 0, y: 0)

    mutating func reset() { button = nil; position = PointerPoint(x: 0, y: 0) }
    mutating func begin(button: Int, at point: CGPoint) {
        guard self.button == nil else { return }
        self.button = button
        position = PointerPoint(x: point.x, y: point.y)
    }
    mutating func point(for type: CGEventType, event: CGEvent) -> PointerPoint {
        guard let button else { return PointerPoint(x: event.location.x, y: event.location.y) }
        let eventButton = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged
            || (type == .otherMouseDragged && eventButton == button) {
            let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
            let dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            position.x += dx
            position.y += dy
        }
        return position
    }

    /// Pointer movement is ALWAYS the exact original event: no copying, retyping,
    /// coordinate/flag/delta rewriting, reinjection, or suppression, captured or not.
    static func forwardMovement(type: CGEventType, event: CGEvent, captured: Bool) -> Unmanaged<CGEvent> {
        Unmanaged.passUnretained(event)
    }
}
