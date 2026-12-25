/// Permission requests depend on the actual modifying-tap result, not two cached booleans.
public enum InputAuthorizationRequest: Equatable {
    case none, accessibility, inputMonitoring
}

public enum InputAuthorizationPolicy {
    public static func request(accessibilityGranted: Bool, activeTapWasRefused: Bool,
                               inputMonitoringGranted: Bool) -> InputAuthorizationRequest {
        if !accessibilityGranted { return .accessibility }
        if activeTapWasRefused && !inputMonitoringGranted { return .inputMonitoring }
        return .none
    }
}
