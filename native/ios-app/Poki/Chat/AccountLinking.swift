import Foundation
import PiSwiftAI
import SafariServices
import SwiftUI
import UIKit

// MARK: - Direct UIKit OAuth Browser Presenter (Eliminates Nested SwiftUI Sheet Collisions)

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
        guard let controller = activeSafari else { return }
        activeSafari = nil
        if !controller.isBeingDismissed {
            controller.dismiss(animated: true)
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

// MARK: - Gemini Personal Account via Antigravity OAuth (No API Key)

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
    private static let backendEnvKey = "poki_gemini_oauth_backend"
    @MainActor private static var renewal: (service: String, stored: String, task: Task<OAuthCredentials?, Never>)?

    struct SignInRequired: LocalizedError {
        var errorDescription: String? { GeminiAccount.signInAgain }
    }

    static var signInAgain: String {
        AppLocalization.text(LocalizedStringResource("Sign in to your Gemini account again. Open Settings, then Models."))
    }

    static func decode(_ stored: String) -> OAuthCredentials? {
        guard let creds = try? JSONDecoder().decode(OAuthCredentials.self, from: Data(stored.utf8)),
              !creds.access.isEmpty,
              !creds.refresh.isEmpty,
              let project = creds.projectId, !project.isEmpty else {
            return nil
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
        var env = tagged.env ?? [:]
        env[backendEnvKey] = backend.rawValue
        tagged.env = env
        let data = try JSONEncoder().encode(tagged)
        try Keychain.write(data, account: keychainAccount, service: service)
        ModelKeys.saved += 1
    }

    static func signOut(service: String = ModelKeys.defaultService) throws {
        try Keychain.remove(keychainAccount, service: service)
        ModelKeys.saved += 1
    }

    @MainActor
    static func apiCredential(service: String = ModelKeys.defaultService) async -> String? {
        guard let stored = readStored(service: service),
              let current = decode(stored),
              let projectId = current.projectId, !projectId.isEmpty else {
            return nil
        }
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

// MARK: - Gemini Sign-In Screen via Antigravity OAuth (Works Embedded via NavigationLink OR Standalone Sheet)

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
                        Text("Link Gemini via Antigravity")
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
                            Text("Sign in directly with your Google account through Antigravity — no API key or Cloud project setup needed.")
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
                        Text("Antigravity links your Google account automatically on port 51121 and keeps your session encrypted in Keychain.")
                    }
                }
                .settingsFooter()
            }

            if working || needsManualCode {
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
                } footer: {
                    Text("Usually sign-in finishes automatically right after you approve in the sheet. If your browser stayed on the localhost callback page, copy its address bar and tap Paste from Clipboard.")
                        .settingsFooter()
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
        working = true
        progressMessage = AppLocalization.text("Opening Antigravity sign-in…")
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
                        self.progressMessage = status
                    },
                    onManualCodeInput: {
                        self.needsManualCode = true
                        return try await bridge.waitForInput()
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let credentials: OAuthCredentials
                switch backend {
                case .antigravity:
                    credentials = try await loginAntigravity(callbacks)
                case .geminiCli:
                    credentials = try await loginGoogleGeminiCli(callbacks)
                }
                OAuthWebPresenter.shared.dismissIfNeeded()
                try GeminiAccount.save(credentials, backend: backend)
                if !manualInput.isEmpty {
                    UIPasteboard.general.string = ""
                    manualInput = ""
                }
                ModelKeys.selectedProvider = .gemini
                if let first = ModelCatalog.available(.gemini).first {
                    ModelKeys.selectedModel = first.id
                }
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

// MARK: - Claude Sign-In Screen (Automatic Local Callback + Copy-Code Fallback)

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

            if working {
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
                } footer: {
                    Text("After signing in to Claude, tap Copy Code on the page, close the sheet, and tap Paste Code & Link.")
                        .settingsFooter()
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
                try ClaudeAccount.save(credentials)
                if !codeInput.isEmpty {
                    UIPasteboard.general.string = ""
                    codeInput = ""
                }
                ModelKeys.selectedProvider = .anthropic
                if let first = ModelCatalog.available(.anthropic).first {
                    ModelKeys.selectedModel = first.id
                }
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
                        self.progressMessage = status
                    },
                    signal: token,
                    agentName: "Poki"
                )
                let credentials = try await loginOpenRouter(callbacks)
                OAuthWebPresenter.shared.dismissIfNeeded()
                try ModelKeys.save(credentials.access, for: .openrouter)
                ModelKeys.selectedProvider = .openrouter
                if let first = ModelCatalog.available(.openrouter).first {
                    ModelKeys.selectedModel = first.id
                }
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

// MARK: - Unified Direct Account Linking Hub Card (NavigationLink Push — Never Auto-Closes!)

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
                title: "Gemini (Antigravity)",
                subtitle: GeminiAccount.signedIn
                    ? (geminiEmail ?? AppLocalization.text("Linked via Antigravity"))
                    : AppLocalization.text("Link via Antigravity (No API)"),
                isConnected: GeminiAccount.signedIn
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
                Text("Sign in directly with your Gemini, ChatGPT, or Claude personal account. Credentials stay encrypted on this iPhone and refresh automatically.")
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

// MARK: - Deep-Link Router for Direct Account Linking (poki://models?connect=gemini|chatgpt|claude|openrouter)

@Observable
@MainActor
final class DirectAccountLinkRouter {
    static let shared = DirectAccountLinkRouter()
    var pendingConnect: ModelProvider?

    func request(_ raw: String?) {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return }
        switch key {
        case "gemini", "google", "antigravity", "google-antigravity": pendingConnect = .gemini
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
