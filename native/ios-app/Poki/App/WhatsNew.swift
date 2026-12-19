import SwiftUI

/// Localized release-note text held inside the single What's New catalog (100% Saudi Colloquial Arabic).
struct WhatsNewText: Equatable {
    let ar: String
    var en: String { ar }
    var zhHans: String { ar }
    var zhHant: String { ar }

    init(_ ar: String) {
        self.ar = ar
    }

    init(en: String, zhHans: String = "", zhHant: String = "") {
        self.ar = en
    }

    func resolved(for language: String = AppLocalization.language) -> String {
        ar
    }
}

/// One highlighted change shown in the What's New card.
struct WhatsNewItem: Equatable, Identifiable {
    let id: String
    let symbol: String
    let title: WhatsNewText
    let summary: WhatsNewText
}

/// The release notes for one ORBIT version, shared between the post-update popup and Settings > About.
struct WhatsNewRelease: Equatable, Identifiable {
    var id: String { version }
    let version: String
    let items: [WhatsNewItem]
}

/// Single source of truth for What's New content in Saudi Colloquial Arabic.
enum WhatsNewCatalog {
    static let current = WhatsNewRelease(
        version: "1.0.0",
        items: [
            WhatsNewItem(
                id: "antigravity-oauth-accounts",
                symbol: "person.badge.key.fill",
                title: WhatsNewText("ربط مباشر لحساباتك بدون مفاتيح API"),
                summary: WhatsNewText("اربط جمناي عبر Antigravity، أو حسابك في شات جي بي تي وكلود وOpenRouter بضغطة وحدة وبحفظ مشفّر داخل الجوال.")
            ),
            WhatsNewItem(
                id: "turbo-vision-typing",
                symbol: "bolt.fill",
                title: WhatsNewText("رؤية وكتابة وتحكم بالشاشة بسرعة الصاروخ"),
                summary: WhatsNewText("وضع السرعة الفائقة يقرأ الشاشة فوراً ويكتب دفعة وحدة بدون تقطيع وينفّذ أوامر فتح التطبيقات بلحظتها.")
            ),
            WhatsNewItem(
                id: "saudi-arabic-ui",
                symbol: "character.textbox",
                title: WhatsNewText("واجهة سعودية بالكامل وخط IBM Plex Sans Arabic"),
                summary: WhatsNewText("تصميم أوبسيديان زجاجي أنيق مع تخطيط يمين-يسار متقن بدون أي قصّ للنصوص على الجوانب.")
            ),
            WhatsNewItem(
                id: "smarter-live-voice",
                symbol: "waveform",
                title: WhatsNewText("محادثة صوتية أذكى وأخف"),
                summary: WhatsNewText("تسجيل فوري واستجابة أسرع، وتقدر تقول «وقف» لإلغاء المهمة أو «هدوء» لإيقاف القراءة الصوتية.")
            ),
            WhatsNewItem(
                id: "quick-app-picker",
                symbol: "at",
                title: WhatsNewText("منشن واختيار سريع للتطبيقات"),
                summary: WhatsNewText("اكتب «@» عشان تمنشن أي تطبيق، أو اضغط «+» لاختيار تطبيقاتك اللي تستخدمها دايم.")
            ),
            WhatsNewItem(
                id: "memory-and-skills",
                symbol: "bookmark.fill",
                title: WhatsNewText("ذاكرة ومهارات تتعلّم من أسلوبك"),
                summary: WhatsNewText("بطاقات المهام تعرض لك الذكريات والمهارات اللي استخدمها ORBIT عشان ينجز شغلك أسرع كل مرة.")
            ),
        ]
    )

    nonisolated static func release(
        for installedVersion: String = WhatsNew.installedVersion,
        catalog: WhatsNewRelease = current
    ) -> WhatsNewRelease? {
        let normalized = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized == catalog.version else { return nil }
        return catalog
    }
}

struct WhatsNewLaunchGate: Equatable {
    private(set) var scheduled = false
    private(set) var presented = false

    struct Context: Equatable {
        var firstFrameDisplayed: Bool
        var curtainUp: Bool
        var sceneActive: Bool
        var welcoming: Bool
        var detailsOpen: Bool
        var installMessageActive: Bool
        var pairingUnderWay: Bool
        var whatsNewOpen: Bool
    }

    mutating func beginSchedulingIfReady(context: Context, isDue: () -> Bool) -> Bool {
        guard !scheduled, !presented, canPresentNow(context: context), isDue() else { return false }
        scheduled = true
        return true
    }

    mutating func commitIfStillReady(context: Context, isDue: () -> Bool) -> Bool {
        guard scheduled, !presented else { return false }
        scheduled = false
        guard canPresentNow(context: context), isDue() else { return false }
        presented = true
        return true
    }

    private func canPresentNow(context: Context) -> Bool {
        context.firstFrameDisplayed
            && !context.curtainUp
            && context.sceneActive
            && !context.welcoming
            && !context.detailsOpen
            && !context.installMessageActive
            && !context.pairingUnderWay
            && !context.whatsNewOpen
    }
}

enum WhatsNew {
    static let seenVersionKey = "pokiWhatsNewSeenVersion"

    nonisolated static var installedVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func decide(
        installedVersion: String = WhatsNew.installedVersion,
        priorFirstRun: String? = nil,
        defaults: UserDefaults = .standard,
        sessionsFolder: URL = SessionStore.defaultFolder
    ) {
        let normalized = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        guard defaults.string(forKey: seenVersionKey) == nil else { return }
        guard priorFirstRun == nil else { return }
        let isFreshInstall: Bool
        if let firstRun = defaults.string(forKey: FirstRun.key) {
            isFreshInstall = firstRun == FirstRun.Record.due.rawValue
        } else {
            isFreshInstall = !EarlierVersion.leftTraces(defaults: defaults, sessionsFolder: sessionsFolder)
        }
        if isFreshInstall {
            defaults.set(normalized, forKey: seenVersionKey)
        }
    }

    nonisolated static func shouldPresent(
        installedVersion: String = WhatsNew.installedVersion,
        catalog: WhatsNewRelease = WhatsNewCatalog.current,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let release = WhatsNewCatalog.release(for: installedVersion, catalog: catalog) else { return false }
        if defaults.string(forKey: FirstRun.key) == FirstRun.Record.due.rawValue { return false }
        return defaults.string(forKey: seenVersionKey) != release.version
    }

    static func isDueAtLaunch(
        installedVersion: String = WhatsNew.installedVersion,
        catalog: WhatsNewRelease = WhatsNewCatalog.current,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments["pokiScreen"] as? String == "whatsNew" { return true }
        if ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil { return false }
        if arguments.keys.contains(where: { $0.hasPrefix("poki") }) { return false }
        return shouldPresent(installedVersion: installedVersion, catalog: catalog, defaults: defaults)
    }

    nonisolated static func markSeen(
        version: String = WhatsNew.installedVersion,
        catalog: WhatsNewRelease = WhatsNewCatalog.current,
        defaults: UserDefaults = .standard
    ) {
        guard let release = WhatsNewCatalog.release(for: version, catalog: catalog) else { return }
        defaults.set(release.version, forKey: seenVersionKey)
        if defaults === UserDefaults.standard { SettingsVault.save() }
    }
}

private enum WhatsNewMotion {
    static let headerSpring = Animation.interpolatingSpring(mass: 1, stiffness: 260, damping: 22)
    static let cardSpring = Animation.interpolatingSpring(mass: 1, stiffness: 240, damping: 24).delay(0.06)
    static let buttonSpring = Animation.interpolatingSpring(mass: 1, stiffness: 240, damping: 24).delay(0.16)
    static func rowSpring(index: Int) -> Animation {
        Animation.interpolatingSpring(mass: 1, stiffness: 250, damping: 24).delay(0.10 + Double(min(index, 5)) * 0.04)
    }
    static let pressSpring = Animation.spring(duration: 0.22, bounce: 0.2)
}

struct WhatsNewView: View {
    var release: WhatsNewRelease = WhatsNewCatalog.current
    var onContinue: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var iconCircleSize: CGFloat = 38
    @State private var appeared = false

    private var dark: Bool { scheme == .dark }
    private static let primaryInk = Color(light: 0x0B0C0E, dark: 0xF5F6F8)
    private static let secondaryInk = Color(light: 0x5C606A, dark: 0x9CA3AF)

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    header
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                        .padding(.horizontal, 24)
                        .opacity(appeared || reduceMotion ? 1 : 0)
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.94)
                        .offset(y: appeared || reduceMotion ? 0 : 10)
                        .animation(reduceMotion ? nil : WhatsNewMotion.headerSpring, value: appeared)

                    card
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .opacity(appeared || reduceMotion ? 1 : 0)
                        .offset(y: appeared || reduceMotion ? 0 : 16)
                        .animation(reduceMotion ? nil : WhatsNewMotion.cardSpring, value: appeared)
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            continueBar
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 12)
                .animation(reduceMotion ? nil : WhatsNewMotion.buttonSpring, value: appeared)
        }
        .background { backdrop }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whatsNew.screen")
        .onAppear { appeared = true }
    }

    private var backdrop: some View {
        LinearGradient(
            stops: dark
                ? [
                    .init(color: Color(hex: 0x16181F), location: 0.0),
                    .init(color: Color(hex: 0x0D0E12), location: 0.30),
                    .init(color: Tint.page, location: 0.58),
                    .init(color: Tint.page, location: 1.0),
                ]
                : [
                    .init(color: Color(hex: 0xEAECEF), location: 0.0),
                    .init(color: Color(hex: 0xF3F4F6), location: 0.28),
                    .init(color: Tint.page, location: 0.56),
                    .init(color: Tint.page, location: 1.0),
                ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(spacing: 8) {
            ZStack {
                RadialGradient(
                    stops: dark
                        ? [
                            .init(color: Color.white.opacity(0.18), location: 0.0),
                            .init(color: Color.white.opacity(0.06), location: 0.40),
                            .init(color: Color.clear, location: 0.72),
                        ]
                        : [
                            .init(color: Color.white.opacity(0.95), location: 0.0),
                            .init(color: Color(hex: 0xE5E7EB).opacity(0.45), location: 0.42),
                            .init(color: Color.clear, location: 0.72),
                        ],
                    center: .center,
                    startRadius: 0,
                    endRadius: 56
                )
                .frame(width: 112, height: 112)

                if let image = ORBITMood.cutout(.ready, small: true) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 88, height: 88)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0.0),
                                    .init(color: .black, location: 0.78),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            }
            .frame(width: 92, height: 92)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                let effectiveTitleSize = min(titleSize, 38)
                Text(verbatim: AppLocalization.text(LocalizedStringResource("What’s New")))
                    .font(Prominent.font(size: effectiveTitleSize, relativeTo: .title, .bold))
                    .foregroundStyle(Self.primaryInk)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("whatsNew.title")

                Text(verbatim: "ORBIT \(release.version)")
                    .font(.allo(.footnote, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Tint.blueText)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 12)
                    .background(
                        Capsule().fill(dark ? Color.white.opacity(0.10) : Color.white.opacity(0.84))
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                            lineWidth: 1
                        )
                    )
                    .accessibilityIdentifier("whatsNew.version")
            }
        }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let circle = min(48, max(36, iconCircleSize))
        let dividerLeading = 16 + circle + 13
        let language = AppLocalization.language

        return VStack(spacing: 0) {
            ForEach(Array(release.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(dark ? Color.white.opacity(0.08) : Color(hex: 0xECEEF2))
                        .frame(height: 1)
                        .padding(.leading, dividerLeading)
                        .padding(.trailing, 16)
                }

                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: item.symbol)
                        .font(.system(size: circle * 0.41, weight: .medium))
                        .foregroundStyle(Tint.blueText)
                        .frame(width: circle, height: circle)
                        .background(Tint.blueSoft, in: .circle)
                        .padding(.top, 1)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.title.resolved(for: language))
                            .font(.allo(.subheadline, .semibold))
                            .foregroundStyle(Self.primaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: item.summary.resolved(for: language))
                            .font(.allo(.footnote))
                            .foregroundStyle(Self.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("whatsNew.item.\(item.id)")
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 8)
                .animation(reduceMotion ? nil : WhatsNewMotion.rowSpring(index: index), value: appeared)
            }
        }
        .padding(.vertical, 8)
        .background(
            shape.fill(dark ? Color(hex: 0x13151B).opacity(0.94) : Color.white.opacity(0.96))
        )
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06), lineWidth: 1)
        )
        .shadow(
            color: dark ? Color.black.opacity(0.40) : Color.black.opacity(0.07),
            radius: 16,
            y: 6
        )
    }

    static let continueFill = [Color(hex: 0x181A20), Color(hex: 0x0B0C0E)]

    private var continueBar: some View {
        Button(action: onContinue) {
            Text(verbatim: AppLocalization.text(LocalizedStringResource("Continue")))
                .font(.allo(.body, .semibold))
                .foregroundStyle(dark ? Color(hex: 0x0A0B0D) : .white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(
                    Capsule().fill(
                        dark
                            ? LinearGradient(colors: [Color(hex: 0xF5F6F8), Color(hex: 0xDCDFE6)], startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: Self.continueFill, startPoint: .top, endPoint: .bottom)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        Color.white.opacity(dark ? 0.35 : 0.18),
                        lineWidth: 1
                    )
                )
                .shadow(
                    color: Color.black.opacity(dark ? 0.35 : 0.20),
                    radius: 14,
                    y: 6
                )
                .contentShape(.capsule)
        }
        .buttonStyle(WhatsNewContinueButtonStyle(reduceMotion: reduceMotion))
        .accessibilityIdentifier("whatsNew.continue")
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }
}

private struct WhatsNewContinueButtonStyle: ButtonStyle {
    var reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(reduceMotion ? nil : WhatsNewMotion.pressSpring, value: configuration.isPressed)
    }
}
