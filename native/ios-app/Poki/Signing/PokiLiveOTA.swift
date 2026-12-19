import Darwin
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - Dual-Layer Live Online Hot-Update (No IPA) & Automatic GitHub OTA Upgrader

struct PokiRemoteConfigPayload: Codable, Equatable, Sendable {
    struct Announcement: Codable, Equatable, Sendable {
        var enabled: Bool = false
        var title: String = ""
        var body: String = ""
        var url: String?
    }

    struct SpeedOverride: Codable, Equatable, Sendable {
        var turbo: Bool?
        var instant: Bool?
        var quickRead: Bool?
    }

    struct RemoteModel: Codable, Equatable, Hashable, Sendable {
        var id: String
        var name: String
    }

    struct RemoteShortcut: Codable, Equatable, Hashable, Sendable {
        var app: String
        var text: String
        var prompt: String
    }

    var schemaVersion: Int = 1
    var configVersion: String = "1"
    var announcement: Announcement?
    var speed: SpeedOverride?
    var strings: [String: String]?
    var models: [String: [RemoteModel]]?
    var shortcuts: [RemoteShortcut]?
}

struct PokiGitHubOTARelease: Equatable, Sendable {
    let tag: String
    let version: String
    let build: String
    let publishedAt: String
    let notes: String
    let htmlURL: URL?
    let signedIPAURL: URL?
    let unsignedIPAURL: URL?
    let manifestPlistURL: URL?
    let altStoreSourceURL: URL?

    var bestIPAURL: URL? { signedIPAURL ?? unsignedIPAURL }

    var itmsInstallURL: URL? {
        guard let manifestPlistURL else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        guard let encoded = manifestPlistURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }

    var sideStoreInstallURL: URL? {
        guard let ipa = unsignedIPAURL ?? signedIPAURL,
              let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "sidestore://install?url=\(encoded)")
    }

    var altStoreInstallURL: URL? {
        guard let ipa = unsignedIPAURL ?? signedIPAURL,
              let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "altstore://install?url=\(encoded)")
    }

    var featherInstallURL: URL? {
        guard let ipa = signedIPAURL ?? unsignedIPAURL,
              let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "feather://install?url=\(encoded)")
    }

    var trollStoreInstallURL: URL? {
        guard let ipa = unsignedIPAURL ?? signedIPAURL,
              let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "apple-magnifier://install?url=\(encoded)")
    }

    var liveContainerInstallURL: URL? {
        guard let ipa = unsignedIPAURL ?? signedIPAURL,
              let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "livecontainer://install?url=\(encoded)")
    }
}

/// Thread-safe lock-protected snapshot of live remote overrides so `AppLocalization`, `ModelKeys`,
/// `SpeedOptions`, and `HomeIdea` can read live updates from any thread with zero blocking.
enum PokiLiveOverrideCache {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var active = true
    private nonisolated(unsafe) static var payload = PokiRemoteConfigPayload()

    static func apply(_ next: PokiRemoteConfigPayload, isEnabled: Bool) {
        lock.lock()
        active = isEnabled
        payload = next
        lock.unlock()
    }

    static func setEnabled(_ isEnabled: Bool) {
        lock.lock()
        active = isEnabled
        lock.unlock()
    }

    static func stringOverride(for defaultString: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard active, let map = payload.strings, !map.isEmpty else { return nil }
        return map[defaultString]
    }

    static func remoteModels(for providerRaw: String) -> [PokiRemoteConfigPayload.RemoteModel] {
        lock.lock()
        defer { lock.unlock() }
        guard active, let list = payload.models?[providerRaw] else { return [] }
        return list.filter { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func remoteShortcuts() -> [PokiRemoteConfigPayload.RemoteShortcut] {
        lock.lock()
        defer { lock.unlock() }
        guard active, let list = payload.shortcuts else { return [] }
        return list.filter {
            !$0.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func speedOverride() -> PokiRemoteConfigPayload.SpeedOverride? {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return nil }
        return payload.speed
    }
}

private final class PokiHTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, PokiLiveOTA.isSafeHTTPSURL(url) else {
            completionHandler(nil)
            return
        }
        var clean = request
        clean.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(clean)
    }
}

@Observable
@MainActor
final class PokiLiveOTA {
    static let shared = PokiLiveOTA()

    nonisolated static let enabledKey = "ota.liveEnabled"
    nonisolated static let repoKey = "ota.githubRepo"
    nonisolated static let branchKey = "ota.githubBranch"
    nonisolated static let customConfigURLKey = "ota.customConfigURL"
    nonisolated static let dismissedAnnouncementKey = "ota.dismissedAnnouncementVersion"
    nonisolated private static let etagKey = "ota.cachedETag"
    nonisolated private static let maxConfigBytes = 512 * 1024
    nonisolated private static let autoRefreshCooldown: TimeInterval = 300

    private(set) var config: PokiRemoteConfigPayload = .init()
    private(set) var latestRelease: PokiGitHubOTARelease?
    private(set) var syncingConfig = false
    private(set) var checkingRelease = false
    private(set) var downloadingIPA = false
    private(set) var downloadProgress: Double = 0
    private(set) var downloadedBytes: Int64 = 0
    private(set) var totalDownloadBytes: Int64 = 0
    private(set) var downloadedIPAURL: URL?
    var showingDownloadedIPASheet = false
    private(set) var lastSyncedAt: Date?
    private(set) var lastStatusMessage: String?
    private(set) var lastError: String?
    var configRevision: Int = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let redirectDelegate = PokiHTTPSOnlyRedirectDelegate()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = Self.isLiveEnabled(in: defaults)
        if let cached = Self.loadCachedPayload() {
            self.config = cached
            PokiLiveOverrideCache.apply(cached, isEnabled: enabled)
        } else {
            PokiLiveOverrideCache.setEnabled(enabled)
        }
        Self.exportRepoToNativeEnvironment(repo: effectiveRepo)
    }

    /// Synchronous launch hook called in `PokiApp.init()` before `AppModel` / `SelfSigner` starts.
    nonisolated static func bootstrapAtLaunch(defaults: UserDefaults = .standard) {
        let enabled = isLiveEnabled(in: defaults)
        if let cached = loadCachedPayload() {
            PokiLiveOverrideCache.apply(cached, isEnabled: enabled)
        } else {
            PokiLiveOverrideCache.setEnabled(enabled)
        }
        let repo = resolvedRepo(in: defaults)
        exportRepoToNativeEnvironment(repo: repo)
    }

    nonisolated static func isLiveEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    nonisolated static func bundledRepo() -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "POKI_OTA_REPO") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.contains("$(") { return "" }
        return sanitizeRepoSlug(raw) ?? ""
    }

    nonisolated static func bundledBranch() -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "POKI_OTA_BRANCH") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.contains("$(") { return "main" }
        return sanitizeBranch(raw)
    }

    nonisolated static func resolvedRepo(in defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: repoKey),
           let clean = sanitizeRepoSlug(saved) {
            return clean
        }
        return bundledRepo()
    }

    nonisolated static func resolvedBranch(in defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: branchKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return sanitizeBranch(saved)
        }
        return bundledBranch()
    }

    nonisolated static func sanitizeRepoSlug(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("https://github.com/") {
            text = String(text.dropFirst("https://github.com/".count))
        } else if text.hasPrefix("github.com/") {
            text = String(text.dropFirst("github.com/".count))
        }
        if text.hasSuffix(".git") {
            text = String(text.dropLast(4))
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        for part in parts {
            guard !part.isEmpty,
                  part != "." && part != "..",
                  part.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                return nil
            }
        }
        return "\(parts[0])/\(parts[1])"
    }

    nonisolated static func sanitizeBranch(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._/"))
        guard !trimmed.isEmpty,
              !trimmed.contains(".."),
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return "main"
        }
        return trimmed
    }

    nonisolated static func isSafeHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host != "localhost",
              !host.hasSuffix(".local"),
              !host.hasPrefix("127."),
              !host.hasPrefix("10."),
              !host.hasPrefix("192.168.") else {
            return false
        }
        return true
    }

    nonisolated private static func exportRepoToNativeEnvironment(repo: String) {
        if let clean = sanitizeRepoSlug(repo) {
            setenv("POKI_RELEASE_REPO", clean, 1)
        }
    }

    var isEnabled: Bool {
        get { Self.isLiveEnabled(in: defaults) }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            PokiLiveOverrideCache.setEnabled(newValue)
            configRevision += 1
        }
    }

    var effectiveRepo: String { Self.resolvedRepo(in: defaults) }
    var effectiveBranch: String { Self.resolvedBranch(in: defaults) }

    var customConfigURLString: String {
        defaults.string(forKey: Self.customConfigURLKey) ?? ""
    }

    func updateRepository(repo: String, branch: String, customURL: String) {
        let trimmedRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRepo.isEmpty {
            defaults.removeObject(forKey: Self.repoKey)
        } else if let clean = Self.sanitizeRepoSlug(trimmedRepo) {
            defaults.set(clean, forKey: Self.repoKey)
        }
        let cleanBranch = Self.sanitizeBranch(branch)
        defaults.set(cleanBranch, forKey: Self.branchKey)

        let trimmedURL = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.isEmpty {
            defaults.removeObject(forKey: Self.customConfigURLKey)
        } else if let parsed = URL(string: trimmedURL), Self.isSafeHTTPSURL(parsed) {
            defaults.set(parsed.absoluteString, forKey: Self.customConfigURLKey)
        }

        defaults.removeObject(forKey: Self.etagKey)
        Self.exportRepoToNativeEnvironment(repo: effectiveRepo)
        lastError = nil
    }

    var resolvedConfigURL: URL? {
        let custom = customConfigURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty, let url = URL(string: custom), Self.isSafeHTTPSURL(url) {
            return url
        }
        let repo = effectiveRepo
        guard !repo.isEmpty else { return nil }
        let branch = effectiveBranch
        let urlString = "https://raw.githubusercontent.com/\(repo)/\(branch)/ota-config.json"
        guard let url = URL(string: urlString), Self.isSafeHTTPSURL(url) else { return nil }
        return url
    }

    var permanentAltStoreRepoURL: URL? {
        if let fromRelease = latestRelease?.altStoreSourceURL {
            return fromRelease
        }
        let repo = effectiveRepo
        guard !repo.isEmpty else { return nil }
        return URL(string: "https://github.com/\(repo)/releases/download/ota-latest/altstore-source.json")
    }

    var activeAnnouncement: PokiRemoteConfigPayload.Announcement? {
        guard isEnabled,
              let ann = config.announcement,
              ann.enabled,
              !ann.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let dismissed = defaults.string(forKey: Self.dismissedAnnouncementKey)
        if dismissed == config.configVersion { return nil }
        return ann
    }

    func dismissAnnouncement() {
        defaults.set(config.configVersion, forKey: Self.dismissedAnnouncementKey)
        configRevision += 1
    }

    var installedVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.5")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var installedBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasNewerBinaryRelease: Bool {
        guard let rel = latestRelease else { return false }
        return Self.isReleaseNewer(
            candidateVersion: rel.version,
            candidateBuild: rel.build,
            currentVersion: installedVersion,
            currentBuild: installedBuild
        )
    }

    nonisolated static func isReleaseNewer(
        candidateVersion: String,
        candidateBuild: String,
        currentVersion: String,
        currentBuild: String
    ) -> Bool {
        let lhsV = candidateVersion.split(separator: ".").map { Int($0) ?? 0 }
        let rhsV = currentVersion.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhsV.count, rhsV.count)
        for idx in 0..<count {
            let a = idx < lhsV.count ? lhsV[idx] : 0
            let b = idx < rhsV.count ? rhsV[idx] : 0
            if a != b { return a > b }
        }
        if let aBuild = Int(candidateBuild), let bBuild = Int(currentBuild), aBuild != bBuild {
            return aBuild > bBuild
        }
        return false
    }

    func refreshInBackgroundIfDue() {
        guard isEnabled else { return }
        if let lastSyncedAt, Date().timeIntervalSince(lastSyncedAt) < Self.autoRefreshCooldown {
            return
        }
        Task {
            await syncAll(manual: false)
        }
    }

    func syncAll(manual: Bool = true) async {
        lastError = nil
        async let cfg: Void = syncLiveConfig(force: manual)
        async let rel: Void = checkGitHubReleases()
        _ = await (cfg, rel)
    }

    func syncLiveConfig(force: Bool = false) async {
        guard let url = resolvedConfigURL else {
            if force {
                lastStatusMessage = AppLocalization.text("Set your GitHub repository first (e.g. username/poki).")
            }
            return
        }
        guard !syncingConfig else { return }
        syncingConfig = true
        defer { syncingConfig = false }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 15
        sessionConfig.timeoutIntervalForResource = 20
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: sessionConfig, delegate: redirectDelegate, delegateQueue: nil)

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !force, let etag = defaults.string(forKey: Self.etagKey), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 304 {
                lastSyncedAt = Date()
                lastStatusMessage = AppLocalization.text("Live configuration is already up to date.")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                if force {
                    lastError = AppLocalization.text("Could not fetch ota-config.json from GitHub.")
                }
                return
            }
            guard data.count <= Self.maxConfigBytes else {
                lastError = AppLocalization.text("Remote configuration file exceeds the 512 KB safety limit.")
                return
            }
            let decoded = try JSONDecoder().decode(PokiRemoteConfigPayload.self, from: data)
            self.config = decoded
            PokiLiveOverrideCache.apply(decoded, isEnabled: isEnabled)
            Self.saveCachedPayload(data)
            if let newETag = http.value(forHTTPHeaderField: "ETag"), !newETag.isEmpty {
                defaults.set(newETag, forKey: Self.etagKey)
            }
            lastSyncedAt = Date()
            configRevision += 1
            ModelKeys.saved += 1
            lastStatusMessage = AppLocalization.text("Live settings updated online without needing an IPA.")
        } catch {
            if force {
                lastError = AppLocalization.text("Could not sync live configuration. Check your repository name and internet.")
            }
        }
    }

    func checkGitHubReleases() async {
        let repo = effectiveRepo
        guard !repo.isEmpty,
              let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=10"),
              Self.isSafeHTTPSURL(apiURL),
              !checkingRelease else { return }

        checkingRelease = true
        defer { checkingRelease = false }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: sessionConfig, delegate: redirectDelegate, delegateQueue: nil)
        var request = URLRequest(url: apiURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return
            }
            let candidates = items.compactMap(Self.parseGitHubRelease)
            if let best = candidates.max(by: { a, b in
                Self.isReleaseNewer(
                    candidateVersion: b.version,
                    candidateBuild: b.build,
                    currentVersion: a.version,
                    currentBuild: a.build
                )
            }) {
                self.latestRelease = best
            }
        } catch {
            // Silent on background checks so transient offline states don't clutter Settings.
        }
    }

    nonisolated private static func parseGitHubRelease(_ dict: [String: Any]) -> PokiGitHubOTARelease? {
        if dict["draft"] as? Bool == true { return nil }
        guard let tag = dict["tag_name"] as? String, tag != "ota-latest" else { return nil }
        guard let assets = dict["assets"] as? [[String: Any]], !assets.isEmpty else { return nil }

        var signedURL: URL?
        var unsignedURL: URL?
        var manifestURL: URL?
        var altStoreURL: URL?
        var parsedVersion = ""
        var parsedBuild = ""

        for asset in assets {
            guard let name = asset["name"] as? String,
                  let rawURL = asset["browser_download_url"] as? String,
                  let url = URL(string: rawURL),
                  isSafeHTTPSURL(url) else { continue }

            if name == "manifest.plist" {
                manifestURL = url
            } else if name == "altstore-source.json" {
                altStoreURL = url
            } else if name.hasSuffix(".ipa") {
                if name.contains("signed") && !name.contains("unsigned") {
                    signedURL = url
                } else {
                    unsignedURL = unsignedURL ?? url
                }
                if name.hasPrefix("ORBIT-external-") || name.hasPrefix("Poki-external-") {
                    let stem = name
                        .replacingOccurrences(of: "ORBIT-external-", with: "")
                        .replacingOccurrences(of: "Poki-external-", with: "")
                        .replacingOccurrences(of: ".ipa", with: "")
                    if let dash = stem.lastIndex(of: "-") {
                        parsedVersion = String(stem[..<dash])
                        parsedBuild = String(stem[stem.index(after: dash)...])
                    }
                }
            }
        }

        guard signedURL != nil || unsignedURL != nil else { return nil }

        if parsedVersion.isEmpty {
            // Parse personal ORBIT tag format `orbit-v1.0.0-b9` as well as `app-1.0.0-beta.9` or `v1.0.0`
            let cleaned = tag
                .replacingOccurrences(of: "orbit-v", with: "")
                .replacingOccurrences(of: "orbit-", with: "")
                .replacingOccurrences(of: "app-", with: "")
                .replacingOccurrences(of: "v", with: "")
            if let range = cleaned.range(of: "-b") {
                parsedVersion = String(cleaned[..<range.lowerBound])
                parsedBuild = String(cleaned[range.upperBound...]).replacingOccurrences(of: "eta.", with: "")
            } else if let range = cleaned.range(of: "-beta.") {
                parsedVersion = String(cleaned[..<range.lowerBound])
                parsedBuild = String(cleaned[range.upperBound...])
            } else {
                parsedVersion = cleaned
                parsedBuild = "1"
            }
        }

        let html = (dict["html_url"] as? String).flatMap(URL.init(string:))
        return PokiGitHubOTARelease(
            tag: tag,
            version: parsedVersion,
            build: parsedBuild.isEmpty ? "1" : parsedBuild,
            publishedAt: (dict["published_at"] as? String) ?? "",
            notes: (dict["body"] as? String) ?? "",
            htmlURL: html,
            signedIPAURL: signedURL,
            unsignedIPAURL: unsignedURL,
            manifestPlistURL: manifestURL,
            altStoreSourceURL: altStoreURL
        )
    }

    nonisolated private static var cacheFileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = base.appendingPathComponent("Poki", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("ota-live-config.json")
    }

    nonisolated private static func loadCachedPayload() -> PokiRemoteConfigPayload? {
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              data.count <= maxConfigBytes else { return nil }
        return try? JSONDecoder().decode(PokiRemoteConfigPayload.self, from: data)
    }

    nonisolated private static func saveCachedPayload(_ data: Data) {
        guard let url = cacheFileURL else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Downloads the latest `.ipa` directly inside ORBIT with live progress tracking and opens the
    /// one-tap native install/share sheet without leaving the app for Safari.
    func downloadLatestIPAInApp() async {
        guard !downloadingIPA else { return }
        if latestRelease == nil {
            await checkGitHubReleases()
        }
        guard let release = latestRelease, let ipaURL = release.bestIPAURL, Self.isSafeHTTPSURL(ipaURL) else {
            lastError = "تعذّر العثور على ملف التحديث المباشر في مستودعك."
            return
        }

        // If signed OTA manifest exists, trigger Apple native OTA install immediately while also downloading fallback
        if let itms = release.itmsInstallURL, UIApplication.shared.canOpenURL(itms) {
            await UIApplication.shared.open(itms)
            return
        }

        downloadingIPA = true
        downloadProgress = 0.02
        downloadedBytes = 0
        totalDownloadBytes = 0
        lastError = nil
        lastStatusMessage = "جاري تنزيل تحديث ORBIT v\(release.version) (\(release.build)) داخل التطبيق..."
        defer { downloadingIPA = false }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 60
        sessionConfig.timeoutIntervalForResource = 900
        let session = URLSession(configuration: sessionConfig, delegate: redirectDelegate, delegateQueue: nil)
        var request = URLRequest(url: ipaURL)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                lastError = "تعذّر تنزيل ملف التحديث من GitHub Releases."
                return
            }
            let expected = response.expectedContentLength
            if expected > 0 { totalDownloadBytes = expected }

            let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("ORBITUpdates", isDirectory: true)
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let destURL = outDir.appendingPathComponent("ORBIT-v\(release.version)-b\(release.build).ipa")
            try? FileManager.default.removeItem(at: destURL)
            FileManager.default.createFile(atPath: destURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destURL)
            defer { try? handle.close() }

            var buffer = Data()
            buffer.reserveCapacity(131_072)
            var received: Int64 = 0
            var lastUIUpdate: Int64 = 0

            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 65_536 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if received - lastUIUpdate >= 262_144 {
                        lastUIUpdate = received
                        downloadedBytes = received
                        if expected > 0 {
                            downloadProgress = min(0.99, max(0.03, Double(received) / Double(expected)))
                        }
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll()
            }
            try handle.close()

            guard received > 1_000_000 else {
                lastError = "ملف التحديث المنزّل غير مكتمل. حاول مرة ثانية."
                return
            }
            downloadedBytes = received
            downloadProgress = 1.0
            downloadedIPAURL = destURL
            lastStatusMessage = "اكتمل تنزيل تحديث ORBIT v\(release.version) داخل التطبيق! اختر أداة التثبيت أو احفظه."
            showingDownloadedIPASheet = true
        } catch {
            lastError = "انقطع تنزيل التحديث: \(error.localizedDescription)"
        }
    }
}

struct OrbitDownloadedIPASheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - SwiftUI Settings Section for Live Online Updates & Over-The-Air GitHub Upgrades

struct PokiLiveOTASection: View {
    @State private var ota = PokiLiveOTA.shared
    @State private var repoDraft = ""
    @State private var branchDraft = ""
    @State private var customURLDraft = ""
    @State private var copiedRepoFeed = false
    @State private var editingRepo = false

    private func canOpen(_ url: URL?) -> Bool {
        guard let url else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    var body: some View {
        if let announcement = ota.activeAnnouncement {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(announcement.title, systemImage: "megaphone.fill")
                            .font(.allo(.subheadline, .bold))
                            .foregroundStyle(Color(.label))
                        Spacer()
                        Button {
                            ota.dismissAnnouncement()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .buttonStyle(.plain)
                    }
                    if !announcement.body.isEmpty {
                        Text(verbatim: announcement.body)
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
                .padding(.vertical, 4)
            }
        }

        Section {
            Toggle(
                isOn: Binding(
                    get: { ota.isEnabled },
                    set: { ota.isEnabled = $0 }
                )
            ) {
                SettingsLabel("Live Online Updates (No IPA)", systemImage: "bolt.horizontal.icloud.fill")
            }

            SettingsRow(
                title: "GitHub Repository",
                symbol: "chevron.left.forwardslash.chevron.right",
                value: ota.effectiveRepo.isEmpty
                    ? AppLocalization.text("Not Configured")
                    : "\(ota.effectiveRepo) (\(ota.effectiveBranch))"
            )
            .contentShape(.rect)
            .onTapGesture {
                repoDraft = ota.effectiveRepo
                branchDraft = ota.effectiveBranch
                customURLDraft = ota.customConfigURLString
                editingRepo.toggle()
            }

            if editingRepo || ota.effectiveRepo.isEmpty {
                TextField("username/poki-saudi", text: $repoDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())

                TextField("main", text: $branchDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())

                Button {
                    ota.updateRepository(
                        repo: repoDraft,
                        branch: branchDraft.isEmpty ? "main" : branchDraft,
                        customURL: customURLDraft
                    )
                    editingRepo = false
                    Task { await ota.syncAll(manual: true) }
                } label: {
                    SettingsLabel("Save Repository & Sync Now", systemImage: "checkmark.circle.fill")
                }
            }

            Button {
                Task { await ota.syncAll(manual: true) }
            } label: {
                HStack {
                    SettingsLabel("Sync Live Updates Now", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if ota.syncingConfig || ota.checkingRelease {
                        ProgressView()
                    }
                }
            }
            .disabled(ota.syncingConfig || ota.checkingRelease)

            if let release = ota.latestRelease {
                let isNewer = ota.hasNewerBinaryRelease
                SettingsRow(
                    title: "إصدار ORBIT السحابي",
                    symbol: isNewer ? "arrow.down.circle.fill" : "checkmark.seal.fill",
                    value: isNewer
                        ? "تحديث متوفر v\(release.version) (\(release.build))"
                        : "محدّث (v\(release.version) • \(release.build))",
                    warns: isNewer
                )

                if ota.downloadingIPA {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("جاري تنزيل التحديث داخل التطبيق...")
                                .font(.allo(.subheadline, .semibold))
                            Spacer()
                            Text(verbatim: "\(Int((ota.downloadProgress * 100).rounded()))%")
                                .font(.allo(.footnote, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Tint.blue)
                        }
                        ProgressView(value: ota.downloadProgress)
                            .tint(Tint.blue)
                        if ota.totalDownloadBytes > 0 {
                            let mbDone = Double(ota.downloadedBytes) / 1_048_576.0
                            let mbTotal = Double(ota.totalDownloadBytes) / 1_048_576.0
                            Text(verbatim: String(format: "%.1f / %.1f MB", mbDone, mbTotal))
                                .font(.allo(.caption2))
                                .monospacedDigit()
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        Task { await ota.downloadLatestIPAInApp() }
                    } label: {
                        SettingsLabel(
                            isNewer ? "تنزيل وتثبيت التحديث من داخل التطبيق" : "تنزيل أحدث نسخة IPA داخل التطبيق",
                            systemImage: "arrow.down.circle.fill"
                        )
                    }
                }

                if let downloaded = ota.downloadedIPAURL, FileManager.default.fileExists(atPath: downloaded.path) {
                    Button {
                        ota.showingDownloadedIPASheet = true
                    } label: {
                        SettingsLabel("تثبيت التحديث المنزّل الآن (v\(release.version))", systemImage: "checkmark.seal.fill")
                    }
                }

                if isNewer {
                    if let itms = release.itmsInstallURL {
                        Link(destination: itms) {
                            SettingsLabel("تثبيت هوائي مباشر فوق النسخة الحالية", systemImage: "icloud.and.arrow.down.fill")
                        }
                    }
                    if let troll = release.trollStoreInstallURL, canOpen(URL(string: "apple-magnifier://")) {
                        Link(destination: troll) {
                            SettingsLabel("تحديث فوري عبر TrollStore", systemImage: "bolt.circle.fill")
                        }
                    }
                    if let sideStore = release.sideStoreInstallURL, canOpen(URL(string: "sidestore://")) {
                        Link(destination: sideStore) {
                            SettingsLabel("تحديث فوري عبر SideStore", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                        }
                    }
                    if let feather = release.featherInstallURL, canOpen(URL(string: "feather://")) {
                        Link(destination: feather) {
                            SettingsLabel("تحديث فوري عبر Feather", systemImage: "sparkles.rectangle.stack.fill")
                        }
                    }
                    if let liveContainer = release.liveContainerInstallURL, canOpen(URL(string: "livecontainer://")) {
                        Link(destination: liveContainer) {
                            SettingsLabel("تحديث فوري عبر LiveContainer", systemImage: "shippingbox.and.arrow.backward.fill")
                        }
                    }
                    if let altStore = release.altStoreInstallURL, canOpen(URL(string: "altstore://")) {
                        Link(destination: altStore) {
                            SettingsLabel("تحديث فوري عبر AltStore", systemImage: "arrow.down.app.fill")
                        }
                    }
                }
            }

            if let feedURL = ota.permanentAltStoreRepoURL {
                Button {
                    UIPasteboard.general.string = feedURL.absoluteString
                    copiedRepoFeed = true
                } label: {
                    SettingsLabel(
                        copiedRepoFeed ? "Copied Auto-Update Repo Link" : "Copy Auto-Update Repo Link (SideStore / Feather)",
                        systemImage: copiedRepoFeed ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                }
            }
        } header: {
            Group {
                Text("Live Online & Over-The-Air Updates")
            }
            .settingsHeader()
        } footer: {
            Group {
                if let err = ota.lastError {
                    Text(verbatim: err)
                        .foregroundStyle(Tint.red)
                } else if let msg = ota.lastStatusMessage {
                    Text(verbatim: msg)
                } else {
                    Text("Edit ota-config.json on your GitHub repository to update text, AI models, speed, and shortcuts instantly with zero IPA build. Code pushes build and publish in-place OTA upgrades automatically while keeping all your chats and linked accounts.")
                }
            }
            .settingsFooter()
        }
        .sheet(isPresented: $ota.showingDownloadedIPASheet) {
            if let fileURL = ota.downloadedIPAURL {
                OrbitDownloadedIPASheet(fileURL: fileURL)
                    .presentationDetents([.medium, .large])
            }
        }
        .onAppear {
            if repoDraft.isEmpty { repoDraft = ota.effectiveRepo }
            if branchDraft.isEmpty { branchDraft = ota.effectiveBranch }
            Task { await ota.syncAll(manual: false) }
        }
    }
}
