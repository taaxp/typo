import Foundation

/// What this particular build ships with. The simple (free Apple ID) build has no
/// extensions and no entitlements, so screens hide what cannot work instead of
/// offering dead buttons. The full build (project-full.yml) turns these on by itself.
enum BuildFeatures {
    private static func hasExtension(_ name: String) -> Bool {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: plugins.appendingPathComponent("\(name).appex").path)
    }
    /// The custom keyboard extension is embedded.
    static let hasKeyboard = hasExtension("TypoKeyboard")
    /// The widgets extension (home screen widgets, Control Centre control) is embedded.
    static let hasWidgets = hasExtension("TypoWidgets")
    /// The share extension is embedded.
    static let hasShareExtension = hasExtension("TypoShare")
    /// iCloud sync needs the App Group and iCloud entitlements.
    static var hasICloudSync: Bool { TypoStore.hasAppGroup }
}
