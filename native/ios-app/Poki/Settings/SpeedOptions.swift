import SwiftUI

enum SpeedOptions {
    static let turboKey = "speed.turbo"
    static let stealthScreenKey = "speed.stealthScreen"
    static let appNamesKey = "testing.appNames"
    static let quickReadKey = "testing.quickRead"
    static let instantKey = "testing.instant"

    static var stealthScreen: Bool {
        UserDefaults.standard.object(forKey: stealthScreenKey) as? Bool ?? true
    }

    static var turbo: Bool {
        UserDefaults.standard.object(forKey: turboKey) as? Bool
            ?? PokiLiveOverrideCache.speedOverride()?.turbo
            ?? true
    }
    static var appNames: Bool { UserDefaults.standard.object(forKey: appNamesKey) as? Bool ?? true }
    static var quickRead: Bool {
        UserDefaults.standard.object(forKey: quickReadKey) as? Bool
            ?? PokiLiveOverrideCache.speedOverride()?.quickRead
            ?? true
    }
    static var instant: Bool {
        UserDefaults.standard.object(forKey: instantKey) as? Bool
            ?? PokiLiveOverrideCache.speedOverride()?.instant
            ?? true
    }
}

struct SpeedTestingSection: View {
    @AppStorage(SpeedOptions.turboKey) private var turbo = true
    @AppStorage(SpeedOptions.stealthScreenKey) private var stealthScreen = true
    @AppStorage(SpeedOptions.appNamesKey) private var appNames = true
    @AppStorage(SpeedOptions.quickReadKey) private var quickRead = true
    @AppStorage(SpeedOptions.instantKey) private var instant = true

    var body: some View {
        Section {
            Toggle("Turbo Vision & Typing", isOn: $turbo)
            Toggle("تحكم خفي بدون تعتيم أو نصوص على الشاشة", isOn: $stealthScreen)
            Toggle("Apps by Name", isOn: $appNames)
            Toggle("Read When the Screen Settles", isOn: $quickRead)
        } header: {
            Group {
                Text("Speed")
            }
            .settingsHeader()
        } footer: {
            Group {
                Text("On by default. Turbo Vision & Typing speeds up screen reading, touch gestures, and keyboard typing without pauses. Read When the Screen Settles reads the screen right away once it stabilizes instead of waiting.")
            }
            .settingsFooter()
        }
        Section {
            Toggle("Quick Requests", isOn: $instant)
        } footer: {
            Text("On by default. In text chat, Poki opens recognized apps right away or checks your iOS version instantly without waiting for the model.")
                .settingsFooter()
        }
    }
}
