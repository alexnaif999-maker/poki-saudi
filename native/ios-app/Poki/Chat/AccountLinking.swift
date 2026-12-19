import Foundation
import PiSwiftAI
import SafariServices
import SwiftUI
import UIKit

// MARK: - Direct UIKit OAuth Browser Presenter (Instant Auto-Dismiss on Callback)

@MainActor
final class OAuthWebPresenter: NSObject, SFSafariViewControllerDelegate {
    static let shared = OAuthWebPresenter()

    private weak var activeSafari: SFSafariViewController?
    private var onUserClosed: (() -> Void)?

    static func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { a, b in
                (a.activationState == .foregroundActive ? 0 : 1) < (b.activationState == .foregroundActive ? 0 : 1)
            }
        for scene in scenes {
            if let key = scene.windows.first(where: \.isKeyWindow) { return key }
            if let visible = scene.windows.first(where: { !$0.isHidden && $0.rootViewController != nil }) { return visible }
        }
        return scenes.flatMap(\.windows).first
    }

    static func topViewController() -> UIViewController? {
        guard var top = activeWindow()?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    func present(_ url: URL, onUserClosed: @escaping () -> Void = {}) {
        self.onUserClosed = onUserClosed
        if let existing = activeSafari, !existing.isBeingDismissed {
            existing.dismiss(animated: false) { [weak self] in
                self?.activeSafari = nil
                self?.presentNow(url)
            }
            return
        }
        presentNow(url)
    }

    private func presentNow(_ url: URL) {
        guard let presenter = Self.topViewController() else {
            UIApplication.shared.open(url)
            return
        }
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        config.barCollapsingEnabled = false
        let controller = SFSafariViewController(url: url, configuration: config)
        controller.dismissButtonStyle = .done
        controller.preferredControlTintColor = UIColor.label
        controller.modalPresentationStyle = .pageSheet
        controller.delegate = self
        activeSafari = controller
        presenter.present(controller, animated: true)
    }

    func dismissIfNeeded() {
        onUserClosed = nil
        if let controller = activeSafari {
            activeSafari = nil
            if !controller.isBeingDismissed {
                controller.dismiss(animated: true)
            }
        }
        // Also walk the active window hierarchy in case SwiftUI re-hosted or wrapped SFSafariViewController.
        var cursor = Self.activeWindow()?.rootViewController
        while let presented = cursor?.presentedViewController {
            if presented is SFSafariViewController, !presented.isBeingDismissed {
                presented.dismiss(animated: true)
                break
            }
            cursor = presented
        }
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        Task { @MainActor in
            self.activeSafari = nil
            let callback = self.onUserClosed
            self.onUserClosed = nil
            callback?()
        }
    }
}

// MARK: - Gemini / Claude Personal Subscription via Antigravity Unified Gateway (No API Key)

enum GeminiOAuthBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity = "google-antigravity"
    case geminiCli = "google-gemini-cli"

    var id: String { rawValue }

    var oauthProvider: OAuthProvider {
        switch self {
        case .antigravity: .googleAntigravity
        case .geminiCli: .googleGeminiCli
        }
    }

    var callbackPort: String {
        switch self {
        case .antigravity: "51121"
        case .geminiCli: "8085"
        }
    }

    var callbackPlaceholder: String {
        switch self {
        case .antigravity: "http://localhost:51121/oauth-callback?code=…"
        case .geminiCli: "http://localhost:8085/oauth2callback?code=…"
        }
    }
}

enum GeminiAccount {
    static let keychainAccount = "oauth-account.gemini"
    static let primaryAntigravityEndpoint = "https://cloudcode-pa.googleapis.com"
    static let sandboxAntigravityEndpoint = "https://daily-cloudcode-pa.sandbox.googleapis.com"
    static let autopushAntigravityEndpoint = "https://autopush-cloudcode-pa.sandbox.googleapis.com"
    static let fallbackAntigravityEndpoint = "https://cloudcode-pa.googleapis.com"
    static let antigravityEndpoints: [String] = [
        "https://cloudcode-pa.googleapis.com",
        "https://daily-cloudcode-pa.sandbox.googleapis.com",
        "https://autopush-cloudcode-pa.sandbox.googleapis.com",
    ]
    static let defaultFallbackProjectID = "rising-fact-p41fc"
    private static let antigravityUserAgent = "antigravity/1.21.9 darwin/arm64"
    private static let geminiCliUserAgent = "google-cloud-sdk vscode_cloudshelleditor/0.1"
    private static let backendEnvKey = "poki_gemini_oauth_backend"
    private static let discoveredModelsKey = "antigravity.discoveredModels.v3"
    private static let baseURLDefaultsKey = "antigravity.resolvedBaseURL.v3"
    private static let preferOAuthDefaultsKey = "gemini.preferOAuth.v1"
    @MainActor private static var renewal: (service: String, stored: String, task: Task<OAuthCredentials?, Never>)?

    static func prefersOAuth(storage: PokiStorage = .live) -> Bool {
        if let explicit = storage.defaults.object(forKey: preferOAuthDefaultsKey) as? Bool {
            return explicit
        }
        return isSignedIn(storage: storage)
    }

    static func setPreferOAuth(_ prefer: Bool, storage: PokiStorage = .live) {
        storage.defaults.set(prefer, forKey: preferOAuthDefaultsKey)
    }

    struct DiscoveredModelRecord: Codable, Sendable, Equatable {
        var id: String
        var name: String
        var isExhausted: Bool
    }

    struct SignInRequired: LocalizedError {
        var errorDescription: String? { GeminiAccount.signInAgain }
    }

    static var signInAgain: String {
        AppLocalization.text(LocalizedStringResource("Sign in to your Gemini account again. Open Settings, then Models."))
    }

    static func decode(_ stored: String) -> OAuthCredentials? {
        guard var creds = try? JSONDecoder().decode(OAuthCredentials.self, from: Data(stored.utf8)),
              !creds.access.isEmpty,
              !creds.refresh.isEmpty else {
            return nil
        }
        if creds.projectId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            creds.projectId = defaultFallbackProjectID
        }
        return creds
    }

    static func backend(for credentials: OAuthCredentials?) -> GeminiOAuthBackend {
        if let raw = credentials?.env?[backendEnvKey], let parsed = GeminiOAuthBackend(rawValue: raw) {
            return parsed
        }
        return .antigravity
    }

    static func oauthProviderID(storage: PokiStorage = .live) -> String {
        backend(for: credentials(storage: storage)).rawValue
    }

    static func resolvedBaseURL(storage: PokiStorage = .live) -> String {
        let activeBackend = backend(for: credentials(storage: storage))
        guard activeBackend == .antigravity else { return fallbackAntigravityEndpoint }
        if let saved = storage.defaults.string(forKey: baseURLDefaultsKey),
           saved.hasPrefix("https://"),
           saved != "https://daily-cloudcode-pa.googleapis.com" {
            return saved
        }
        return primaryAntigravityEndpoint
    }

    static func setResolvedBaseURL(_ url: String, storage: PokiStorage = .live) {
        guard url.hasPrefix("https://"), url != "https://daily-cloudcode-pa.googleapis.com" else { return }
        storage.defaults.set(url, forKey: baseURLDefaultsKey)
    }

    static func modelSupportsThinking(_ id: String) -> Bool {
        let lower = id.lowercased()
        if lower.contains("thinking") { return true }
        if lower.hasPrefix("claude-") || lower.contains("/claude-") { return false }
        if lower.hasPrefix("gpt-oss") || lower.contains("gpt-oss") { return false }
        if lower.contains("gemini-2.5") || lower.contains("gemini-3") {
            return true
        }
        return false
    }

    static func thinkingLevelMap(for id: String) -> ThinkingLevelMap? {
        let lower = id.lowercased()
        guard lower.contains("gemini-3") else { return nil }
        if lower.contains("pro") {
            return [
                .off: nil,
                .minimal: nil,
                .low: "low",
                .medium: "medium",
                .high: "high",
                .xhigh: nil,
                .max: nil,
            ]
        }
        return [
            .off: nil,
            .minimal: "minimal",
            .low: "low",
            .medium: "medium",
            .high: "high",
            .xhigh: nil,
            .max: nil,
        ]
    }

    static func modelMaxTokens(_ id: String) -> Int {
        let lower = id.lowercased()
        if lower.contains("claude-") { return 64_000 }
        if lower.contains("gpt-oss") { return 32_768 }
        return 65_536
    }

    static func discoveredModels(storage: PokiStorage = .live) -> [ChatModelChoice] {
        guard let data = storage.defaults.data(forKey: discoveredModelsKey),
              let records = try? JSONDecoder().decode([DiscoveredModelRecord].self, from: data),
              !records.isEmpty else {
            return []
        }
        return records.map { record in
            let label = record.isExhausted ? "\(record.name) (مكتمل الحصة مؤقتاً)" : record.name
            return ChatModelChoice(id: record.id, name: label, shortName: record.name)
        }
    }

    static func preferredActiveModelID(from records: [DiscoveredModelRecord]) -> String? {
        let active = records.filter { !$0.isExhausted }
        let pool = active.isEmpty ? records : active
        let priority = [
            "gemini-2.5-flash",
            "gemini-3-flash",
            "gemini-2.5-pro",
            "claude-sonnet-4-6",
            "gemini-3.1-pro",
            "claude-opus-4-6-thinking",
            "gpt-oss-120b-medium"
        ]
        for target in priority {
            if let exact = pool.first(where: { $0.id.lowercased() == target }) { return exact.id }
            if let prefix = pool.first(where: { $0.id.lowercased().hasPrefix(target) }) { return prefix.id }
        }
        return pool.first?.id
    }

    private static func isUsableSubscriptionModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        if lower.isEmpty { return false }
        let blockedPrefixes = ["tab_", "chat_20", "chat_23", "text-embedding", "embedding"]
        if blockedPrefixes.contains(where: lower.hasPrefix) { return false }
        let blockedParts = ["embed", "imagen", "veo", "tts", "whisper", "transcribe", "moderation", "aqa", "-image", "image-"]
        if blockedParts.contains(where: lower.contains) { return false }
        return lower.hasPrefix("gemini") || lower.hasPrefix("claude") || lower.hasPrefix("gpt")
    }

    private static func prettySubscriptionModelName(id: String, rawDisplayName: String?) -> String {
        if let raw = rawDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        let lower = id.lowercased()
        switch lower {
        case "claude-sonnet-4-6": return "Claude Sonnet 4.6"
        case "claude-opus-4-6-thinking": return "Claude Opus 4.6 Thinking"
        case "gemini-3-flash", "gemini-3-flash-preview": return "Gemini 3 Flash"
        case "gemini-3.1-pro", "gemini-3.1-pro-preview": return "Gemini 3.1 Pro"
        case "gemini-2.5-flash": return "Gemini 2.5 Flash"
        case "gemini-2.5-pro": return "Gemini 2.5 Pro"
        case "gpt-oss-120b-medium": return "GPT-OSS 120B"
        default: return id
        }
    }

    private static func sortRank(_ record: DiscoveredModelRecord) -> (Int, Int, String) {
        let exhaustedPenalty = record.isExhausted ? 1 : 0
        let lower = record.id.lowercased()
        let rank: Int
        if lower.contains("gemini-2.5-flash") { rank = 0 }
        else if lower.contains("gemini-3-flash") { rank = 1 }
        else if lower.contains("gemini-2.5-pro") { rank = 2 }
        else if lower.contains("claude-sonnet-4-6") || lower.contains("claude-sonnet") { rank = 3 }
        else if lower.contains("gemini-3.1-pro") || lower.contains("gemini-3-pro") { rank = 4 }
        else if lower.contains("claude-opus") { rank = 5 }
        else if lower.contains("gpt-oss") { rank = 6 }
        else { rank = 7 }
        return (exhaustedPenalty, rank, lower)
    }

    private static func extractProjectID(from json: [String: Any]) -> String? {
        if let str = json["cloudaicompanionProject"] as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let dict = json["cloudaicompanionProject"] as? [String: Any],
           let id = dict["id"] as? String {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let response = json["response"] as? [String: Any] {
            return extractProjectID(from: response)
        }
        return nil
    }

    /// Verifies or provisions the user's Cloud Code Assist / Antigravity project on real production endpoints
    /// (never `.sandbox.googleapis.com`) and fetches the live subscription model catalog.
    static func provisionAndDiscover(
        _ initial: OAuthCredentials,
        backend: GeminiOAuthBackend = .antigravity,
        storage: PokiStorage = .live
    ) async -> (credentials: OAuthCredentials, records: [DiscoveredModelRecord], baseURL: String) {
        var updated = initial
        let endpoints = backend == .antigravity
            ? antigravityEndpoints
            : [fallbackAntigravityEndpoint]
        let ua = backend == .antigravity ? antigravityUserAgent : geminiCliUserAgent
        let ideType = backend == .antigravity ? "ANTIGRAVITY" : "IDE_UNSPECIFIED"
        let metadata: [String: Any] = [
            "ideType": ideType,
            "platform": "PLATFORM_UNSPECIFIED",
            "pluginType": "GEMINI"
        ]

        var workingBaseURL = endpoints[0]
        var resolvedProject = updated.projectId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if resolvedProject == defaultFallbackProjectID { resolvedProject = "" }

        // Step 1: Verify / onboard cloudaicompanionProject via loadCodeAssist -> onboardUser
        for endpoint in endpoints {
            guard let loadURL = URL(string: "\(endpoint)/v1internal:loadCodeAssist") else { continue }
            var req = URLRequest(url: loadURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("Bearer \(updated.access)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            if backend == .geminiCli {
                req.setValue("gl-node/22.17.0", forHTTPHeaderField: "X-Goog-Api-Client")
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["metadata": metadata])

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            workingBaseURL = endpoint
            if let project = extractProjectID(from: json) {
                resolvedProject = project
                break
            }
            // Need onboarding
            var tierId = "free-tier"
            if let tiers = json["allowedTiers"] as? [[String: Any]] {
                if let def = tiers.first(where: { ($0["isDefault"] as? Bool) == true }),
                   let id = def["id"] as? String, !id.isEmpty {
                    tierId = id
                } else if let firstId = tiers.first?["id"] as? String, !firstId.isEmpty {
                    tierId = firstId
                }
            }
            if let onboardURL = URL(string: "\(endpoint)/v1internal:onboardUser") {
                for _ in 0..<4 {
                    var oReq = URLRequest(url: onboardURL)
                    oReq.httpMethod = "POST"
                    oReq.timeoutInterval = 12
                    oReq.setValue("Bearer \(updated.access)", forHTTPHeaderField: "Authorization")
                    oReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    oReq.setValue(ua, forHTTPHeaderField: "User-Agent")
                    oReq.httpBody = try? JSONSerialization.data(withJSONObject: [
                        "tierId": tierId,
                        "metadata": metadata
                    ])
                    if let (oData, oResp) = try? await URLSession.shared.data(for: oReq),
                       let oHttp = oResp as? HTTPURLResponse,
                       (200..<300).contains(oHttp.statusCode),
                       let oJson = (try? JSONSerialization.jsonObject(with: oData)) as? [String: Any] {
                        if let project = extractProjectID(from: oJson) {
                            resolvedProject = project
                            break
                        }
                        if (oJson["done"] as? Bool) == true { break }
                    }
                    try? await Task.sleep(for: .milliseconds(900))
                }
            }
            if !resolvedProject.isEmpty { break }
        }

        if resolvedProject.isEmpty {
            resolvedProject = updated.projectId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? updated.projectId!
                : defaultFallbackProjectID
        }
        updated.projectId = resolvedProject

        // Step 2: Fetch live subscription models via POST /v1internal:fetchAvailableModels
        var discovered: [DiscoveredModelRecord] = []
        let candidateEndpoints = [workingBaseURL] + endpoints.filter { $0 != workingBaseURL }
        for endpoint in candidateEndpoints {
            guard let modelsURL = URL(string: "\(endpoint)/v1internal:fetchAvailableModels") else { continue }
            var req = URLRequest(url: modelsURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("Bearer \(updated.access)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            let bodyObj: [String: Any] = resolvedProject.isEmpty ? [:] : ["project": resolvedProject]
            req.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let modelsMap = json["models"] as? [String: Any],
                  !modelsMap.isEmpty else {
                continue
            }
            workingBaseURL = endpoint
            var parsed: [DiscoveredModelRecord] = []
            for (modelID, rawInfo) in modelsMap where isUsableSubscriptionModel(modelID) {
                let info = rawInfo as? [String: Any]
                let quota = info?["quotaInfo"] as? [String: Any]
                let explicitExhausted = (quota?["isExhausted"] as? Bool) == true
                let zeroRemaining: Bool = {
                    if let rem = quota?["remainingFraction"] as? Double { return rem <= 0.0001 }
                    return false
                }()
                let exhausted = explicitExhausted || zeroRemaining
                let display = prettySubscriptionModelName(id: modelID, rawDisplayName: info?["displayName"] as? String)
                parsed.append(DiscoveredModelRecord(id: modelID, name: display, isExhausted: exhausted))
            }
            if !parsed.isEmpty {
                discovered = parsed.sorted { sortRank($0) < sortRank($1) }
                break
            }
        }

        setResolvedBaseURL(workingBaseURL, storage: storage)
        if !discovered.isEmpty, let encoded = try? JSONEncoder().encode(discovered) {
            storage.defaults.set(encoded, forKey: discoveredModelsKey)
            let ids = discovered.map(\.id)
            storage.defaults.set(ids, forKey: "models.listed.gemini")
            storage.defaults.set(Date().timeIntervalSince1970, forKey: "models.listedAt.gemini")
            // Enable all discovered subscription models so they appear in the model switcher immediately
            storage.defaults.set(ids, forKey: "models.enabled.gemini")
            storage.defaults.set(ids, forKey: "models.introduced.gemini")
        }
        return (updated, discovered, workingBaseURL)
    }

    @MainActor
    static func refreshAvailableModels(storage: PokiStorage = .live) async throws -> Int {
        guard let stored = readStored(service: storage.keychainService),
              var current = decode(stored) else {
            throw SignInRequired()
        }
        let activeBackend = backend(for: current)
        if oauthCredentialNeedsRefresh(current) {
            let pid = current.projectId ?? defaultFallbackProjectID
            let refreshed = switch activeBackend {
            case .antigravity: try? await refreshAntigravityToken(current.refresh, projectId: pid)
            case .geminiCli: try? await refreshGoogleGeminiCliToken(current.refresh, projectId: pid)
            }
            if var fresh = refreshed {
                if fresh.email == nil { fresh.email = current.email }
                if fresh.env == nil { fresh.env = current.env }
                current = fresh
            }
        }
        let outcome = await provisionAndDiscover(current, backend: activeBackend, storage: storage)
        try? save(outcome.credentials, backend: activeBackend, service: storage.keychainService)
        ModelKeys.saved += 1
        return outcome.records.count
    }

    static func readStored(service: String = ModelKeys.defaultService) -> String? {
        guard let data = try? Keychain.read(keychainAccount, service: service),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    static func credentials(service: String = ModelKeys.defaultService) -> OAuthCredentials? {
        readStored(service: service).flatMap(decode)
    }

    static func credentials(storage: PokiStorage) -> OAuthCredentials? {
        credentials(service: storage.keychainService)
    }

    static var signedIn: Bool { isSignedIn() }

    static func isSignedIn(storage: PokiStorage) -> Bool {
        isSignedIn(service: storage.keychainService)
    }

    static func isSignedIn(service: String = ModelKeys.defaultService) -> Bool {
        credentials(service: service) != nil
    }

    static func linkedEmail(service: String = ModelKeys.defaultService) -> String? {
        credentials(service: service)?.email
    }

    static func save(
        _ credentials: OAuthCredentials,
        backend: GeminiOAuthBackend = .antigravity,
        service: String = ModelKeys.defaultService
    ) throws {
        var tagged = credentials
        if tagged.projectId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            tagged.projectId = defaultFallbackProjectID
        }
        var env = tagged.env ?? [:]
        env[backendEnvKey] = backend.rawValue
        tagged.env = env
        let data = try JSONEncoder().encode(tagged)
        try Keychain.write(data, account: keychainAccount, service: service)
        ModelKeys.saved += 1
    }

    static func signOut(service: String = ModelKeys.defaultService, storage: PokiStorage = .live) throws {
        try Keychain.remove(keychainAccount, service: service)
        storage.defaults.removeObject(forKey: discoveredModelsKey)
        storage.defaults.removeObject(forKey: baseURLDefaultsKey)
        storage.defaults.set(false, forKey: preferOAuthDefaultsKey)
        ModelKeys.saved += 1
    }

    @MainActor
    static func apiCredential(service: String = ModelKeys.defaultService) async -> String? {
        guard let stored = readStored(service: service),
              var current = decode(stored) else {
            return nil
        }
        let projectId = (current.projectId?.isEmpty == false) ? current.projectId! : defaultFallbackProjectID
        current.projectId = projectId
        let activeBackend = backend(for: current)
        if !oauthCredentialNeedsRefresh(current) {
            return try? oauthApiKey(provider: activeBackend.oauthProvider, credentials: current)
        }

        let task: Task<OAuthCredentials?, Never>
        if let renewal, renewal.service == service, renewal.stored == stored {
            task = renewal.task
        } else {
            let previousEmail = current.email
            let previousEnv = current.env
            task = Task {
                defer {
                    if renewal?.service == service && renewal?.stored == stored {
                        renewal = nil
                    }
                }
                let refreshedResult: OAuthCredentials?
                switch activeBackend {
                case .antigravity:
                    refreshedResult = try? await refreshAntigravityToken(current.refresh, projectId: projectId)
                case .geminiCli:
                    refreshedResult = try? await refreshGoogleGeminiCliToken(current.refresh, projectId: projectId)
                }
                guard var fresh = refreshedResult,
                      readStored(service: service) == stored else {
                    return nil
                }
                if fresh.email == nil { fresh.email = previousEmail }
                if fresh.env == nil { fresh.env = previousEnv }
                if fresh.projectId?.isEmpty != false { fresh.projectId = projectId }
                do {
                    try save(fresh, backend: activeBackend, service: service)
                    return fresh
                } catch {
                    return nil
                }
            }
            renewal = (service, stored, task)
        }

        guard let refreshed = await task.value else { return nil }
        return try? oauthApiKey(provider: activeBackend.oauthProvider, credentials: refreshed)
    }

    @MainActor
    static func forceRefreshAndProvision(
        service: String = ModelKeys.defaultService,
        storage: PokiStorage = .live
    ) async -> String? {
        guard let stored = readStored(service: service),
              var current = decode(stored) else {
            return nil
        }
        let activeBackend = backend(for: current)
        let initialPid = (current.projectId?.isEmpty == false) ? current.projectId! : defaultFallbackProjectID
        let refreshedResult: OAuthCredentials?
        switch activeBackend {
        case .antigravity:
            refreshedResult = try? await refreshAntigravityToken(current.refresh, projectId: initialPid)
        case .geminiCli:
            refreshedResult = try? await refreshGoogleGeminiCliToken(current.refresh, projectId: initialPid)
        }
        if var fresh = refreshedResult {
            if fresh.email == nil { fresh.email = current.email }
            if fresh.env == nil { fresh.env = current.env }
            if fresh.projectId?.isEmpty != false { fresh.projectId = current.projectId }
            current = fresh
        }
        let outcome = await provisionAndDiscover(current, backend: activeBackend, storage: storage)
        try? save(outcome.credentials, backend: activeBackend, service: service)
        return try? oauthApiKey(provider: activeBackend.oauthProvider, credentials: outcome.credentials)
    }
}

// MARK: - GitHub Copilot Personal Subscription Account (Device Flow OAuth — No API Key)

enum CopilotAccount {
    static let keychainAccount = "oauth-account.copilot"
    private static let discoveredModelsKey = "copilot.discoveredModels.v1"
    @MainActor private static var renewal: (service: String, stored: String, task: Task<OAuthCredentials?, Never>)?

    static var signInAgain: String {
        AppLocalization.text(LocalizedStringResource("Sign in to your GitHub Copilot account again. Open Settings, then Models."))
    }

    static func decode(_ stored: String) -> OAuthCredentials? {
        guard let creds = try? JSONDecoder().decode(OAuthCredentials.self, from: Data(stored.utf8)),
              !creds.access.isEmpty,
              !creds.refresh.isEmpty else {
            return nil
        }
        return creds
    }

    static func readStored(service: String = ModelKeys.defaultService) -> String? {
        guard let data = try? Keychain.read(keychainAccount, service: service),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    static func credentials(service: String = ModelKeys.defaultService) -> OAuthCredentials? {
        readStored(service: service).flatMap(decode)
    }

    static func credentials(storage: PokiStorage) -> OAuthCredentials? {
        credentials(service: storage.keychainService)
    }

    static var signedIn: Bool { isSignedIn() }

    static func isSignedIn(storage: PokiStorage) -> Bool {
        isSignedIn(service: storage.keychainService)
    }

    static func isSignedIn(service: String = ModelKeys.defaultService) -> Bool {
        credentials(service: service) != nil
    }

    static func baseURL(storage: PokiStorage = .live) -> String {
        let creds = credentials(storage: storage)
        return getGitHubCopilotBaseUrl(token: creds?.access, enterpriseDomain: creds?.enterpriseUrl)
    }

    static func discoveredModels(storage: PokiStorage = .live) -> [ChatModelChoice] {
        let ids = storage.defaults.stringArray(forKey: discoveredModelsKey)
            ?? credentials(storage: storage)?.availableModelIds
            ?? []
        guard !ids.isEmpty else { return [] }
        return ids.map { id in
            let knownName = getModel(provider: "github-copilot", modelId: id)?.name ?? id
            return ChatModelChoice(id: id, name: knownName)
        }
    }

    static func storeDiscoveredModels(_ ids: [String], storage: PokiStorage = .live) {
        let filtered = ids.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !filtered.isEmpty else { return }
        storage.defaults.set(filtered, forKey: discoveredModelsKey)
        storage.defaults.set(filtered, forKey: "models.listed.copilot")
        storage.defaults.set(Date().timeIntervalSince1970, forKey: "models.listedAt.copilot")
        storage.defaults.set(filtered, forKey: "models.enabled.copilot")
        storage.defaults.set(filtered, forKey: "models.introduced.copilot")
    }

    static func save(_ credentials: OAuthCredentials, service: String = ModelKeys.defaultService, storage: PokiStorage = .live) throws {
        let data = try JSONEncoder().encode(credentials)
        try Keychain.write(data, account: keychainAccount, service: service)
        if let models = credentials.availableModelIds, !models.isEmpty {
            storeDiscoveredModels(models, storage: storage)
        }
        ModelKeys.saved += 1
    }

    static func signOut(service: String = ModelKeys.defaultService, storage: PokiStorage = .live) throws {
        try Keychain.remove(keychainAccount, service: service)
        storage.defaults.removeObject(forKey: discoveredModelsKey)
        ModelKeys.saved += 1
    }

    @MainActor
    static func refreshModels(storage: PokiStorage = .live) async throws -> Int {
        guard let token = await accessToken(service: storage.keychainService), !token.isEmpty else {
            throw GeminiAccount.SignInRequired()
        }
        let creds = credentials(storage: storage)
        if let ids = creds?.availableModelIds, !ids.isEmpty {
            storeDiscoveredModels(ids, storage: storage)
            ModelKeys.saved += 1
            return ids.count
        }
        return CopilotAccount.discoveredModels(storage: storage).count
    }

    @MainActor
    static func accessToken(service: String = ModelKeys.defaultService) async -> String? {
        guard let stored = readStored(service: service),
              let current = decode(stored) else {
            return nil
        }
        if !oauthCredentialNeedsRefresh(current) {
            return current.access
        }

        let task: Task<OAuthCredentials?, Never>
        if let renewal, renewal.service == service, renewal.stored == stored {
            task = renewal.task
        } else {
            let enterprise = current.enterpriseUrl
            let previousModels = current.availableModelIds
            task = Task {
                defer {
                    if renewal?.service == service && renewal?.stored == stored {
                        renewal = nil
                    }
                }
                guard var fresh = try? await refreshGitHubCopilotToken(current.refresh, enterpriseDomain: enterprise),
                      readStored(service: service) == stored else {
                    return nil
                }
                if fresh.availableModelIds == nil { fresh.availableModelIds = previousModels }
                do {
                    try save(fresh, service: service)
                    return fresh
                } catch {
                    return nil
                }
            }
            renewal = (service, stored, task)
        }
        return await task.value?.access
    }
}

// MARK: - Claude Personal Account (Anthropic OAuth — No API Key)

enum ClaudeAccount {
    static let keychainAccount = "oauth-account.claude"
    @MainActor private static var renewal: (service: String, stored: String, task: Task<OAuthCredentials?, Never>)?

    struct SignInRequired: LocalizedError {
        var errorDescription: String? { ClaudeAccount.signInAgain }
    }

    static var signInAgain: String {
        AppLocalization.text(LocalizedStringResource("Sign in to your Claude account again. Open Settings, then Models."))
    }

    static func decode(_ stored: String) -> OAuthCredentials? {
        guard let creds = try? JSONDecoder().decode(OAuthCredentials.self, from: Data(stored.utf8)),
              !creds.access.isEmpty,
              !creds.refresh.isEmpty else {
            return nil
        }
        return creds
    }

    static func readStored(service: String = ModelKeys.defaultService) -> String? {
        guard let data = try? Keychain.read(keychainAccount, service: service),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    static func credentials(service: String = ModelKeys.defaultService) -> OAuthCredentials? {
        readStored(service: service).flatMap(decode)
    }

    static func credentials(storage: PokiStorage) -> OAuthCredentials? {
        credentials(service: storage.keychainService)
    }

    static var signedIn: Bool { isSignedIn() }

    static func isSignedIn(storage: PokiStorage) -> Bool {
        isSignedIn(service: storage.keychainService)
    }

    static func isSignedIn(service: String = ModelKeys.defaultService) -> Bool {
        credentials(service: service) != nil
    }

    static func save(_ credentials: OAuthCredentials, service: String = ModelKeys.defaultService) throws {
        let data = try JSONEncoder().encode(credentials)
        try Keychain.write(data, account: keychainAccount, service: service)
        ModelKeys.saved += 1
    }

    static func signOut(service: String = ModelKeys.defaultService) throws {
        try Keychain.remove(keychainAccount, service: service)
        ModelKeys.saved += 1
    }

    @MainActor
    static func accessToken(service: String = ModelKeys.defaultService) async -> String? {
        guard let stored = readStored(service: service),
              let current = decode(stored) else {
            return nil
        }
        if !oauthCredentialNeedsRefresh(current) {
            return current.access
        }

        let task: Task<OAuthCredentials?, Never>
        if let renewal, renewal.service == service, renewal.stored == stored {
            task = renewal.task
        } else {
            let previousEmail = current.email
            task = Task {
                defer {
                    if renewal?.service == service && renewal?.stored == stored {
                        renewal = nil
                    }
                }
                guard var fresh = try? await refreshAnthropicToken(current.refresh),
                      readStored(service: service) == stored else {
                    return nil
                }
                if fresh.email == nil { fresh.email = previousEmail }
                do {
                    try save(fresh, service: service)
                    return fresh
                } catch {
                    return nil
                }
            }
            renewal = (service, stored, task)
        }

        return await task.value?.access
    }
}

// MARK: - Interactive OAuth Bridge

@MainActor
final class InteractiveOAuthBridge {
    private var continuation: CheckedContinuation<String, Error>?

    var isWaiting: Bool { continuation != nil }

    func waitForInput() async throws -> String {
        cancel()
        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
        }
    }

    func submit(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: trimmed)
    }

    func cancel() {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(throwing: CancellationError())
    }
}

// MARK: - Gemini / Claude Sign-In Screen via Antigravity OAuth

struct GeminiSignInView: View {
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false
    var onSignedIn: () -> Void = {}

    @State private var selectedBackend: GeminiOAuthBackend = .antigravity
    @State private var working = false
    @State private var progressMessage: String?
    @State private var authURL: URL?
    @State private var needsManualCode = false
    @State private var manualInput = ""
    @State private var problem: String?
    @State private var showingFallbackKey = false
    @State private var bridge = InteractiveOAuthBridge()
    @State private var cancelToken: CancellationToken?

    var body: some View {
        if embedded {
            formBody
        } else {
            NavigationStack {
                formBody
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { cancelAndDismiss() }
                        }
                    }
            }
        }
    }

    private var formBody: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ProviderTile(provider: .gemini, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Link Gemini & Claude via Antigravity")
                            .font(Prominent.font(.headline, .bold))
                        if let email = GeminiAccount.linkedEmail(), !email.isEmpty {
                            Label(email, systemImage: "checkmark.seal.fill")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(Tint.green)
                        } else if GeminiAccount.signedIn {
                            Label("Linked via Antigravity", systemImage: "checkmark.seal.fill")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(Tint.green)
                        } else {
                            Text("Sign in directly with your Google Antigravity subscription to unlock Gemini 3 Flash, Claude Sonnet 4.6, Claude Opus 4.6, and Gemini 2.5 Pro without an API key.")
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    startSignIn(backend: .antigravity)
                } label: {
                    HStack {
                        Label("Continue with Antigravity (Google)", systemImage: "sparkles")
                            .font(.allo(.body, .semibold))
                        Spacer()
                        if working && selectedBackend == .antigravity { ProgressView() }
                    }
                }
                .disabled(working)
                .accessibilityIdentifier("gemini.sign-in.antigravity")

                if GeminiAccount.signedIn && !working {
                    Button {
                        refreshSubscriptionModelsNow()
                    } label: {
                        Label("تحديث نماذج الاشتراك الآن", systemImage: "arrow.clockwise")
                    }
                }

                if let authURL, working {
                    Button {
                        OAuthWebPresenter.shared.present(authURL) {
                            autoCheckPasteboardForCallback(expectedHostPort: selectedBackend.callbackPort)
                        }
                    } label: {
                        Label("Reopen Google Sign-In Page", systemImage: "safari")
                    }
                    Link(destination: authURL) {
                        Label("Open in External Browser", systemImage: "arrow.up.right.square")
                    }
                }
            } footer: {
                Group {
                    if let progressMessage, working {
                        Text(verbatim: progressMessage)
                    } else {
                        Text("Antigravity links your Google subscription automatically, closes the browser as soon as you approve, and loads your real subscription models.")
                    }
                }
                .settingsFooter()
            }

            if needsManualCode {
                Section {
                    TextField(selectedBackend.callbackPlaceholder, text: $manualInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())

                    HStack {
                        Button("Paste from Clipboard") {
                            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !text.isEmpty {
                                manualInput = text
                                bridge.submit(text)
                            }
                        }
                        Spacer()
                        Button("Complete Link") {
                            bridge.submit(manualInput)
                        }
                        .fontWeight(.semibold)
                        .disabled(manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Finish from Another Browser (Optional)")
                        .settingsHeader()
                }
            }

            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(.systemRed))
                        .font(.allo(.footnote))
                }
            }

            Section {
                DisclosureGroup("Other Options (Gemini CLI / API Key)") {
                    Button {
                        startSignIn(backend: .geminiCli)
                    } label: {
                        HStack {
                            Label("Sign In via Google Gemini CLI", systemImage: "terminal")
                            Spacer()
                            if working && selectedBackend == .geminiCli { ProgressView() }
                        }
                    }
                    .disabled(working)

                    Button("Enter Gemini API Key Manually") {
                        showingFallbackKey = true
                    }
                    .disabled(working)
                }
            }

            if GeminiAccount.signedIn {
                Section {
                    Button("Unlink Gemini Account", role: .destructive) {
                        unlinkAccount()
                    }
                    .disabled(working)
                }
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: "Gemini · Antigravity"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingFallbackKey) {
            KeyEntry(provider: .gemini).outsideStartFlow()
        }
        .onDisappear {
            if working {
                cancelToken?.cancel()
                bridge.cancel()
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
            }
        }
    }

    private func refreshSubscriptionModelsNow() {
        guard !working else { return }
        working = true
        problem = nil
        progressMessage = "جاري جلب نماذج اشتراك Antigravity…"
        Task {
            defer { working = false }
            do {
                _ = try await GeminiAccount.refreshAvailableModels(storage: .live)
                GeminiAccount.setPreferOAuth(true)
                let choices = ModelCatalog.available(.gemini)
                if let first = choices.first {
                    ModelKeys.choose(.gemini, model: first.id, in: .live)
                }
                onSignedIn()
            } catch {
                problem = AppSecurityShield.redactSecrets(error.localizedDescription)
            }
        }
    }

    private func autoCheckPasteboardForCallback(expectedHostPort: String) {
        guard working,
              let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              clip.contains("code="),
              clip.contains(expectedHostPort) || clip.contains("oauth-callback") || clip.hasPrefix("4/") else { return }
        manualInput = clip
        bridge.submit(clip)
    }

    private func startSignIn(backend: GeminiOAuthBackend) {
        guard !working else { return }
        selectedBackend = backend
        problem = nil
        needsManualCode = false
        manualInput = ""
        authURL = nil
        working = true
        progressMessage = "جاري فتح تسجيل دخول Antigravity…"
        let token = CancellationToken()
        cancelToken = token
        let bridge = self.bridge
        let port = backend.callbackPort

        Task {
            defer {
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
                cancelToken = nil
            }
            do {
                let callbacks = OAuthLoginCallbacks(
                    onAuth: { info in
                        if let url = URL(string: info.url) {
                            self.authURL = url
                            OAuthWebPresenter.shared.present(url) {
                                self.autoCheckPasteboardForCallback(expectedHostPort: port)
                            }
                        }
                    },
                    onPrompt: { _ in
                        self.needsManualCode = true
                        return try await bridge.waitForInput()
                    },
                    onProgress: { status in
                        // The moment the localhost OAuth callback lands, dismiss SFSafariViewController immediately!
                        if self.authURL != nil {
                            OAuthWebPresenter.shared.dismissIfNeeded()
                        }
                        self.progressMessage = status
                    },
                    onManualCodeInput: {
                        self.needsManualCode = true
                        return try await bridge.waitForInput()
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let rawCredentials: OAuthCredentials
                switch backend {
                case .antigravity:
                    rawCredentials = try await loginAntigravity(callbacks)
                case .geminiCli:
                    rawCredentials = try await loginGoogleGeminiCli(callbacks)
                }
                OAuthWebPresenter.shared.dismissIfNeeded()
                self.progressMessage = "جاري تفعيل اشتراكك وجلب النماذج المتاحة…"
                // Remove any stale manual API key so OAuth takes immediate priority
                GeminiAccount.setPreferOAuth(true)
                let provisioned = await GeminiAccount.provisionAndDiscover(rawCredentials, backend: backend, storage: .live)
                try GeminiAccount.save(provisioned.credentials, backend: backend)
                if !manualInput.isEmpty {
                    UIPasteboard.general.string = ""
                    manualInput = ""
                }
                let bestModel = GeminiAccount.preferredActiveModelID(from: provisioned.records)
                    ?? ModelCatalog.available(.gemini).first?.id
                    ?? "gemini-3-flash"
                ModelCatalog.set(bestModel, on: true, for: .gemini)
                ModelKeys.choose(.gemini, model: bestModel, in: .live)
                ModelCatalog.clearFailures(.gemini)
                onSignedIn()
                dismiss()
            } catch is CancellationError {
                return
            } catch OAuthError.cancelled {
                return
            } catch {
                problem = AppSecurityShield.redactSecrets(error.localizedDescription)
            }
        }
    }

    private func cancelAndDismiss() {
        cancelToken?.cancel()
        bridge.cancel()
        OAuthWebPresenter.shared.dismissIfNeeded()
        working = false
        dismiss()
    }

    private func unlinkAccount() {
        do {
            try GeminiAccount.signOut()
            dismiss()
        } catch {
            problem = AppLocalization.text("Could not unlink the Gemini account. Try again.")
        }
    }
}

// MARK: - GitHub Copilot Subscription Sign-In Screen (Device Code + Auto-Dismiss Browser)

struct CopilotSignInView: View {
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false
    var onSignedIn: () -> Void = {}

    @State private var working = false
    @State private var userCode: String?
    @State private var verificationURL: URL?
    @State private var progressMessage: String?
    @State private var problem: String?
    @State private var enterpriseDomain = ""
    @State private var cancelToken: CancellationToken?

    var body: some View {
        if embedded {
            formBody
        } else {
            NavigationStack {
                formBody
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { cancelAndDismiss() }
                        }
                    }
            }
        }
    }

    private var formBody: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ProviderTile(provider: .copilot, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "ربط اشتراك GitHub Copilot")
                            .font(Prominent.font(.headline, .bold))
                        if CopilotAccount.signedIn {
                            Label("مرتبط باشتراك GitHub Copilot", systemImage: "checkmark.seal.fill")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(Tint.green)
                        } else {
                            Text(verbatim: "سجّل دخولك بحساب GitHub لاستخدام نماذج اشتراك Copilot مباشرة (Claude Sonnet 4.6 و Gemini 3.8 Flash و GPT-5.3 Codex) بدون مفتاح API.")
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    startSignIn()
                } label: {
                    HStack {
                        Label("تسجيل الدخول عبر GitHub Copilot", systemImage: "person.badge.key.fill")
                            .font(.allo(.body, .semibold))
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working)
                .accessibilityIdentifier("copilot.sign-in.device")

                if let userCode, working {
                    VStack(alignment: .center, spacing: 8) {
                        Text(verbatim: "تم نسخ رمز التفعيل تلقائياً — الصقه في صفحة GitHub:")
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                        Text(verbatim: userCode)
                            .font(.system(.title2, design: .monospaced).weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = userCode
                            } label: {
                                Label("نسخ الرمز", systemImage: "doc.on.doc")
                            }
                            if let verificationURL {
                                Button {
                                    UIPasteboard.general.string = userCode
                                    OAuthWebPresenter.shared.present(verificationURL)
                                } label: {
                                    Label("فتح صفحة التفعيل", systemImage: "safari")
                                }
                            }
                        }
                        .font(.allo(.footnote, .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
            } footer: {
                Group {
                    if let progressMessage, working {
                        Text(verbatim: progressMessage)
                    } else {
                        Text(verbatim: "ينسخ بوكي رمز التفعيل تلقائياً ويفتح صفحة GitHub، وبمجرد الموافقة يُغلق المتصفح ويفعّل جميع نماذج اشتراكك تلقائياً.")
                    }
                }
                .settingsFooter()
            }

            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(.systemRed))
                        .font(.allo(.footnote))
                }
            }

            Section {
                DisclosureGroup("GitHub Enterprise (اختياري للشركات)") {
                    TextField("company.ghe.com", text: $enterpriseDomain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .disabled(working)
            }

            if CopilotAccount.signedIn {
                Section {
                    Button("إلغاء ربط GitHub Copilot", role: .destructive) {
                        try? CopilotAccount.signOut()
                        dismiss()
                    }
                    .disabled(working)
                }
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: "GitHub Copilot"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if working {
                cancelToken?.cancel()
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
            }
        }
    }

    private func startSignIn() {
        guard !working else { return }
        problem = nil
        userCode = nil
        verificationURL = nil
        working = true
        progressMessage = "جاري تجهيز رمز ربط GitHub Copilot…"
        let token = CancellationToken()
        cancelToken = token
        let domainInput = enterpriseDomain.trimmingCharacters(in: .whitespacesAndNewlines)

        Task {
            defer {
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
                cancelToken = nil
            }
            do {
                let callbacks = OAuthLoginCallbacks(
                    onAuth: { info in
                        if let url = URL(string: info.url) {
                            self.verificationURL = url
                            OAuthWebPresenter.shared.present(url)
                        }
                    },
                    onPrompt: { prompt in
                        if prompt.allowEmpty { return domainInput }
                        return domainInput
                    },
                    onDeviceCode: { device in
                        self.userCode = device.userCode
                        UIPasteboard.general.string = device.userCode
                        self.progressMessage = "الصق الرمز \(device.userCode) في صفحة GitHub وأكّد الدخول…"
                        if let url = URL(string: device.verificationUri) {
                            self.verificationURL = url
                            OAuthWebPresenter.shared.present(url)
                        }
                    },
                    onProgress: { status in
                        // Dismiss SFSafariViewController immediately once GitHub device polling succeeds!
                        OAuthWebPresenter.shared.dismissIfNeeded()
                        self.progressMessage = status
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let credentials = try await loginGitHubCopilot(callbacks)
                OAuthWebPresenter.shared.dismissIfNeeded()
                ModelKeys.remove(.copilot)
                try CopilotAccount.save(credentials)
                let choices = ModelCatalog.available(.copilot)
                let preferred = choices.first(where: { $0.id == "claude-sonnet-4.6" })?.id
                    ?? choices.first(where: { $0.id == "gemini-3.8-flash" })?.id
                    ?? choices.first?.id
                    ?? "claude-sonnet-4.6"
                ModelCatalog.set(preferred, on: true, for: .copilot)
                ModelKeys.choose(.copilot, model: preferred, in: .live)
                ModelCatalog.clearFailures(.copilot)
                onSignedIn()
                dismiss()
            } catch is CancellationError {
                return
            } catch OAuthError.cancelled {
                return
            } catch {
                problem = AppSecurityShield.redactSecrets(error.localizedDescription)
            }
        }
    }

    private func cancelAndDismiss() {
        cancelToken?.cancel()
        OAuthWebPresenter.shared.dismissIfNeeded()
        working = false
        dismiss()
    }
}

// MARK: - Claude Sign-In Screen (Automatic Local Callback + Instant Browser Auto-Dismiss)

struct ClaudeSignInView: View {
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false
    var onSignedIn: () -> Void = {}

    enum FlowMode: String, CaseIterable, Identifiable {
        case automaticBrowser
        case copyCode
        var id: String { rawValue }
    }

    @State private var mode: FlowMode = .automaticBrowser
    @State private var working = false
    @State private var progressMessage: String?
    @State private var authURL: URL?
    @State private var codeInput = ""
    @State private var problem: String?
    @State private var showingFallbackKey = false
    @State private var bridge = InteractiveOAuthBridge()
    @State private var cancelToken: CancellationToken?

    var body: some View {
        if embedded {
            formBody
        } else {
            NavigationStack {
                formBody
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { cancelAndDismiss() }
                        }
                    }
            }
        }
    }

    private var formBody: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ProviderTile(provider: .anthropic, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Link Your Claude Account")
                            .font(Prominent.font(.headline, .bold))
                        if ClaudeAccount.signedIn {
                            Label("Connected to Claude Personal Account", systemImage: "checkmark.seal.fill")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(Tint.green)
                        } else {
                            Text("Sign in with your claude.ai subscription (Pro, Max, or Team) — no API key needed.")
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    startSignIn(flow: .automaticBrowser)
                } label: {
                    HStack {
                        Label("Automatic Local Callback Sign-In", systemImage: "bolt.horizontal.circle.fill")
                            .font(.allo(.body, .semibold))
                        Spacer()
                        if working && mode == .automaticBrowser { ProgressView() }
                    }
                }
                .disabled(working)
                .accessibilityIdentifier("claude.sign-in.loopback")

                Button {
                    startSignIn(flow: .copyCode)
                } label: {
                    HStack {
                        Label("Continue with Claude Account", systemImage: "sparkles")
                        Spacer()
                        if working && mode == .copyCode { ProgressView() }
                    }
                }
                .disabled(working)
                .accessibilityIdentifier("claude.sign-in.account")

                if let authURL, working {
                    Button {
                        OAuthWebPresenter.shared.present(authURL) {
                            autoDetectCopiedClaudeCode()
                        }
                    } label: {
                        Label("Reopen Claude Sign-In Page", systemImage: "safari")
                    }
                }
            } footer: {
                Group {
                    if let progressMessage, working {
                        Text(verbatim: progressMessage)
                    } else {
                        Text("Sign in on claude.ai and Poki links your account automatically, or use the verification code method if you sign in from another browser.")
                    }
                }
                .settingsFooter()
            }

            if working && mode == .copyCode {
                Section {
                    TextField("code#state", text: $codeInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                        .accessibilityIdentifier("claude.sign-in.codeField")

                    HStack {
                        Button("Paste Code & Link") {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !clip.isEmpty {
                                codeInput = clip
                                bridge.submit(clip)
                            }
                        }
                        .fontWeight(.semibold)

                        Spacer()

                        Button("Confirm") {
                            bridge.submit(codeInput)
                        }
                        .disabled(codeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Verification Code")
                        .settingsHeader()
                }
            }

            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(.systemRed))
                        .font(.allo(.footnote))
                }
            }

            Section {
                DisclosureGroup("Developer Option: Use API Key Instead") {
                    Button("Enter Anthropic API Key Manually") {
                        showingFallbackKey = true
                    }
                }
                .disabled(working)
            }

            if ClaudeAccount.signedIn {
                Section {
                    Button("Unlink Claude Account", role: .destructive) {
                        unlinkAccount()
                    }
                    .disabled(working)
                }
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: "Claude"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingFallbackKey) {
            KeyEntry(provider: .anthropic).outsideStartFlow()
        }
        .onDisappear {
            if working {
                cancelToken?.cancel()
                bridge.cancel()
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
            }
        }
    }

    private func autoDetectCopiedClaudeCode() {
        guard working,
              let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clip.isEmpty else { return }
        if clip.contains("#") || clip.contains("code=") {
            codeInput = clip
            bridge.submit(clip)
        }
    }

    private func startSignIn(flow: FlowMode) {
        guard !working else { return }
        mode = flow
        problem = nil
        codeInput = ""
        authURL = nil
        working = true
        progressMessage = AppLocalization.text("Opening Claude sign-in…")
        let token = CancellationToken()
        cancelToken = token
        let bridge = self.bridge

        Task {
            defer {
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
                cancelToken = nil
            }
            do {
                let callbacks = OAuthLoginCallbacks(
                    onAuth: { info in
                        if let url = URL(string: info.url) {
                            self.authURL = url
                            OAuthWebPresenter.shared.present(url) {
                                self.autoDetectCopiedClaudeCode()
                            }
                        }
                    },
                    onPrompt: { _ in
                        try await bridge.waitForInput()
                    },
                    onProgress: { status in
                        if self.authURL != nil {
                            OAuthWebPresenter.shared.dismissIfNeeded()
                        }
                        self.progressMessage = status
                    },
                    onManualCodeInput: {
                        try await bridge.waitForInput()
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let credentials: OAuthCredentials
                switch flow {
                case .automaticBrowser:
                    credentials = try await loginAnthropic(callbacks)
                case .copyCode:
                    credentials = try await loginAnthropicCopyCode(callbacks)
                }
                OAuthWebPresenter.shared.dismissIfNeeded()
                ModelKeys.remove(.anthropic)
                try ClaudeAccount.save(credentials)
                if !codeInput.isEmpty {
                    UIPasteboard.general.string = ""
                    codeInput = ""
                }
                let modelID = ModelCatalog.available(.anthropic).first?.id ?? "claude-sonnet-4-6"
                ModelCatalog.set(modelID, on: true, for: .anthropic)
                ModelKeys.choose(.anthropic, model: modelID, in: .live)
                ModelCatalog.clearFailures(.anthropic)
                onSignedIn()
                dismiss()
            } catch is CancellationError {
                return
            } catch OAuthError.cancelled {
                return
            } catch {
                problem = AppSecurityShield.redactSecrets(error.localizedDescription)
            }
        }
    }

    private func cancelAndDismiss() {
        cancelToken?.cancel()
        bridge.cancel()
        OAuthWebPresenter.shared.dismissIfNeeded()
        working = false
        dismiss()
    }

    private func unlinkAccount() {
        do {
            try ClaudeAccount.signOut()
            dismiss()
        } catch {
            problem = AppLocalization.text("Could not unlink the Claude account. Try again.")
        }
    }
}

// MARK: - OpenRouter 1-Tap Personal Account OAuth PKCE Linking

struct OpenRouterSignInView: View {
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false
    var onSignedIn: () -> Void = {}

    @State private var working = false
    @State private var progressMessage: String?
    @State private var authURL: URL?
    @State private var problem: String?
    @State private var showingFallbackKey = false
    @State private var cancelToken: CancellationToken?

    var body: some View {
        if embedded {
            formBody
        } else {
            NavigationStack {
                formBody
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { cancelAndDismiss() }
                        }
                    }
            }
        }
    }

    private var formBody: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ProviderTile(provider: .openrouter, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Link Your OpenRouter Account")
                            .font(Prominent.font(.headline, .bold))
                        if ModelKeys.hasKey(.openrouter) {
                            Label("Linked with OpenRouter Account", systemImage: "checkmark.seal.fill")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(Tint.green)
                        } else {
                            Text("Sign in directly with OpenRouter in one tap — access Gemini, GPT, Claude, and DeepSeek together.")
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
                .padding(.vertical, 4)

                Button {
                    startSignIn()
                } label: {
                    HStack {
                        Label("Continue with OpenRouter", systemImage: "link.badge.plus")
                            .font(.allo(.body, .semibold))
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working)
                .accessibilityIdentifier("openrouter.sign-in.oauth")

                if let authURL, working {
                    Button {
                        OAuthWebPresenter.shared.present(authURL)
                    } label: {
                        Label("Reopen Sign-In Page", systemImage: "safari")
                    }
                }
            } footer: {
                Group {
                    if let progressMessage, working {
                        Text(verbatim: progressMessage)
                    } else {
                        Text("OpenRouter links automatically via OAuth PKCE and stores your session securely in this iPhone’s Keychain.")
                    }
                }
                .settingsFooter()
            }

            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(.systemRed))
                        .font(.allo(.footnote))
                }
            }

            Section {
                DisclosureGroup("Developer Option: Use API Key Instead") {
                    Button("Enter Key Manually") {
                        showingFallbackKey = true
                    }
                }
                .disabled(working)
            }

            if ModelKeys.hasKey(.openrouter) {
                Section {
                    Button("Unlink Account", role: .destructive) {
                        ModelKeys.remove(.openrouter)
                        dismiss()
                    }
                    .disabled(working)
                }
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: "OpenRouter"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingFallbackKey) {
            KeyEntry(provider: .openrouter).outsideStartFlow()
        }
        .onDisappear {
            if working {
                cancelToken?.cancel()
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
            }
        }
    }

    private func startSignIn() {
        guard !working else { return }
        problem = nil
        authURL = nil
        working = true
        progressMessage = AppLocalization.text("Opening OpenRouter sign-in…")
        let token = CancellationToken()
        cancelToken = token

        Task {
            defer {
                OAuthWebPresenter.shared.dismissIfNeeded()
                working = false
                cancelToken = nil
            }
            do {
                let callbacks = OAuthLoginCallbacks(
                    onAuth: { info in
                        if let url = URL(string: info.url) {
                            self.authURL = url
                            OAuthWebPresenter.shared.present(url)
                        }
                    },
                    onPrompt: { _ in
                        throw OAuthError.cancelled
                    },
                    onProgress: { status in
                        if self.authURL != nil {
                            OAuthWebPresenter.shared.dismissIfNeeded()
                        }
                        self.progressMessage = status
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let credentials = try await loginOpenRouter(callbacks)
                OAuthWebPresenter.shared.dismissIfNeeded()
                try ModelKeys.save(credentials.access, for: .openrouter)
                _ = try? await ModelCatalog.refresh(.openrouter)
                let firstModel = ModelCatalog.available(.openrouter).first?.id ?? "google/gemini-2.5-flash"
                ModelCatalog.set(firstModel, on: true, for: .openrouter)
                ModelKeys.choose(.openrouter, model: firstModel, in: .live)
                ModelCatalog.clearFailures(.openrouter)
                onSignedIn()
                dismiss()
            } catch is CancellationError {
                return
            } catch OAuthError.cancelled {
                return
            } catch {
                problem = AppSecurityShield.redactSecrets(error.localizedDescription)
            }
        }
    }

    private func cancelAndDismiss() {
        cancelToken?.cancel()
        OAuthWebPresenter.shared.dismissIfNeeded()
        working = false
        dismiss()
    }
}

// MARK: - Unified Direct Personal Subscriptions Hub Card

struct PersonalAccountsHubSection: View {
    var version: Int
    @State private var deepLinkedProvider: ModelProvider?

    private struct DirectProviderItem: Identifiable {
        let provider: ModelProvider
        let title: String
        let subtitle: String
        let isConnected: Bool
        var id: String { provider.rawValue }
    }

    private var items: [DirectProviderItem] {
        _ = version
        let geminiEmail = GeminiAccount.linkedEmail()
        return [
            DirectProviderItem(
                provider: .gemini,
                title: "Antigravity (Gemini + Claude)",
                subtitle: GeminiAccount.signedIn
                    ? (geminiEmail ?? AppLocalization.text("Linked via Antigravity"))
                    : "اربط اشتراك Antigravity مباشرة بدون API",
                isConnected: GeminiAccount.signedIn
            ),
            DirectProviderItem(
                provider: .copilot,
                title: "GitHub Copilot",
                subtitle: CopilotAccount.signedIn
                    ? "مرتبط باشتراك GitHub Copilot"
                    : "اربط اشتراك GitHub Copilot مباشرة بدون API",
                isConnected: CopilotAccount.signedIn
            ),
            DirectProviderItem(
                provider: .chatgpt,
                title: "ChatGPT",
                subtitle: ChatGPTAccount.signedIn
                    ? AppLocalization.text("Linked with ChatGPT Account")
                    : AppLocalization.text("Link with your ChatGPT account (No API)"),
                isConnected: ChatGPTAccount.signedIn
            ),
            DirectProviderItem(
                provider: .anthropic,
                title: "Claude",
                subtitle: ClaudeAccount.signedIn
                    ? AppLocalization.text("Linked with Claude Account")
                    : AppLocalization.text("Link with your Claude account (No API)"),
                isConnected: ClaudeAccount.signedIn
            ),
            DirectProviderItem(
                provider: .openrouter,
                title: "OpenRouter",
                subtitle: ModelKeys.hasKey(.openrouter)
                    ? AppLocalization.text("Linked with OpenRouter Account")
                    : AppLocalization.text("One-tap link for all models"),
                isConnected: ModelKeys.hasKey(.openrouter)
            ),
        ]
    }

    @ViewBuilder
    private func destinationView(for provider: ModelProvider) -> some View {
        switch provider {
        case .gemini:
            GeminiSignInView(embedded: true)
        case .copilot:
            CopilotSignInView(embedded: true)
        case .chatgpt:
            ChatGPTSignIn(embedded: true)
        case .anthropic:
            ClaudeSignInView(embedded: true)
        case .openrouter:
            OpenRouterSignInView(embedded: true)
        default:
            KeyEntry(provider: provider)
        }
    }

    var body: some View {
        Section {
            ForEach(items) { item in
                NavigationLink {
                    destinationView(for: item.provider)
                } label: {
                    HStack(spacing: 12) {
                        ProviderTile(provider: item.provider, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: item.title)
                                    .font(.allo(.body, .semibold))
                                    .foregroundStyle(Color(.label))
                                if ModelKeys.selectedProvider == item.provider && item.isConnected {
                                    Text("Active")
                                        .font(.allo(.caption2, .bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Tint.blueSoft, in: .capsule)
                                        .foregroundStyle(Tint.blueText)
                                }
                            }
                            Text(verbatim: item.subtitle)
                                .font(.allo(.footnote))
                                .foregroundStyle(item.isConnected ? Tint.greenInk : Color(.secondaryLabel))
                                .lineLimit(1)
                        }
                        Spacer()
                        if item.isConnected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Tint.green)
                        } else {
                            Text("Link")
                                .font(.allo(.subheadline, .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Tint.blueSoft, in: .capsule)
                                .foregroundStyle(Tint.blueText)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("directAccount.\(item.provider.rawValue)")
                .sheet(item: item.provider == .gemini ? $deepLinkedProvider : .constant(nil)) { provider in
                    switch provider {
                    case .gemini: GeminiSignInView().outsideStartFlow()
                    case .copilot: CopilotSignInView().outsideStartFlow()
                    case .chatgpt: ChatGPTSignIn().outsideStartFlow()
                    case .anthropic: ClaudeSignInView().outsideStartFlow()
                    case .openrouter: OpenRouterSignInView().outsideStartFlow()
                    default: KeyEntry(provider: provider).outsideStartFlow()
                    }
                }
            }
        } header: {
            Group {
                Text("Link Your Personal Account (No API Key)").textCase(nil)
            }
            .settingsHeader()
        } footer: {
            Group {
                Text("Sign in directly with your Antigravity, GitHub Copilot, ChatGPT, Claude, or OpenRouter subscription. Credentials stay encrypted on this iPhone and refresh automatically.")
            }
            .settingsFooter()
        }
        .onAppear { consumePendingDeepLink() }
        .onChange(of: DirectAccountLinkRouter.shared.pendingConnect) { _, _ in consumePendingDeepLink() }
    }

    private func consumePendingDeepLink() {
        guard let target = DirectAccountLinkRouter.shared.consume() else { return }
        deepLinkedProvider = target
    }
}

// MARK: - Deep-Link Router for Direct Account Linking (poki://models?connect=antigravity|copilot|chatgpt|claude|openrouter)

@Observable
@MainActor
final class DirectAccountLinkRouter {
    static let shared = DirectAccountLinkRouter()
    var pendingConnect: ModelProvider?

    func request(_ raw: String?) {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return }
        switch key {
        case "gemini", "google", "antigravity", "google-antigravity": pendingConnect = .gemini
        case "copilot", "github", "github-copilot": pendingConnect = .copilot
        case "chatgpt", "openai": pendingConnect = .chatgpt
        case "claude", "anthropic": pendingConnect = .anthropic
        case "openrouter": pendingConnect = .openrouter
        default: break
        }
    }

    func consume() -> ModelProvider? {
        defer { pendingConnect = nil }
        return pendingConnect
    }
}
