import Foundation

struct AppSettings: Codable, Equatable {
    var enabled = true
    var sideButtonsEnabled = true
    var middleDragEnabled = true
    var invertSpaceDirection = true
    var gestureThreshold = 18.0
    var smoothScrollEnabled = true
    var scrollSpeed = 2.0
    var reverseVertical = true
    var reverseHorizontal = false
    var excludedBundleIDs: [String] = []
    var allowUnidentifiedDiscreteWheels = true

    init() {}
    private enum CodingKeys: String, CodingKey {
        case enabled, sideButtonsEnabled, middleDragEnabled, invertSpaceDirection, gestureThreshold
        case smoothScrollEnabled, scrollSpeed, reverseVertical, reverseHorizontal, excludedBundleIDs
        case allowUnidentifiedDiscreteWheels
    }
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        sideButtonsEnabled = try values.decodeIfPresent(Bool.self, forKey: .sideButtonsEnabled) ?? sideButtonsEnabled
        middleDragEnabled = try values.decodeIfPresent(Bool.self, forKey: .middleDragEnabled) ?? middleDragEnabled
        invertSpaceDirection = try values.decodeIfPresent(Bool.self, forKey: .invertSpaceDirection) ?? invertSpaceDirection
        gestureThreshold = try values.decodeIfPresent(Double.self, forKey: .gestureThreshold) ?? gestureThreshold
        smoothScrollEnabled = try values.decodeIfPresent(Bool.self, forKey: .smoothScrollEnabled) ?? smoothScrollEnabled
        scrollSpeed = try values.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? scrollSpeed
        reverseVertical = try values.decodeIfPresent(Bool.self, forKey: .reverseVertical) ?? reverseVertical
        reverseHorizontal = try values.decodeIfPresent(Bool.self, forKey: .reverseHorizontal) ?? reverseHorizontal
        excludedBundleIDs = try values.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? excludedBundleIDs
        allowUnidentifiedDiscreteWheels = try values.decodeIfPresent(Bool.self, forKey: .allowUnidentifiedDiscreteWheels)
            ?? allowUnidentifiedDiscreteWheels
    }

    func validated() -> AppSettings {
        var result = self
        result.gestureThreshold = gestureThreshold.isFinite ? min(100, max(6, gestureThreshold)) : 18
        result.scrollSpeed = scrollSpeed.isFinite ? min(5, max(0.25, scrollSpeed)) : 2
        result.excludedBundleIDs = Array(Set(excludedBundleIDs.filter { !$0.isEmpty })).sorted()
        return result
    }
}

/// Only settings are persisted. No mouse paths, keyboard input, or page contents are saved.
enum SettingsStore {
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GlideMouse", isDirectory: true)
    static let file = directory.appendingPathComponent("settings.json")

    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings.validated()
    }

    static func save(_ settings: AppSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings.validated()).write(to: file, options: .atomic)
    }
}
