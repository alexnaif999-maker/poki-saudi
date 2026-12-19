import Foundation
import PiSwiftAI

/// The model providers the chat can use with the owner's own key or account (ESP-171 board "M Model").
/// The wired ones run through pi (PiLoop); the others store their key and address for a later step.
enum ModelProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic, openai, chatgpt, copilot, deepseek, gemini, openrouter, custom
    var id: String { rawValue }

    var name: String {
        switch self {
        case .anthropic: "Claude"
        case .openai: "OpenAI"
        case .chatgpt: "ChatGPT"
        case .copilot: "GitHub Copilot"
        case .deepseek: "DeepSeek"
        case .gemini: GeminiAccount.signedIn && !ModelKeys.hasKey(.gemini) ? "Antigravity" : "Gemini"
        case .openrouter: "OpenRouter"
        case .custom: AppLocalization.text(LocalizedStringResource("Custom Endpoint"))
        }
    }

    /// The letter on the coloured tile, and the tile's colour (from the board).
    var mark: String {
        switch self {
        case .anthropic: "A"
        case .openai: "O"
        case .chatgpt: "C"
        case .copilot: "GH"
        case .deepseek: "D"
        case .gemini: "G"
        case .openrouter: "R"
        case .custom: "{ }"
        }
    }

    var tile: UInt32 {
        switch self {
        case .anthropic: 0xD97757
        case .openai: 0x111111
        case .chatgpt: 0x10A37F
        case .copilot: 0x24292F
        case .deepseek: 0x4D6BFE
        case .gemini: 0x4285F4
        case .openrouter: 0x6566F1
        case .custom: 0x8E8E93
        }
    }

    /// pi's provider id (PiSwiftAI's catalog).
    var piProvider: String? {
        switch self {
        case .anthropic: "anthropic"
        case .openai: "openai"
        // Sign in with ChatGPT (OpenAI's open-source flow) runs on the OpenAI API with the plan's token.
        case .chatgpt: "openai"
        case .copilot: "github-copilot"
        case .deepseek: "deepseek"
        case .gemini: "google"
        case .openrouter: "openrouter"
        case .custom: "poki-custom"
        }
    }

    /// The chat runs on this provider today (all of them, through pi).
    var wired: Bool { piProvider != nil }

    /// True when this provider supports direct personal account sign-in (Gemini/Antigravity, Copilot, ChatGPT, Claude).
    var prefersAccountSignIn: Bool {
        self == .chatgpt || self == .gemini || self == .anthropic || self == .copilot
    }

    /// True when this provider is currently operating via an authenticated personal account session (OAuth).
    var signsIn: Bool { usesAccountSignIn(in: .live) }

    func usesAccountSignIn(in storage: PokiStorage = .live) -> Bool {
        switch self {
        case .chatgpt:
            return true
        case .copilot:
            return CopilotAccount.isSignedIn(storage: storage) && !ModelKeys.hasKey(.copilot, storage: storage)
        case .gemini:
            return GeminiAccount.isSignedIn(storage: storage) && (GeminiAccount.prefersOAuth(storage: storage) || !ModelKeys.hasKey(.gemini, storage: storage))
        case .anthropic:
            return ClaudeAccount.isSignedIn(storage: storage) && !ModelKeys.hasKey(.anthropic, storage: storage)
        default:
            return false
        }
    }

    /// What a key looks like, for the field's placeholder.
    var keyPrompt: String {
        switch self {
        case .anthropic: "sk-ant-…"
        case .openai, .deepseek: "sk-…"
        case .chatgpt, .copilot: ""
        case .gemini: "AIza…"
        case .openrouter: "sk-or-…"
        case .custom: AppLocalization.text(LocalizedStringResource("API key, if it needs one"))
        }
    }

    var models: [ChatModelChoice] { models(in: .live) }

    func models(in storage: PokiStorage = .live) -> [ChatModelChoice] {
        let base = builtInModels(in: storage)
        guard self != .custom else { return base }
        let remote = PokiLiveOverrideCache.remoteModels(for: rawValue)
        guard !remote.isEmpty else { return base }
        var seen = Set(base.map(\.id))
        var merged = base
        let geminiOAuth = self == .gemini && usesAccountSignIn(in: storage)
        for item in remote {
            let lower = item.id.lowercased()
            if self == .gemini {
                if lower.contains("3.8-flash") || lower.contains("4-argon") { continue }
                if !geminiOAuth && !lower.hasPrefix("gemini-") { continue }
                if !geminiOAuth && lower == "gemini-3-flash" { continue }
            }
            if seen.insert(item.id).inserted {
                merged.append(ChatModelChoice(id: item.id, name: item.name.isEmpty ? item.id : item.name))
            }
        }
        return merged
    }

    private func builtInModels(in storage: PokiStorage = .live) -> [ChatModelChoice] {
        switch self {
        case .anthropic: [
            ChatModelChoice(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
            ChatModelChoice(id: "claude-opus-4-6", name: "Claude Opus 4.6"),
            ChatModelChoice(id: "claude-haiku-4-5", name: "Claude Haiku 4.5"),
            ChatModelChoice(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
            ChatModelChoice(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
            ChatModelChoice(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
        ]
        case .openai: [
            ChatModelChoice(id: "gpt-6.1-terra", name: "GPT-6.1 Terra"),
            ChatModelChoice(id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
            ChatModelChoice(id: "gpt-6.2-astra", name: "GPT-6.2 Astra"),
            ChatModelChoice(id: "gpt-6.1-sol", name: "GPT-6.1 Sol"),
        ]
        case .chatgpt: [
            ChatModelChoice(id: "gpt-6.1-terra", name: "ChatGPT GPT-6.1 Terra"),
            ChatModelChoice(id: "gpt-6.2-sol", name: "ChatGPT GPT-6.2 Sol"),
            ChatModelChoice(id: "gpt-6.2-astra", name: "ChatGPT GPT-6.2 Astra"),
            ChatModelChoice(id: "gpt-6.1-sol", name: "ChatGPT GPT-6.1 Sol"),
        ]
        case .copilot: {
            let discovered = CopilotAccount.discoveredModels(storage: storage)
            if !discovered.isEmpty { return discovered }
            return [
                ChatModelChoice(id: "claude-sonnet-4.6", name: "Claude Sonnet 4.6"),
                ChatModelChoice(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash"),
                ChatModelChoice(id: "gpt-5.3-codex", name: "GPT-5.3 Codex"),
                ChatModelChoice(id: "claude-haiku-4.5", name: "Claude Haiku 4.5"),
                ChatModelChoice(id: "claude-opus-4.8", name: "Claude Opus 4.8"),
            ]
        }()
        case .deepseek: [
            ChatModelChoice(id: "deepseek-flash", name: "DeepSeek V4.1 Flash"),
            ChatModelChoice(id: "deepseek-v4-pro", name: AppLocalization.text(LocalizedStringResource("DeepSeek V4 Pro (no screenshots)"))),
        ]
        case .gemini: {
            if usesAccountSignIn(in: storage) {
                let discovered = GeminiAccount.discoveredModels(storage: storage).filter {
                    !$0.id.lowercased().contains("3.8-flash") && !$0.id.lowercased().contains("4-argon")
                }
                if !discovered.isEmpty { return discovered }
                return [
                    ChatModelChoice(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
                    ChatModelChoice(id: "gemini-3-flash", name: "Gemini 3 Flash"),
                    ChatModelChoice(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                    ChatModelChoice(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
                    ChatModelChoice(id: "claude-opus-4-6-thinking", name: "Claude Opus 4.6 Thinking"),
                    ChatModelChoice(id: "gpt-oss-120b-medium", name: "GPT-OSS 120B"),
                ]
            }
            return [
                ChatModelChoice(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
                ChatModelChoice(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                ChatModelChoice(id: "gemini-3-flash-preview", name: "Gemini 3 Flash"),
                ChatModelChoice(id: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite"),
            ]
        }()
        case .openrouter: [
            ChatModelChoice(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash (OpenRouter)"),
            ChatModelChoice(id: "anthropic/claude-sonnet-4.6", name: "Claude Sonnet 4.6 (OpenRouter)"),
            ChatModelChoice(id: "openai/gpt-4.1-mini", name: "GPT-4.1 Mini (OpenRouter)"),
            ChatModelChoice(id: "deepseek/deepseek-chat-v3-0324", name: "DeepSeek V3 (OpenRouter)"),
            ChatModelChoice(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5 (OpenRouter)"),
            ChatModelChoice(id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash (OpenRouter)"),
        ]
        case .custom:
            Self.customChoices(CustomProviders.all(in: storage))
        }
    }

    /// Where the owner creates a key.
    var keyHelp: String {
        switch self {
        // Claude.ai sign-in is for Anthropic's own apps only; Max and Team plans include monthly API credits.
        case .anthropic: AppLocalization.text(LocalizedStringResource("Create a key at console.anthropic.com, then paste it here. On a Claude Max or Team plan, first claim your plan’s monthly API credits in claude.ai › Settings › Billing, so the key uses them."))
        case .openai: AppLocalization.text(LocalizedStringResource("Create a key at platform.openai.com, then paste it here."))
        case .deepseek: AppLocalization.text(LocalizedStringResource("Create a key at platform.deepseek.com, then paste it here."))
        case .gemini: AppLocalization.text(LocalizedStringResource("Create a key at aistudio.google.com, then paste it here. The free tier works right away (65k TPM; data may be used to improve Google products). Google AI Pro and Ultra plans include $10 to $100 in monthly API credits in AI Studio (activate billing with a $5 prepayment; paid-tier data is not used to train models)."))
        case .openrouter: AppLocalization.text(LocalizedStringResource("Create a key at openrouter.ai/keys, then paste it here."))
        case .custom: AppLocalization.text(LocalizedStringResource("Any server that speaks the OpenAI Responses API or chat completions API. Poki sends the key, if any, only to this service’s addresses."))
        default: ""
        }
    }

    /// Each custom provider's own model, as the chat names it.
    static func customChoices(_ providers: [CustomProvider]) -> [ChatModelChoice] {
        providers.flatMap { provider -> [ChatModelChoice] in
            guard provider.primary != nil else { return [] }
            let models = ([provider.model] + (provider.added ?? [])).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return models.map {
                ChatModelChoice(id: CustomProviders.choiceID(provider.id, $0),
                                name: CustomProviders.choiceName(provider, $0, among: providers.count),
                                shortName: ChatModelChoice.stripProviderPrefix(from: $0))
            }
        }
    }

    /// The setup of a model pi's catalog does not list: plain text and image input, no cost, a modest window.
    private static let unlistedContextWindow = 128_000
    private static let unlistedMaxTokens = 8_192
    private static let openRouterBaseURL = "https://openrouter.ai/api/v1"

    private func unlistedModel(_ id: String, provider: String, baseUrl: String, reasoning: Bool = false) -> Model {
        Model(id: id, name: id, api: .openAICompletions, provider: provider, baseUrl: baseUrl, reasoning: reasoning,
              input: [.text, .image], cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
              contextWindow: Self.unlistedContextWindow, maxTokens: Self.unlistedMaxTokens,
              thinkingLevelMap: reasoning ? [.off: nil] : nil)
    }

    /// A custom address's model, set up like the official provider's where Poki can tell: the address's
    /// API (Responses or chat completions), and for a model id pi's catalog knows (`gpt-6.1-sol`, or
    /// `openai/gpt-6.1-sol` behind a gateway) that model's reasoning, inputs, window and output size, so
    /// a third party serving an official model gets what the official account gets. `reasoning` is the
    /// owner's choice and wins over the catalog; without either the model does not reason. The
    /// catalog's prices and provider quirks are not taken: they are the original provider's.
    static func customModel(_ id: String, baseUrl: String, api: Api, reasoning: Bool?, piProvider: String = "poki-custom") -> Model {
        let known = catalogMatch(id)
        let thinks = reasoning ?? known?.reasoning ?? false
        let map: ThinkingLevelMap? = thinks ? ((known?.reasoning == true ? known?.thinkingLevelMap : nil) ?? [.off: nil]) : nil
        return Model(id: id, name: id, api: api, provider: piProvider, baseUrl: baseUrl,
                     reasoning: thinks, input: known?.input ?? [.text, .image],
                     cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                     contextWindow: known?.contextWindow ?? unlistedContextWindow,
                     maxTokens: known?.maxTokens ?? (thinks ? unlistedReasoningMaxTokens : unlistedMaxTokens),
                     thinkingLevelMap: map)
    }

    /// Room for a reasoning model's thinking and its answer when the catalog does not say.
    private static let unlistedReasoningMaxTokens = 32_768

    /// Prefer a named model vendor's catalog over a gateway entry for the qualified model ID.
    static func catalogMatch(_ id: String) -> Model? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let providers = ["openai", "anthropic", "google", "deepseek"] + getProviders().map(\.rawValue).sorted()
        let parts = trimmed.split(separator: "/").map(String.init)
        let unqualified = parts.last ?? trimmed
        // A model the catalog lacks under this id takes its bundled setup (see `knownModel`).
        if let vendor = parts.dropLast().last,
           let model = knownModel(provider: vendor.lowercased(), id: unqualified) { return model }
        let ids = unqualified == trimmed ? [trimmed] : [trimmed, unqualified]
        for candidate in ids {
            for provider in providers {
                if let model = knownModel(provider: provider, id: candidate) { return model }
            }
        }
        return nil
    }

    /// pi's catalog model, or for an id the catalog lacks its bundled setup: a copy of the model it is set
    /// up like, with its own id, name, prices and window (`BundledModelSetups`). The catalog's entry wins.
    static func knownModel(provider: String, id: String) -> Model? {
        if let model = getModel(provider: provider, modelId: id) { return model }
        // A gateway names a vendor's model with the vendor first (OpenRouter's `openai/gpt-6.2-sol`); its
        // template is the gateway's entry for the template model (`openai/gpt-6.1-sol`).
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        let vendor = parts.count == 2 ? parts[0] + "/" : ""
        guard let setup = BundledModelSetups.all[parts.last ?? id], vendor.isEmpty || setup.onGateways,
              let base = getModel(provider: provider, modelId: vendor + setup.template) else { return nil }
        return BundledModelSetups.apply(setup, id: id, provider: provider, to: base)
    }

    /// pi's model for one of `models`. For a custom provider `id` is the chat's id (provider and model,
    /// `CustomProviders.choiceID`) and the model goes to the provider's first address in its API. With
    /// `customURL`, an address not saved yet (the connection test on the editing page), `id` is the bare
    /// model id and `customAPI` and `customReasoning` are the page's choices.
    static func normalizeGeminiModelID(_ rawID: String, usesOAuth: Bool, storage: PokiStorage = .live) -> String {
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if trimmed.isEmpty || lower.contains("gemini-3.8") || lower.contains("gemini-4-") {
            if usesOAuth, let preferred = GeminiAccount.discoveredModels(storage: storage).first?.id {
                return preferred
            }
            return "gemini-2.5-flash"
        }
        if usesOAuth {
            if lower == "gemini-3-flash-preview" { return "gemini-3-flash" }
            if lower == "gemini-3.1-pro-preview" { return "gemini-3.1-pro" }
            return trimmed
        } else {
            // Direct Google AI Studio API keys (`generativelanguage.googleapis.com/v1beta`)
            if lower == "gemini-3-flash" { return "gemini-3-flash-preview" }
            if lower == "gemini-3.1-pro" || lower == "gemini-3-pro" { return "gemini-2.5-pro" }
            if lower.hasPrefix("claude-") || lower.hasPrefix("gpt-") { return "gemini-2.5-flash" }
            return trimmed
        }
    }

    func piModel(_ id: String, customURL: String? = nil, customAPI: CustomAPIStyle = .chatCompletions, customReasoning: Bool? = nil,
                 codexService: String? = nil, codexHome: URL? = nil,
                 storage: PokiStorage? = nil,
                 forceAPIKey: Bool = false) -> Model? {
        let resolvedStorage = storage ?? .live
        let resolvedCodexService = codexService ?? storage?.codexService ?? CodexAccount.defaultService
        let resolvedCodexHome = codexHome ?? storage?.codexHome ?? CodexAccount.home
        if self == .gemini && !forceAPIKey && usesAccountSignIn(in: resolvedStorage) {
            let normalizedID = Self.normalizeGeminiModelID(id, usesOAuth: true, storage: resolvedStorage)
            let oauthProvider = GeminiAccount.oauthProviderID(storage: resolvedStorage)
            let base = Self.knownModel(provider: "google", id: normalizedID)
                ?? Self.knownModel(provider: "google", id: "\(normalizedID)-preview")
            let supportsThinking = GeminiAccount.modelSupportsThinking(normalizedID)
            let levelMap = supportsThinking
                ? (GeminiAccount.thinkingLevelMap(for: normalizedID) ?? base?.thinkingLevelMap)
                : nil
            // Empty baseUrl enables PiSwiftAI's built-in multi-endpoint failover across
            // daily-cloudcode-pa.sandbox.googleapis.com, autopush-cloudcode-pa.sandbox.googleapis.com, and cloudcode-pa.googleapis.com!
            return Model(
                id: normalizedID,
                name: base?.name ?? normalizedID,
                api: .googleGeminiCli,
                provider: oauthProvider,
                baseUrl: "",
                reasoning: supportsThinking,
                input: [.text, .image],
                cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                contextWindow: base?.contextWindow ?? (normalizedID.lowercased().contains("claude") ? 200_000 : 1_048_576),
                maxTokens: GeminiAccount.modelMaxTokens(normalizedID),
                thinkingLevelMap: levelMap,
                inputLimits: base?.inputLimits
            )
        }
        if self == .gemini {
            let normalizedID = Self.normalizeGeminiModelID(id, usesOAuth: false, storage: resolvedStorage)
            let base = Self.knownModel(provider: "google", id: normalizedID)
                ?? Self.knownModel(provider: "google", id: "gemini-2.5-flash")
            let supportsThinking = GeminiAccount.modelSupportsThinking(normalizedID)
            let levelMap = supportsThinking
                ? (GeminiAccount.thinkingLevelMap(for: normalizedID) ?? base?.thinkingLevelMap)
                : nil
            return Model(
                id: normalizedID,
                name: base?.name ?? normalizedID,
                api: .googleGenerativeAI,
                provider: "google",
                baseUrl: base?.baseUrl ?? "https://generativelanguage.googleapis.com/v1beta",
                reasoning: supportsThinking,
                input: [.text, .image],
                cost: base?.cost ?? ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                contextWindow: base?.contextWindow ?? 1_048_576,
                maxTokens: base?.maxTokens ?? 65_536,
                thinkingLevelMap: levelMap,
                inputLimits: base?.inputLimits
            )
        }
        if self == .copilot && CopilotAccount.isSignedIn(storage: resolvedStorage) && !ModelKeys.hasKey(.copilot, storage: resolvedStorage) {
            let endpoint = CopilotAccount.baseURL(storage: resolvedStorage)
            if let known = Self.knownModel(provider: "github-copilot", id: id) {
                return Model(
                    id: known.id,
                    name: known.name,
                    api: known.api,
                    provider: "github-copilot",
                    baseUrl: endpoint,
                    reasoning: known.reasoning,
                    input: known.input,
                    cost: known.cost,
                    contextWindow: known.contextWindow,
                    maxTokens: known.maxTokens,
                    headers: known.headers,
                    compat: known.compat,
                    thinkingLevelMap: known.thinkingLevelMap,
                    inputLimits: known.inputLimits
                )
            }
            return unlistedModel(id, provider: "github-copilot", baseUrl: endpoint, reasoning: false)
        }
        let provider = self == .chatgpt && CodexAccount.readAccessToken(service: resolvedCodexService, home: resolvedCodexHome) != nil ? "openai-codex" : piProvider
        guard let piProvider = provider else { return nil }
        if self == .custom {
            if let customURL {
                let base = customURL.trimmingCharacters(in: .whitespaces)
                guard !base.isEmpty, !id.isEmpty else { return nil }
                return Self.customModel(id, baseUrl: base, api: customAPI.piAPI, reasoning: customReasoning, piProvider: piProvider)
            }
            guard let chosen = CustomProviders.parse(id), let provider = CustomProviders.provider(chosen.provider, storage: resolvedStorage),
                  let endpoint = provider.primary else { return nil }
            return Self.customModel(chosen.model, baseUrl: endpoint.normalized, api: endpoint.sent.piAPI,
                                    reasoning: provider.reasoning, piProvider: provider.piProvider)
        }
        if let model = Self.knownModel(provider: piProvider, id: id) { return model }
        // OpenRouter serves thousands of models its catalog lacks, and a built-in model's setup (Anthropic
        // thinking on the Messages API) is rejected by many of them. Take the plain chat setup, and add
        // reasoning only for a model OpenRouter's own list says supports it.
        if self == .openrouter {
            return unlistedModel(id, provider: piProvider, baseUrl: Self.openRouterBaseURL,
                                 reasoning: ModelCatalog.supportsReasoning(id, for: self, storage: resolvedStorage))
        }
        // A model from the provider's own list that pi's catalog lacks takes the shape of a built-in one of
        // the same provider (same API and inputs), with its own id.
        guard let base = models(in: resolvedStorage).lazy.compactMap({ getModel(provider: piProvider, modelId: $0.id) }).first else { return nil }
        return BundledModelSetups.copy(base, id: id, name: id)
    }
}

struct ChatModelChoice: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var shortName: String

    init(id: String, name: String, shortName: String? = nil) {
        self.id = id
        self.name = name
        self.shortName = shortName ?? Self.stripProviderPrefix(from: name)
    }

    static func stripProviderPrefix(from rawName: String) -> String {
        var value = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return rawName }

        let openRouterSuffix = " (OpenRouter)"
        if value.hasSuffix(openRouterSuffix) {
            let stripped = String(value.dropLast(openRouterSuffix.count)).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { value = stripped }
        }

        if let slash = value.lastIndex(of: "/") {
            let prefix = value[..<slash]
            let tail = value[value.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty, !prefix.contains(where: \.isWhitespace), !tail.isEmpty {
                value = tail
            }
        }

        let prefixes = [
            "chatgpt ",
            "openai ",
            "anthropic ",
            "google ",
            "gpt-",
            "gpt ",
            "claude ",
            "claude-",
            "gemini ",
            "gemini-",
            "deepseek ",
            "deepseek-",
        ]
        var changed = true
        while changed {
            changed = false
            let lower = value.lowercased()
            for prefix in prefixes {
                if lower.hasPrefix(prefix) {
                    let stripped = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    if !stripped.isEmpty {
                        value = stripped
                        changed = true
                        break
                    }
                }
            }
        }
        return value
    }
}

/// The owner's keys and the ChatGPT sign-in, in this iPhone's keychain (the relay key's service, one
/// account per provider). A key is only ever sent to its own provider. Nothing here prints or logs a key
/// or a token.
enum ModelKeys {
    @TaskLocal static var defaultService = "nz.zheha.poki"

    private static func account(_ provider: ModelProvider) -> String { "model-key.\(provider.rawValue)" }

    /// For a custom provider, the key of the one the chat uses now (`CustomProviders.current`).
    static func key(_ provider: ModelProvider, storage: PokiStorage) -> String? {
        if provider == .custom { return CustomProviders.current(in: storage).flatMap { CustomProviders.key($0.id, storage: storage) } }
        return key(provider, service: storage.keychainService)
    }

    static func key(_ provider: ModelProvider, service: String = defaultService) -> String? {
        if provider == .custom { return CustomProviders.current.flatMap { CustomProviders.key($0.id) } }
        guard let data = try? Keychain.read(account(provider), service: service), let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func hasKey(_ provider: ModelProvider, storage: PokiStorage) -> Bool {
        key(provider, storage: storage) != nil
    }

    static func hasKey(_ provider: ModelProvider, service: String = defaultService) -> Bool { key(provider, service: service) != nil }

    static func save(_ key: String, for provider: ModelProvider, storage: PokiStorage) throws {
        if provider == .custom {
            let current = CustomProviders.current(in: storage) ?? CustomProviders.upsert(CustomProvider(), storage: storage)
            return try CustomProviders.saveKey(key, for: current.id, storage: storage)
        }
        try save(key, for: provider, service: storage.keychainService)
    }

    static func save(_ key: String, for provider: ModelProvider, service: String = defaultService) throws {
        if provider == .custom {
            let current = CustomProviders.current ?? CustomProviders.upsert(CustomProvider())
            return try CustomProviders.saveKey(key, for: current.id)
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try Keychain.write(Data(trimmed.utf8), account: account(provider), service: service)
        saved += 1
    }

    static func remove(_ provider: ModelProvider, storage: PokiStorage) {
        if provider == .custom {
            if let current = CustomProviders.current(in: storage) { CustomProviders.removeKey(current.id, storage: storage) }
            return
        }
        remove(provider, service: storage.keychainService)
    }

    static func remove(_ provider: ModelProvider, service: String = defaultService) {
        if provider == .custom {
            if let current = CustomProviders.current { CustomProviders.removeKey(current.id) }
            return
        }
        try? Keychain.remove(account(provider), service: service)
        saved += 1
    }

    static func removeChatGPTSignIn(storage: PokiStorage) throws {
        try removeChatGPTSignIn(service: storage.keychainService)
    }

    static func removeChatGPTSignIn(service: String = defaultService) throws {
        try Keychain.remove(account(.chatgpt), service: service)
        saved += 1
    }

    /// The first address of the custom provider the chat uses now (not a secret: kept in the app's
    /// settings). Setting it changes that address, or adds a provider when there is none.
    static var customURL: String {
        get { customURL(in: .live) }
        set { setCustomURL(newValue, in: .live) }
    }

    static func customURL(in storage: PokiStorage = .live) -> String {
        CustomProviders.current(in: storage)?.primary?.url ?? ""
    }

    static func setCustomURL(_ value: String, in storage: PokiStorage = .live) {
        editCurrentCustom(in: storage) { provider in
            if provider.endpoints.isEmpty { provider.endpoints = [CustomEndpoint(url: value)] }
            else { provider.endpoints[0].url = value }
        }
    }

    /// The model id of the custom provider the chat uses now.
    static var customModel: String {
        get { customModel(in: .live) }
        set { setCustomModel(newValue, in: .live) }
    }

    static func customModel(in storage: PokiStorage = .live) -> String {
        CustomProviders.current(in: storage)?.model ?? ""
    }

    static func setCustomModel(_ value: String, in storage: PokiStorage = .live) {
        editCurrentCustom(in: storage) { $0.model = value }
    }

    private static func editCurrentCustom(in storage: PokiStorage = .live, _ change: (inout CustomProvider) -> Void) {
        var provider = CustomProviders.current(in: storage) ?? CustomProvider()
        change(&provider)
        CustomProviders.upsert(provider, storage: storage)
        storage.defaults.set(provider.id.uuidString, forKey: CustomProviders.selectedKey)
    }

    /// A different address never inherits the previous service's secret.
    static func customDraftKey(address: String, typedKey: String, storage: PokiStorage = .live) -> String? {
        let typed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return ModelCatalog.normalizedAddress(address) == ModelCatalog.normalizedAddress(customURL(in: storage)) ? key(.custom, storage: storage) : nil
    }

    /// Saves the custom provider the chat uses now with one address and model (a new one when there is
    /// none) and makes its model the chat's.
    @MainActor
    static func saveCustom(address: String, model: String, typedKey: String, storage: PokiStorage = .live) throws {
        let address = ModelCatalog.normalizedAddress(address)
        let credential = customDraftKey(address: address, typedKey: typedKey, storage: storage)
        var provider = CustomProviders.current(in: storage) ?? CustomProvider()
        provider.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.endpoints.isEmpty { provider.endpoints = [CustomEndpoint(url: address)] } else { provider.endpoints[0].url = address }
        try saveCustom(provider, typedKey: credential ?? "", keepKey: false, storage: storage)
    }

    /// Saves a custom provider from its editing page: the key typed (else, with `keepKey`, the saved
    /// one stays; without it none), its addresses and model, and makes its model the chat's.
    @MainActor
    static func saveCustom(_ provider: CustomProvider, typedKey: String, keepKey: Bool, storage: PokiStorage = .live) throws {
        let typed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Save the secret first: a keychain failure must not change the addresses or the model.
        if !typed.isEmpty { try CustomProviders.saveKey(typed, for: provider.id, storage: storage) }
        else if !keepKey, CustomProviders.key(provider.id, storage: storage) != nil { CustomProviders.removeKey(provider.id, storage: storage) }
        let saved = CustomProviders.upsert(provider, storage: storage)
        storage.defaults.set(saved.id.uuidString, forKey: CustomProviders.selectedKey)
        guard !saved.model.isEmpty, saved.primary != nil else { return }
        setSelectedProvider(.custom, in: storage)
        setSelectedModel(CustomProviders.choiceID(saved.id, saved.model), in: storage)
    }

    /// The chat can run: the chosen provider is wired and has a key (a custom endpoint: an address and a
    /// model; its key is optional).
    static var hasUsableKey: Bool { hasUsableKey(in: .live) }

    static func hasUsableKey(in storage: PokiStorage = .live) -> Bool {
        let cacheKey = SnapshotCache.key(for: storage)
        if let hit = SnapshotCache.hasUsableKey(for: cacheKey) { return hit }
        let provider = selectedProvider(in: storage)
        let result: Bool
        if provider == .custom {
            if let chosen = CustomProviders.parse(selectedModel(in: storage)),
               let custom = CustomProviders.provider(chosen.provider, storage: storage) {
                result = custom.primary != nil
            } else {
                result = false
            }
        } else if provider == .chatgpt {
            result = ChatGPTAccount.isSignedIn(storage: storage)
        } else if provider == .copilot {
            result = CopilotAccount.isSignedIn(storage: storage) || hasKey(.copilot, storage: storage)
        } else if provider == .gemini {
            result = GeminiAccount.isSignedIn(storage: storage) || hasKey(.gemini, storage: storage)
        } else if provider == .anthropic {
            result = ClaudeAccount.isSignedIn(storage: storage) || hasKey(.anthropic, storage: storage)
        } else {
            result = provider.wired && hasKey(provider, storage: storage)
        }
        SnapshotCache.setHasUsableKey(result, for: cacheKey)
        return result
    }

    static var selectedProvider: ModelProvider {
        get { selectedProvider(in: .live) }
        set { setSelectedProvider(newValue, in: .live) }
    }

    static func selectedProvider(in storage: PokiStorage = .live) -> ModelProvider {
        storage.defaults.string(forKey: "chat.provider").flatMap(ModelProvider.init(rawValue:)) ?? .anthropic
    }

    static func setSelectedProvider(_ provider: ModelProvider, in storage: PokiStorage = .live) {
        storage.defaults.set(provider.rawValue, forKey: "chat.provider")
        saved += 1
    }

    /// Each provider's model: its first (Claude Sonnet 5.5, GPT-6.1 Terra) unless the owner picks another.
    static func model(for provider: ModelProvider, storage: PokiStorage = .live) -> String {
        let available = ModelCatalog.available(provider, storage: storage)
        var saved = storage.defaults.string(forKey: "chat.model.\(provider.rawValue)")
        if provider == .gemini, let rawSaved = saved {
            let migrated = ModelProvider.normalizeGeminiModelID(
                rawSaved,
                usesOAuth: provider.usesAccountSignIn(in: storage),
                storage: storage
            )
            if migrated != rawSaved {
                storage.defaults.set(migrated, forKey: "chat.model.gemini")
                saved = migrated
            }
        }
        return saved.flatMap { id in available.contains { $0.id == id } ? id : nil } ?? available.first?.id ?? provider.models(in: storage).first?.id ?? ""
    }

    static var selectedModel: String {
        get { selectedModel(in: .live) }
        set { setSelectedModel(newValue, in: .live) }
    }

    static func selectedModel(in storage: PokiStorage = .live) -> String {
        model(for: selectedProvider(in: storage), storage: storage)
    }

    static func setSelectedModel(_ value: String, in storage: PokiStorage = .live) {
        saveModel(value, for: selectedProvider(in: storage), in: storage)
    }

    private static func saveModel(_ value: String, for provider: ModelProvider, in storage: PokiStorage) {
        storage.defaults.set(value, forKey: "chat.model.\(provider.rawValue)")
        if provider == .custom, let chosen = CustomProviders.parse(value) {
            storage.defaults.set(chosen.provider.uuidString, forKey: CustomProviders.selectedKey)
        }
        SnapshotCache.invalidate()
    }

    static func choose(_ provider: ModelProvider, model id: String, in storage: PokiStorage) {
        saveModel(id, for: provider, in: storage)
        storage.defaults.set(provider.rawValue, forKey: "chat.provider")
        saved += 1
    }

    /// The account the chat uses, as the owner reads it: the provider's name, or the custom service's.
    static var selectedAccountName: String { selectedAccountName(in: .live) }

    static func selectedAccountName(in storage: PokiStorage = .live) -> String {
        let provider = selectedProvider(in: storage)
        guard provider == .custom else { return provider.name }
        if let parsed = CustomProviders.parse(selectedModel(in: storage)),
           let custom = CustomProviders.provider(parsed.provider, storage: storage) {
            return custom.displayName
        }
        return CustomProviders.current(in: storage)?.displayName ?? provider.name
    }

    static var selectedModelName: String { selectedModelName(in: .live) }

    static func selectedModelName(in storage: PokiStorage = .live) -> String {
        let provider = selectedProvider(in: storage)
        let model = selectedModel(in: storage)
        return ModelCatalog.all(provider, storage: storage).first { $0.id == model }?.name ?? model
    }

    static var selectedShortModelName: String { selectedShortModelName(in: .live) }

    static func selectedShortModelName(in storage: PokiStorage = .live) -> String {
        let cacheKey = SnapshotCache.key(for: storage)
        if let hit = SnapshotCache.shortModelName(for: cacheKey) { return hit }
        let provider = selectedProvider(in: storage)
        let model = selectedModel(in: storage)
        let shortName = bareShortModelName(provider: provider, model: model, in: storage)
        let resolved: String
        if hasAmbiguousShortModelName(shortName, for: provider, model: model, in: storage) {
            let account = selectedAccountName(in: storage)
            resolved = account.isEmpty ? shortName : "\(shortName) (\(account))"
        } else {
            resolved = shortName
        }
        SnapshotCache.setShortModelName(resolved, for: cacheKey)
        return resolved
    }

    private static func bareShortModelName(provider: ModelProvider, model: String, in storage: PokiStorage) -> String {
        if let choice = ModelCatalog.all(provider, storage: storage).first(where: { $0.id == model }) {
            return choice.shortName
        }
        if provider == .custom, let parsed = CustomProviders.parse(model) {
            return ChatModelChoice.stripProviderPrefix(from: parsed.model)
        }
        return ChatModelChoice.stripProviderPrefix(from: model)
    }

    private static func hasAmbiguousShortModelName(
        _ shortName: String,
        for provider: ModelProvider,
        model: String,
        in storage: PokiStorage
    ) -> Bool {
        let needle = shortName.lowercased()
        let selectedCustomID = provider == .custom ? CustomProviders.parse(model)?.provider : nil
        let validCustomIDs = Set(CustomProviders.all(in: storage).filter { $0.primary != nil }.map(\.id))
        for other in ModelProvider.allCases where ModelAccounts.canChat(other) {
            if other == .custom {
                guard !validCustomIDs.isEmpty else { continue }
                for choice in ModelCatalog.available(.custom, storage: storage) {
                    guard let parsed = CustomProviders.parse(choice.id),
                          validCustomIDs.contains(parsed.provider),
                          parsed.provider != selectedCustomID else { continue }
                    if choice.shortName.lowercased() == needle { return true }
                }
            } else if other != provider,
                      ModelCatalog.available(other, storage: storage).contains(where: { $0.shortName.lowercased() == needle }),
                      ModelAccounts.isSetUp(other, storage: storage) {
                return true
            }
        }
        return false
    }

    /// Bumped on every change, so views that read keys can redraw; `changed` is posted too (ask_poki is
    /// listed for outside agents only while a model is set up).
    private static let savedLock = NSLock()
    nonisolated(unsafe) private static var _saved = 0
    static var saved: Int {
        get { savedLock.withLock { _saved } }
        set {
            savedLock.withLock { _saved = newValue }
            SnapshotCache.invalidate()
            if Thread.isMainThread {
                NotificationCenter.default.post(name: changed, object: nil)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: changed, object: nil)
                }
            }
        }
    }
    static let changed = Notification.Name("PokiModelKeysChanged")

    private enum SnapshotCache {
        struct Key: Hashable {
            let service: String
            let defaultsID: ObjectIdentifier
            let saved: Int
            let providerRaw: String?
            let modelRaw: String?
            let customSelected: String?
            let customData: Data?
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var usableKeys: [Key: Bool] = [:]
        nonisolated(unsafe) private static var shortNames: [Key: String] = [:]
        private static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
            forName: ModelKeys.changed,
            object: nil,
            queue: nil
        ) { _ in
            invalidate()
        }

        static func key(for storage: PokiStorage) -> Key {
            _ = observer
            let providerRaw = storage.defaults.string(forKey: "chat.provider")
            let providerKey = providerRaw ?? ModelProvider.anthropic.rawValue
            return Key(
                service: storage.keychainService,
                defaultsID: ObjectIdentifier(storage.defaults),
                saved: ModelKeys.saved,
                providerRaw: providerRaw,
                modelRaw: storage.defaults.string(forKey: "chat.model.\(providerKey)"),
                customSelected: storage.defaults.string(forKey: CustomProviders.selectedKey),
                customData: storage.defaults.data(forKey: CustomProviders.storeKey)
            )
        }

        static func hasUsableKey(for key: Key) -> Bool? {
            lock.withLock { usableKeys[key] }
        }

        static func setHasUsableKey(_ value: Bool, for key: Key) {
            lock.withLock {
                if usableKeys.count > 16 { usableKeys.removeAll(keepingCapacity: true) }
                usableKeys[key] = value
            }
        }

        static func shortModelName(for key: Key) -> String? {
            lock.withLock { shortNames[key] }
        }

        static func setShortModelName(_ value: String, for key: Key) {
            lock.withLock {
                if shortNames.count > 16 { shortNames.removeAll(keepingCapacity: true) }
                shortNames[key] = value
            }
        }

        static func invalidate() {
            lock.withLock {
                usableKeys.removeAll(keepingCapacity: true)
                shortNames.removeAll(keepingCapacity: true)
            }
        }
    }
}

/// The credential pi sends for a provider: the key, or for ChatGPT the signed-in access token, refreshed
/// a minute before it runs out (pi's rule; `expires` is in milliseconds).
enum ModelCredential {
    /// `piProvider` is pi's provider name of the model sent: for a custom provider it names which one.
    static func apiKey(for provider: ModelProvider, piProvider: String? = nil,
                       codexService: String = CodexAccount.defaultService,
                       codexHome: URL = CodexAccount.home,
                       modelKeysService: String = ModelKeys.defaultService) async -> String? {
        // A custom endpoint may need no key; the request still carries one.
        if provider == .custom {
            let custom = piProvider.flatMap { CustomProviders.provider(piProvider: $0) } ?? CustomProviders.current
            return custom.flatMap { CustomProviders.key($0.id) } ?? "none"
        }
        if provider == .chatgpt {
            if piProvider == "openai-codex" { return await ChatGPTAccount.codexAccessToken(service: codexService, home: codexHome) }
            return await ChatGPTAccount.accessToken(service: modelKeysService)
        }
        if provider == .copilot {
            if CopilotAccount.isSignedIn(service: modelKeysService) && !ModelKeys.hasKey(.copilot, service: modelKeysService) {
                return await CopilotAccount.accessToken(service: modelKeysService)
            }
            return ModelKeys.key(.copilot, service: modelKeysService)
        }
        if provider == .gemini {
            if piProvider == "google-antigravity" || piProvider == "google-gemini-cli" {
                return await GeminiAccount.apiCredential(service: modelKeysService)
            }
            if let directKey = ModelKeys.key(.gemini, service: modelKeysService), !GeminiAccount.prefersOAuth() {
                return directKey
            }
            if GeminiAccount.isSignedIn(service: modelKeysService) {
                return await GeminiAccount.apiCredential(service: modelKeysService)
            }
            return ModelKeys.key(.gemini, service: modelKeysService)
        }
        if provider == .anthropic {
            if ClaudeAccount.isSignedIn(service: modelKeysService) && !ModelKeys.hasKey(.anthropic, service: modelKeysService) {
                return await ClaudeAccount.accessToken(service: modelKeysService)
            }
            return ModelKeys.key(.anthropic, service: modelKeysService)
        }
        return ModelKeys.key(provider, service: modelKeysService)
    }
}
