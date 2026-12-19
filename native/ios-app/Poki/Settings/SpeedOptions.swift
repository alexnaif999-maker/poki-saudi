import SwiftUI

enum SpeedOptions {
    static let turboKey = "speed.turbo"
    static let stealthScreenKey = "speed.stealthScreen"
    static let liveGameModeKey = "speed.liveGameMode"
    static let appNamesKey = "testing.appNames"
    static let quickReadKey = "testing.quickRead"
    static let instantKey = "testing.instant"
    static let stateChanged = Notification.Name("OrbitSpeedOptionsChanged")

    static var stealthScreen: Bool {
        UserDefaults.standard.object(forKey: stealthScreenKey) as? Bool ?? true
    }

    static var liveGameMode: Bool {
        get {
            UserDefaults.standard.object(forKey: liveGameModeKey) as? Bool ?? false
        }
        set {
            UserDefaults.standard.set(newValue, forKey: liveGameModeKey)
            NotificationCenter.default.post(name: stateChanged, object: nil)
            OrbitLiveVisionStream.shared.refreshState()
        }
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
    @AppStorage(SpeedOptions.liveGameModeKey) private var liveGameMode = false
    @AppStorage(SpeedOptions.appNamesKey) private var appNames = true
    @AppStorage(SpeedOptions.quickReadKey) private var quickRead = true
    @AppStorage(SpeedOptions.instantKey) private var instant = true

    var body: some View {
        Section {
            Toggle("وضع اللعب والمشاهدة المباشرة ⚡🎮 (بث حي + لمس متعدد الأصابع)", isOn: $liveGameMode)
                .onChange(of: liveGameMode) { _, _ in
                    NotificationCenter.default.post(name: SpeedOptions.stateChanged, object: nil)
                    OrbitLiveVisionStream.shared.refreshState()
                }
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
                Text("فعّل وضع اللعب والمشاهدة المباشرة للألعاب السريعة والقتالية (مثل ببجي موبايل وغيرها): يستبدل لقطات الشاشة البطيئة ببث إطارات حي ومباشر مع استجابة فورية بدون انتظار شجرة العناصر، ويدعم التحكم بعدة أصابع بنفس اللحظة.")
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
