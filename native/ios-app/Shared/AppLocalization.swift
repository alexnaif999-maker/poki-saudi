import Foundation
import Observation

/// Poki's Saudi Colloquial Arabic localization coordinator (`ar-SA` / `ar`).
/// Enforces right-to-left Saudi Arabic across the app and widget extension with zero foreign-language leakage.
@Observable final class AppLocalization {
    static let shared = AppLocalization()
    static let key = "uiLanguage"
    static let effectiveKey = "effectiveUILanguage"
    static let system = "ar-SA"
    static let saudiArabic = "ar"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let appGroupDefaults: UserDefaults
    @ObservationIgnored private let cache: LocalizationCache

    var preference: String {
        didSet {
            let enforced = Self.saudiArabic
            if preference != enforced {
                preference = enforced
                return
            }
            defaults.set(enforced, forKey: Self.key)
            publish()
        }
    }

    init(defaults: UserDefaults = .standard, appGroupDefaults: UserDefaults = SharedContainer.defaults) {
        self.defaults = defaults
        self.appGroupDefaults = appGroupDefaults
        self.cache = LocalizationCache(supported: Self.languages)
        self.preference = Self.saudiArabic
        defaults.set(Self.saudiArabic, forKey: Self.key)
        appGroupDefaults.set(Self.saudiArabic, forKey: Self.effectiveKey)
    }

    static let languages: [String] = ["ar"]

    static func resolve(_ preference: String, supported: [String], preferred: [String]) -> String {
        "ar"
    }

    private var resolved: LocalizationCache.Value {
        cache.value(for: preference)
    }

    var language: String { resolved.language }
    var locale: Locale { resolved.locale }
    var bundle: Bundle { resolved.bundle }

    func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        let localized = String(localized: resource)
        #if POKI_APP
        if let override = PokiLiveOverrideCache.stringOverride(for: localized)
            ?? PokiLiveOverrideCache.stringOverride(for: resource.key) {
            return override
        }
        #endif
        return localized
    }

    func publish() {
        appGroupDefaults.set(language, forKey: Self.effectiveKey)
    }

    #if !POKI_APP
    private static let widgetCache = LocalizationCache(supported: languages)
    #endif

    private static var resolved: LocalizationCache.Value {
        #if POKI_APP
        return shared.resolved
        #else
        return widgetCache.value(for: saudiArabic)
        #endif
    }

    static var language: String { resolved.language }
    static var locale: Locale { resolved.locale }

    static func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        let localized = String(localized: resource)
        #if POKI_APP
        if let override = PokiLiveOverrideCache.stringOverride(for: localized)
            ?? PokiLiveOverrideCache.stringOverride(for: resource.key) {
            return override
        }
        #endif
        return localized
    }

    static var bundle: Bundle { resolved.bundle }

    static func publish() {
        #if POKI_APP
        shared.publish()
        #else
        SharedContainer.defaults.set(language, forKey: effectiveKey)
        #endif
    }
}

final class LocalizationCache {
    struct Value {
        let language: String
        let locale: Locale
        let bundle: Bundle
    }

    private let lock = NSLock()
    private let supported: [String]
    private let preferred: () -> [String]
    private let currentLocale: () -> Locale
    private let notifications: NotificationCenter
    private var observer: NSObjectProtocol?
    private var cached: (preference: String, value: Value)?

    init(supported: [String], notifications: NotificationCenter = .default,
         preferred: @escaping () -> [String] = { ["ar-SA", "ar"] },
         currentLocale: @escaping () -> Locale = { Locale(identifier: "ar-SA") }) {
        self.supported = supported
        self.preferred = preferred
        self.currentLocale = currentLocale
        self.notifications = notifications
        observer = notifications.addObserver(forName: NSLocale.currentLocaleDidChangeNotification,
                                              object: nil, queue: nil) { [weak self] _ in
            self?.invalidate()
        }
    }

    deinit {
        if let observer { notifications.removeObserver(observer) }
    }

    private func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
    }

    func value(for preference: String) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.preference == preference { return cached.value }
        let language = "ar"
        var components = Locale.Components(identifier: "ar-SA")
        if let region = currentLocale().region {
            components.languageComponents.region = region
        }
        let bundle = Bundle.main.path(forResource: "ar", ofType: "lproj")
            .flatMap(Bundle.init(path:))
            ?? Bundle.main.path(forResource: "ar-SA", ofType: "lproj")
            .flatMap(Bundle.init(path:))
            ?? .main
        let value = Value(language: language, locale: Locale(components: components), bundle: bundle)
        cached = (preference, value)
        return value
    }
}
