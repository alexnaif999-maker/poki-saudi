import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import SwiftUI
import UIKit

/// Comprehensive app-wide security & privacy shield for Poki:
/// 1. Optional Face ID / Touch ID / Passcode lock on app launch and background resume.
/// 2. App Switcher frosted privacy curtain when the app leaves the foreground (`scenePhase != .active`).
/// 3. Local-only auto-expiring clipboard helper for sensitive codes, tokens, and pairing links.
/// 4. Real-time secret & OAuth token redaction before any diagnostic or runtime log hits memory or disk.
@MainActor
@Observable
final class AppSecurityShield {
    static let shared = AppSecurityShield()

    static let appLockEnabledKey = "security.appLock.enabled"
    static let appLockGraceSecondsKey = "security.appLock.graceSeconds"
    static let privacyCurtainKey = "security.privacyCurtain.enabled"
    static let sensitiveClipboardExpirySeconds: TimeInterval = 90

    enum GracePeriod: Int, CaseIterable, Identifiable {
        case immediately = 0
        case oneMinute = 60
        case fiveMinutes = 300

        var id: Int { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .immediately: "Immediately"
            case .oneMinute: "After 1 Minute"
            case .fiveMinutes: "After 5 Minutes"
            }
        }
    }

    private let defaults: UserDefaults
    private(set) var isLocked = false
    private(set) var isAuthenticating = false
    private(set) var biometricName = "Face ID"
    private var backgroundedAt: Date?

    var appLockEnabled: Bool {
        didSet {
            defaults.set(appLockEnabled, forKey: Self.appLockEnabledKey)
            if !appLockEnabled {
                isLocked = false
                backgroundedAt = nil
            }
        }
    }

    var gracePeriod: GracePeriod {
        didSet {
            defaults.set(gracePeriod.rawValue, forKey: Self.appLockGraceSecondsKey)
        }
    }

    var privacyCurtainEnabled: Bool {
        didSet {
            defaults.set(privacyCurtainEnabled, forKey: Self.privacyCurtainKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let lockOn = defaults.bool(forKey: Self.appLockEnabledKey)
        self.appLockEnabled = lockOn
        let rawGrace = defaults.object(forKey: Self.appLockGraceSecondsKey) as? Int ?? 0
        self.gracePeriod = GracePeriod(rawValue: rawGrace) ?? .immediately
        if defaults.object(forKey: Self.privacyCurtainKey) == nil {
            self.privacyCurtainEnabled = true
        } else {
            self.privacyCurtainEnabled = defaults.bool(forKey: Self.privacyCurtainKey)
        }
        self.isLocked = lockOn
        refreshBiometricType()
    }

    func refreshBiometricType() {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .touchID:
            biometricName = "Touch ID"
        case .opticID:
            biometricName = "Optic ID"
        default:
            biometricName = "Face ID"
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if appLockEnabled {
                if gracePeriod == .immediately {
                    isLocked = true
                } else if backgroundedAt == nil {
                    backgroundedAt = Date()
                }
            }
        case .active:
            if appLockEnabled {
                if let since = backgroundedAt {
                    if Date().timeIntervalSince(since) >= TimeInterval(gracePeriod.rawValue) {
                        isLocked = true
                    }
                    backgroundedAt = nil
                }
                if isLocked {
                    Task { await unlock() }
                }
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    @discardableResult
    func unlock() async -> Bool {
        guard isLocked, !isAuthenticating else { return !isLocked }
        isAuthenticating = true
        defer { isAuthenticating = false }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // Device has neither biometrics nor passcode set; unlock safely rather than bricking UI.
            isLocked = false
            return true
        }

        let reason = AppLocalization.text(LocalizedStringResource("Unlock Poki to access your conversations and linked accounts."))
        let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        if passed {
            isLocked = false
            backgroundedAt = nil
        }
        return passed
    }

    func toggleAppLock(_ wantOn: Bool) async {
        guard wantOn != appLockEnabled else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return
        }
        let reason = AppLocalization.text(
            wantOn
                ? LocalizedStringResource("Confirm with Face ID or Passcode to enable App Lock.")
                : LocalizedStringResource("Confirm with Face ID or Passcode to turn off App Lock.")
        )
        let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        guard passed else { return }
        appLockEnabled = wantOn
    }

    /// Copies sensitive codes or links to the iPhone clipboard locally only (never synced over Universal
    /// Clipboard) and sets an automatic 90-second expiration timestamp.
    nonisolated static func copySensitive(_ value: String, expirySeconds: TimeInterval = sensitiveClipboardExpirySeconds) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expiry = Date().addingTimeInterval(max(15, expirySeconds))
        Task { @MainActor in
            UIPasteboard.general.setItems(
                [["public.utf8-plain-text": trimmed]],
                options: [
                    .localOnly: true,
                    .expirationDate: expiry,
                ]
            )
        }
    }

    /// Scrubs API keys, OAuth bearer/refresh tokens, authorization codes, and JWTs before log persistence.
    nonisolated static func redactSecrets(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw
        let patterns: [(String, String)] = [
            (#"(?i)(Bearer\s+)[A-Za-z0-9._~+/=-]{12,}"#, "$1[redacted]"),
            (#"\bsk-ant-[A-Za-z0-9_-]{10,}\b"#, "[redacted-claude-token]"),
            (#"\bsk-(?:proj-|or-v1-|live-)?[A-Za-z0-9_-]{16,}\b"#, "[redacted-key]"),
            (#"\bAIza[0-9A-Za-z_-]{20,}\b"#, "[redacted-google-key]"),
            (#"\bya29\.[0-9A-Za-z._-]{16,}\b"#, "[redacted-google-oauth]"),
            (#"\b1//[0-9A-Za-z._-]{16,}\b"#, "[redacted-refresh-token]"),
            (#"\b(?:ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{16,}\b"#, "[redacted-github-token]"),
            (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#, "[redacted-jwt]"),
            (#"(?i)((?:access_token|refresh_token|id_token|client_secret|api_key|passcode|password|code)\s*[=:]\s*"?)[^"&,\s\r\n]{6,}"#, "$1[redacted]"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
            }
        }
        return text
    }
}

/// Overlay modifier attached to Poki's root window: enforces biometric App Lock and frosted App Switcher privacy curtain.
struct AppSecurityOverlay: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    private var shield = AppSecurityShield.shared

    private var showsCurtain: Bool {
        shield.isLocked || (shield.privacyCurtainEnabled && scenePhase != .active)
    }

    func body(content: Content) -> some View {
        content
            .blur(radius: showsCurtain ? 18 : 0)
            .overlay {
                if showsCurtain {
                    ZStack {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .ignoresSafeArea()

                        if shield.isLocked {
                            VStack(spacing: 20) {
                                ZStack {
                                    Circle()
                                        .fill(Tint.blueSoft)
                                        .frame(width: 76, height: 76)
                                    Image(systemName: shield.biometricName == "Touch ID" ? "touchid" : "faceid")
                                        .font(.system(size: 34, weight: .semibold))
                                        .foregroundStyle(Tint.blueText)
                                }

                                VStack(spacing: 6) {
                                    Text("Poki is Locked")
                                        .font(Prominent.font(.title3, .bold))
                                        .foregroundStyle(Color(.label))
                                    Text("Authenticate to open your chats and linked AI accounts.")
                                        .font(.allo(.subheadline))
                                        .foregroundStyle(Color(.secondaryLabel))
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 32)
                                }

                                Button {
                                    Task { await shield.unlock() }
                                } label: {
                                    Label("Unlock Poki", systemImage: "lock.open.fill")
                                        .font(.allo(.body, .semibold))
                                        .padding(.horizontal, 24)
                                        .padding(.vertical, 12)
                                }
                                .glassButton(prominent: true)
                                .disabled(shield.isAuthenticating)
                                .accessibilityIdentifier("security.unlockButton")
                            }
                            .padding(28)
                        } else {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 40, weight: .semibold))
                                .foregroundStyle(Tint.blueText.opacity(0.85))
                        }
                    }
                    .transition(.opacity.animation(.easeOut(duration: 0.16)))
                }
            }
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                shield.handleScenePhase(newPhase)
            }
    }
}

/// Settings › App Security & Privacy
struct AppSecuritySettingsView: View {
    @Bindable private var shield = AppSecurityShield.shared

    var body: some View {
        Form {
            Section {
                Toggle(
                    isOn: Binding(
                        get: { shield.appLockEnabled },
                        set: { wantOn in Task { await shield.toggleAppLock(wantOn) } }
                    )
                ) {
                    Label("Require Face ID / Passcode", systemImage: "faceid")
                }
                .accessibilityIdentifier("security.appLockToggle")

                if shield.appLockEnabled {
                    Picker("Lock After", selection: $shield.gracePeriod) {
                        ForEach(AppSecurityShield.GracePeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .accessibilityIdentifier("security.gracePicker")
                }
            } header: {
                Group {
                    Text("App Lock")
                }
                .settingsHeader()
            } footer: {
                Group {
                    Text("Protects Poki’s conversations, automation controls, and linked Gemini, ChatGPT, and Claude accounts with this iPhone’s biometric authentication.")
                }
                .settingsFooter()
            }

            Section {
                Toggle(isOn: $shield.privacyCurtainEnabled) {
                    Label("Hide Screen in App Switcher", systemImage: "eye.slash.fill")
                }
                .accessibilityIdentifier("security.privacyCurtainToggle")
            } header: {
                Group {
                    Text("Privacy Shield")
                }
                .settingsHeader()
            } footer: {
                Group {
                    Text("Blurs Poki’s window whenever you switch apps, and automatically expires copied sign-in codes from the local clipboard after 90 seconds.")
                }
                .settingsFooter()
            }

            Section {
                LabeledContent("Account Storage", value: AppLocalization.text("Hardware Keychain (Device Only)"))
                LabeledContent("Log Scrubbing", value: AppLocalization.text("Active (Tokens & Keys Redacted)"))
                LabeledContent("Browser Guard", value: AppLocalization.text("Local Network & Scheme Isolation"))
            } header: {
                Group {
                    Text("Active Protections")
                }
                .settingsHeader()
            }
        }
        .settingsPage()
        .navigationTitle(AppLocalization.text("Security & Privacy"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
