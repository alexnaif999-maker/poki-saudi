import Foundation

/// Saudi Arabic display language for known app names and home quick actions.
enum AppLanguage {
    case english, arabic, simplifiedChinese, traditionalChinese

    static var current: AppLanguage { .arabic }
}

/// App identities stay in storage and icon lookups; only these names reach presentation text.
enum AppName {
    static func display(_ value: String?) -> String? {
        guard let name = value?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              name.lowercased() != "unknown", !name.hasPrefix("Home screen") else { return nil }
        if let known = KnownApps.find(name) {
            return known.name(in: .arabic)
        }
        if let installed = DynamicApps.name(forID: name) { return installed }
        guard !name.contains(".") || name.contains(where: \.isWhitespace) else { return nil }
        return name
    }
}
