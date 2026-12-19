import Foundation
import PiSwiftAI

/// Unified resilient transport for both Google Antigravity / Gemini CLI OAuth (`.googleGeminiCli`)
/// and direct Google AI Studio API keys (`.googleGenerativeAI`).
///
/// Fixes all root-cause Gemini failures on iOS:
/// 1. Sanitizes every tool schema (`$schema`, `$defs`, `additionalProperties`, missing leaf `type`,
///    0-parameter tools, open `do.actions.items` objects) and downgrades strict `VALIDATED` mode to
///    `AUTO` so neither `v1internal` nor `v1beta` ever rejects tool declarations with HTTP 400.
/// 2. Routes Antigravity OAuth to `https://cloudcode-pa.googleapis.com` FIRST (where `cloudaicompanionProject`
///    is provisioned) before failing over across secondary endpoints and fallback Gemini model IDs on ANY error.
/// 3. Automatically force-refreshes and re-provisions OAuth credentials on HTTP 401/403/project errors.
enum OrbitGeminiTransport {
    private static let strippedMetaKeys: Set<String> = [
        "$schema", "$defs", "definitions", "$id", "$ref", "$comment",
        "additionalProperties", "unevaluatedProperties", "strict",
        "examples", "default", "propertyNames", "patternProperties",
    ]

    /// Recursively cleans a JSON Schema object into a Gemini/CloudCode-compatible schema.
    nonisolated static func cleanGeminiSchema(
        _ raw: Any,
        insidePropertiesMap: Bool = false,
        isRootObject: Bool = false
    ) -> Any {
        if let list = raw as? [Any] {
            return list.map { cleanGeminiSchema($0, insidePropertiesMap: false, isRootObject: false) }
        }
        guard let dict = raw as? [String: Any] else {
            return raw
        }
        if insidePropertiesMap {
            var mappedProps: [String: Any] = [:]
            for (propName, propSchema) in dict {
                mappedProps[propName] = cleanGeminiSchema(propSchema, insidePropertiesMap: false, isRootObject: false)
            }
            return mappedProps
        }

        var out: [String: Any] = [:]
        for (key, val) in dict {
            if strippedMetaKeys.contains(key) { continue }
            if key == "properties", let props = val as? [String: Any] {
                out["properties"] = cleanGeminiSchema(props, insidePropertiesMap: true, isRootObject: false)
            } else if key == "const" {
                if dict["enum"] == nil {
                    out["enum"] = [val]
                }
            } else if key == "type" {
                if let typeStr = val as? String {
                    out["type"] = typeStr
                } else if let typeArr = val as? [Any] {
                    let strings = typeArr.compactMap { $0 as? String }
                    if let primary = strings.first(where: { $0.lowercased() != "null" }) {
                        out["type"] = primary
                        if strings.contains(where: { $0.lowercased() == "null" }) {
                            out["nullable"] = true
                        }
                    } else {
                        out["type"] = "string"
                    }
                }
            } else if key == "anyOf" || key == "oneOf" {
                if let branches = val as? [[String: Any]] {
                    let nonNull = branches.filter { ($0["type"] as? String)?.lowercased() != "null" }
                    if nonNull.count == 1, let single = nonNull.first {
                        let cleanedSingle = cleanGeminiSchema(single, insidePropertiesMap: false, isRootObject: false) as? [String: Any] ?? [:]
                        for (sk, sv) in cleanedSingle where out[sk] == nil {
                            out[sk] = sv
                        }
                        if nonNull.count < branches.count {
                            out["nullable"] = true
                        }
                    } else if !nonNull.isEmpty {
                        out["anyOf"] = nonNull.map { cleanGeminiSchema($0, insidePropertiesMap: false, isRootObject: false) }
                    }
                }
            } else {
                out[key] = cleanGeminiSchema(val, insidePropertiesMap: false, isRootObject: false)
            }
        }

        if out["type"] == nil && out["anyOf"] == nil {
            if out["properties"] != nil || isRootObject {
                out["type"] = "object"
            } else if out["items"] != nil {
                out["type"] = "array"
            } else {
                // Leaf property with only `description` or `enum` (e.g. `do.app`) defaults to `"string"`, never empty `"object"`!
                out["type"] = "string"
            }
        }

        // Ensure `required` only lists keys actually present in `properties`
        if let req = out["required"] as? [String] {
            if let props = out["properties"] as? [String: Any], !props.isEmpty {
                let validReq = req.filter { props[$0] != nil }
                if validReq.isEmpty {
                    out.removeValue(forKey: "required")
                } else {
                    out["required"] = validReq
                }
            } else {
                out.removeValue(forKey: "required")
            }
        }

        return out
    }

    /// Returns true if a schema tree contains any nested `"type": "object"` with missing/empty `"properties"`
    /// (such as `do.properties.actions.items = {"type": "object"}`), which requires `parametersJsonSchema` on Gemini.
    nonisolated static func containsOpenEmptyObject(_ raw: Any, isRoot: Bool = true) -> Bool {
        if let list = raw as? [Any] {
            return list.contains { containsOpenEmptyObject($0, isRoot: false) }
        }
        guard let dict = raw as? [String: Any] else { return false }
        let typeStr = (dict["type"] as? String)?.lowercased()
        if !isRoot, typeStr == "object" {
            let props = dict["properties"] as? [String: Any]
            if props == nil || props?.isEmpty == true {
                return true
            }
        }
        if let props = dict["properties"] as? [String: Any] {
            for (_, v) in props where containsOpenEmptyObject(v, isRoot: false) {
                return true
            }
        }
        if let items = dict["items"], containsOpenEmptyObject(items, isRoot: false) {
            return true
        }
        if let anyOf = dict["anyOf"] as? [Any], anyOf.contains(where: { containsOpenEmptyObject($0, isRoot: false) }) {
            return true
        }
        return false
    }

    nonisolated private static func sanitizeInnerRequest(_ inner: inout [String: Any], modelID: String, isCloudCode: Bool) {
        let lowerModel = modelID.lowercased()
        let isClaude = lowerModel.hasPrefix("claude-")

        // 1. Normalize `tools[*].functionDeclarations[*]`
        if var tools = inner["tools"] as? [[String: Any]] {
            for tIdx in tools.indices {
                guard var decls = tools[tIdx]["functionDeclarations"] as? [[String: Any]] else { continue }
                for dIdx in decls.indices {
                    var decl = decls[dIdx]
                    let rawJsonSchema = decl.removeValue(forKey: "parametersJsonSchema")
                    let rawParams = decl.removeValue(forKey: "parameters")
                    if let schemaDict = (rawJsonSchema ?? rawParams) as? [String: Any],
                       let cleaned = cleanGeminiSchema(schemaDict, isRootObject: true) as? [String: Any] {
                        let topProps = cleaned["properties"] as? [String: Any]
                        let isZeroArg = (topProps == nil || topProps?.isEmpty == true) && cleaned["anyOf"] == nil
                        if isClaude {
                            if isZeroArg {
                                decl["parameters"] = ["type": "object", "properties": [String: Any]()]
                            } else {
                                decl["parameters"] = cleaned
                            }
                        } else if !isZeroArg {
                            // On Gemini (`v1beta` & `v1internal`):
                            // - 0-arg tools (`status`, `hide_live_activity`) omit `parameters` completely.
                            // - Open-object tools (`do` with `actions.items = {type: "object"}`) use `parametersJsonSchema`
                            //   (`google.protobuf.Value`), avoiding `Schema` proto's non-empty OBJECT properties rule.
                            // - Standard structured tools (`look`, `report_plan`, `finish_task`, etc.) use `parameters`.
                            if !isCloudCode && containsOpenEmptyObject(cleaned, isRoot: true) {
                                decl["parametersJsonSchema"] = cleaned
                            } else {
                                decl["parameters"] = cleaned
                            }
                        }
                    }
                    decls[dIdx] = decl
                }
                tools[tIdx]["functionDeclarations"] = decls
            }
            inner["tools"] = tools
        }

        // 2. Replace strict `VALIDATED` functionCallingConfig mode with `AUTO` so open-object tools (`do`) work
        if var toolConfig = inner["toolConfig"] as? [String: Any],
           var fc = toolConfig["functionCallingConfig"] as? [String: Any] {
            if (fc["mode"] as? String)?.uppercased() == "VALIDATED" {
                fc["mode"] = "AUTO"
                toolConfig["functionCallingConfig"] = fc
                inner["toolConfig"] = toolConfig
            }
        }

        // 3. Guard `thinkingConfig` for Gemini 3+ and non-thinking models
        if var genConfig = inner["generationConfig"] as? [String: Any],
           var thinking = genConfig["thinkingConfig"] as? [String: Any] {
            if lowerModel.contains("gemini-3") {
                if let budget = thinking["thinkingBudget"] as? Int, budget == 0 {
                    thinking.removeValue(forKey: "thinkingBudget")
                    thinking["thinkingLevel"] = lowerModel.contains("pro") ? "LOW" : "MINIMAL"
                    genConfig["thinkingConfig"] = thinking
                    inner["generationConfig"] = genConfig
                }
            } else if isClaude || lowerModel.contains("gpt-oss") {
                if !lowerModel.contains("thinking") {
                    genConfig.removeValue(forKey: "thinkingConfig")
                    inner["generationConfig"] = genConfig
                }
            }
        }
    }

    nonisolated static func sanitizePayloadSnapshot(_ snapshot: PayloadSnapshot, modelID: String, isCloudCode: Bool) -> PayloadSnapshot {
        guard let data = snapshot.json.data(using: .utf8),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return snapshot
        }
        let cloudWrapped = isCloudCode || (root["request"] is [String: Any])
        if cloudWrapped {
            if var req = root["request"] as? [String: Any] {
                sanitizeInnerRequest(&req, modelID: modelID, isCloudCode: true)
                root["request"] = req
            }
        } else {
            sanitizeInnerRequest(&root, modelID: modelID, isCloudCode: false)
        }
        guard let outData = try? JSONSerialization.data(withJSONObject: root) else {
            return snapshot
        }
        return PayloadSnapshot(json: String(decoding: outData, as: UTF8.self))
    }

    nonisolated private static func candidateModels(for modelID: String, isOAuth: Bool) -> [String] {
        let lower = modelID.lowercased()
        var list: [String] = [modelID]
        if isOAuth {
            if lower == "gemini-3-flash" {
                list.append(contentsOf: ["gemini-3-flash-preview", "gemini-2.5-flash"])
            } else if lower == "gemini-3-flash-preview" {
                list.append(contentsOf: ["gemini-3-flash", "gemini-2.5-flash"])
            } else if lower.contains("gemini-3") && lower.contains("pro") {
                list.append(contentsOf: ["gemini-2.5-pro", "gemini-2.5-flash"])
            } else if lower.hasPrefix("gemini-") && lower != "gemini-2.5-flash" {
                list.append("gemini-2.5-flash")
            }
        } else {
            if lower == "gemini-3-flash" || lower == "gemini-3-flash-preview" {
                list = ["gemini-3-flash-preview", "gemini-2.5-flash"]
            } else if lower.contains("gemini-3") && lower.contains("pro") {
                list = ["gemini-2.5-pro", "gemini-2.5-flash"]
            } else if lower != "gemini-2.5-flash" {
                list.append("gemini-2.5-flash")
            }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    nonisolated private static func shouldFallbackOnError(_ message: String) -> Bool {
        let lower = message.lowercased()
        if lower.contains("aborted") || lower.contains("cancelled") { return false }
        return true
    }

    static func complete(
        model: Model,
        context: Context,
        options: SimpleStreamOptions
    ) async throws -> AssistantMessage {
        let s = try stream(model: model, context: context, options: options)
        return await s.result()
    }

    static func stream(
        model: Model,
        context: Context,
        options: SimpleStreamOptions
    ) throws -> AssistantMessageEventStream {
        let isCloudCode = (model.api == .googleGeminiCli)
        let transcript = normalizeContext(context)
        let outer = AssistantMessageEventStream()

        Task {
            let models = candidateModels(for: model.id, isOAuth: isCloudCode)
            let endpoints: [String]
            if isCloudCode {
                let preferred = await MainActor.run { GeminiAccount.resolvedBaseURL() }
                let ordered = [preferred] + GeminiAccount.antigravityEndpoints
                var seen = Set<String>()
                endpoints = ordered.filter { !$0.isEmpty && seen.insert($0).inserted }
            } else {
                let base = model.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                endpoints = [base.isEmpty ? "https://generativelanguage.googleapis.com/v1beta" : base]
            }

            var currentApiKey = options.apiKey
            var didRefreshOAuth = false
            var lastErrorEvent: AssistantMessageEvent?

            var attempts: [(endpoint: String, modelID: String)] = []
            // Try production endpoint across candidate models FIRST, then secondary endpoints
            if let primaryEndpoint = endpoints.first {
                for mID in models {
                    attempts.append((primaryEndpoint, mID))
                }
            }
            for ep in endpoints.dropFirst() {
                for mID in models.prefix(2) {
                    attempts.append((ep, mID))
                }
            }
            let maxAttempts = min(attempts.count, isCloudCode ? 5 : 2)

            for idx in 0..<maxAttempts {
                if options.signal?.isCancelled == true {
                    break
                }
                let pair = attempts[idx]
                let attemptModel = Model(
                    id: pair.modelID,
                    name: model.name,
                    api: model.api,
                    provider: model.provider,
                    baseUrl: pair.endpoint,
                    reasoning: GeminiAccount.modelSupportsThinking(pair.modelID),
                    input: model.input,
                    cost: model.cost,
                    contextWindow: model.contextWindow,
                    maxTokens: model.maxTokens,
                    headers: model.headers,
                    compat: model.compat,
                    thinkingLevelMap: GeminiAccount.thinkingLevelMap(for: pair.modelID) ?? model.thinkingLevelMap,
                    inputLimits: model.inputLimits
                )

                var attemptOptions = options
                attemptOptions.apiKey = currentApiKey
                attemptOptions.maxRetries = isCloudCode ? 0 : 1
                let previousOnPayload = options.onPayload
                let activeModelID = pair.modelID
                attemptOptions.onPayload = { snapshot in
                    let base = try await previousOnPayload?(snapshot) ?? snapshot
                    return Self.sanitizePayloadSnapshot(base, modelID: activeModelID, isCloudCode: isCloudCode)
                }

                let innerStream: AssistantMessageEventStream
                if isCloudCode {
                    attemptOptions.httpClient = nil
                    innerStream = streamSimpleGoogleGeminiCli(
                        model: attemptModel,
                        context: transcript,
                        options: attemptOptions
                    )
                } else {
                    do {
                        innerStream = try streamGeminiWithRetry(
                            model: attemptModel,
                            context: context,
                            options: attemptOptions
                        )
                    } catch {
                        let errMsg = AssistantMessage(
                            content: [],
                            api: model.api,
                            provider: model.provider,
                            model: model.id,
                            usage: Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0),
                            stopReason: .error,
                            errorMessage: error.localizedDescription
                        )
                        lastErrorEvent = .error(reason: .error, error: errMsg)
                        continue
                    }
                }

                var committedToOuter = false
                var bufferedStart: AssistantMessageEvent?
                var failedBeforeCommit: AssistantMessage?

                for await event in innerStream {
                    switch event {
                    case .start:
                        if !committedToOuter {
                            bufferedStart = event
                        } else {
                            outer.push(event)
                        }
                    case .textStart, .textDelta, .textEnd,
                         .thinkingStart, .thinkingDelta, .thinkingEnd,
                         .toolCallStart, .toolCallDelta, .toolCallEnd:
                        if !committedToOuter {
                            committedToOuter = true
                            if isCloudCode {
                                await MainActor.run { GeminiAccount.setResolvedBaseURL(pair.endpoint) }
                            }
                            if let start = bufferedStart {
                                outer.push(start)
                                bufferedStart = nil
                            }
                        }
                        outer.push(event)
                    case .done:
                        if !committedToOuter {
                            committedToOuter = true
                            if isCloudCode {
                                await MainActor.run { GeminiAccount.setResolvedBaseURL(pair.endpoint) }
                            }
                            if let start = bufferedStart {
                                outer.push(start)
                                bufferedStart = nil
                            }
                        }
                        outer.push(event)
                        outer.end()
                        return
                    case .error(_, let errMessage):
                        if committedToOuter {
                            outer.push(event)
                            outer.end()
                            return
                        }
                        failedBeforeCommit = errMessage
                        lastErrorEvent = event
                    }
                }

                if committedToOuter {
                    outer.end()
                    return
                }

                let errText = failedBeforeCommit?.errorMessage ?? ""
                await MainActor.run { AppLog.shared.add("gemini", "attempt \(idx + 1)/\(maxAttempts) (\(pair.modelID) @ \(pair.endpoint)) failed: \(errText.prefix(180))") }

                if isCloudCode, !didRefreshOAuth,
                   (errText.contains("401") || errText.contains("403") || errText.contains("400")
                    || errText.lowercased().contains("unauthenticated")
                    || errText.lowercased().contains("project")
                    || errText.lowercased().contains("permission")) {
                    didRefreshOAuth = true
                    if let refreshed = await GeminiAccount.forceRefreshAndProvision() {
                        currentApiKey = refreshed
                    }
                }

                if !shouldFallbackOnError(errText) {
                    break
                }
            }

            if let lastErrorEvent {
                outer.push(lastErrorEvent)
            } else {
                let fallbackErr = AssistantMessage(
                    content: [],
                    api: model.api,
                    provider: model.provider,
                    model: model.id,
                    usage: Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0),
                    stopReason: options.signal?.isCancelled == true ? .aborted : .error,
                    errorMessage: "تعذّر الاتصال بخدمة Gemini حالياً. تأكد من الاتصال بالإنترنت أو حدّث تسجيل دخول الحساب."
                )
                outer.push(.error(reason: fallbackErr.stopReason, error: fallbackErr))
            }
            outer.end()
        }

        return outer
    }
}
