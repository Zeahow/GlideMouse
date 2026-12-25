import AppKit

/// Read only the lock-state boolean. Never obtain credentials or attempt to unlock a session.
enum SessionAccessState {
    static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }
}
