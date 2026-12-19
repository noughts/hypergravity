import Foundation

// MARK: - Models

nonisolated struct GeminiModelPricing: Equatable, Sendable {
    let inputPerMillion: Double
    let cacheReadPerMillion: Double
    let outputPerMillion: Double
    let longContextThreshold: Int?
    let longContextInputPerMillion: Double?
    let longContextCacheReadPerMillion: Double?
    let longContextOutputPerMillion: Double?

    init(
        inputPerMillion: Double,
        cacheReadPerMillion: Double,
        outputPerMillion: Double,
        longContextThreshold: Int? = nil,
        longContextInputPerMillion: Double? = nil,
        longContextCacheReadPerMillion: Double? = nil,
        longContextOutputPerMillion: Double? = nil
    ) {
        self.inputPerMillion = inputPerMillion
        self.cacheReadPerMillion = cacheReadPerMillion
        self.outputPerMillion = outputPerMillion
        self.longContextThreshold = longContextThreshold
        self.longContextInputPerMillion = longContextInputPerMillion
        self.longContextCacheReadPerMillion = longContextCacheReadPerMillion
        self.longContextOutputPerMillion = longContextOutputPerMillion
    }
}

nonisolated struct SessionCostSummary: Equatable, Sendable {
    let mainCostUSD: Double
    let subagentsCostUSD: Double
    let subagentCount: Int
    let hasPricedSteps: Bool
    let hasUnpricedModels: Bool

    var totalCostUSD: Double {
        mainCostUSD + subagentsCostUSD
    }

    var totalCost: ACPCost? {
        hasPricedSteps ? ACPCost(amount: totalCostUSD, currency: "USD") : nil
    }

    var mainCost: ACPCost {
        ACPCost(amount: mainCostUSD, currency: "USD")
    }

    var subagentsCost: ACPCost {
        ACPCost(amount: subagentsCostUSD, currency: "USD")
    }
}

nonisolated struct TranscriptCostContribution: Equatable, Sendable {
    let costUSD: Double
    let stepCount: Int
    let hasPricedSteps: Bool
    let hasUnpricedModels: Bool
    let childTranscriptURLs: [URL]
}

// MARK: - Pricing Table

/// Gemini 3.6 / 3.7 / 3.8 Flash のプロモーション料金終了日（2027-01-01T00:00:00Z）。
private nonisolated let gemini3FlashPromoEndDate = Date(timeIntervalSince1970: 1_798_761_600)

private nonisolated func isPromoDatedGemini3Flash(_ normalizedModel: String) -> Bool {
    normalizedModel.hasPrefix("gemini-3.8-flash")
        || normalizedModel.hasPrefix("gemini-3.7-flash")
        || normalizedModel.hasPrefix("gemini-3.6-flash")
}

/// モデル名を正規化してプレフィックス一致しやすい形にする。
nonisolated func normalizedGeminiModelID(_ rawModelName: String) -> String {
    var normalized = rawModelName
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    for prefix in ["models/", "gemini/"] {
        if normalized.hasPrefix(prefix) {
            normalized.removeFirst(prefix.count)
        }
    }
    return normalized
}

/// Gemini Developer API 公式料金表（Standard Paid tier, USD / 1M tokens）に基づく単価。
/// 出典: https://ai.google.dev/gemini-api/docs/pricing
nonisolated func geminiModelPricing(
    for rawModelName: String,
    at date: Date = Date()
) -> GeminiModelPricing? {
    let model = normalizedGeminiModelID(rawModelName)
    guard !model.isEmpty else { return nil }

    // Gemini 4 family
    if model.hasPrefix("gemini-4-carbon") || model.hasPrefix("gemini-4-argon") {
        return GeminiModelPricing(
            inputPerMillion: 4.00,
            cacheReadPerMillion: 0.20,
            outputPerMillion: 20.00
        )
    }
    if model.hasPrefix("gemini-4-neon") {
        return GeminiModelPricing(
            inputPerMillion: 3.00,
            cacheReadPerMillion: 0.15,
            outputPerMillion: 15.00
        )
    }
    if model.hasPrefix("gemini-4-hydrogen") || model.hasPrefix("gemini-helium") {
        return GeminiModelPricing(
            inputPerMillion: 1.50,
            cacheReadPerMillion: 0.075,
            outputPerMillion: 7.50
        )
    }

    // Gemini 3.x Flash family
    if isPromoDatedGemini3Flash(model) {
        if date < gemini3FlashPromoEndDate {
            return GeminiModelPricing(
                inputPerMillion: 0.75,
                cacheReadPerMillion: 0.075,
                outputPerMillion: 3.75
            )
        }
        return GeminiModelPricing(
            inputPerMillion: 1.50,
            cacheReadPerMillion: 0.15,
            outputPerMillion: 7.50
        )
    }
    if model.hasPrefix("gemini-3.5-flash-lite") {
        return GeminiModelPricing(
            inputPerMillion: 0.30,
            cacheReadPerMillion: 0.03,
            outputPerMillion: 2.50
        )
    }

    // Gemini 3.1 family (check flash-lite before generic flash)
    if model.hasPrefix("gemini-3.1-flash-lite") {
        return GeminiModelPricing(
            inputPerMillion: 0.25,
            cacheReadPerMillion: 0.025,
            outputPerMillion: 1.50
        )
    }
    if model.hasPrefix("gemini-3.1-pro") {
        return GeminiModelPricing(
            inputPerMillion: 2.00,
            cacheReadPerMillion: 0.20,
            outputPerMillion: 12.00,
            longContextThreshold: 200_000,
            longContextInputPerMillion: 4.00,
            longContextCacheReadPerMillion: 0.40,
            longContextOutputPerMillion: 18.00
        )
    }
    if model.hasPrefix("gemini-3-flash") {
        return GeminiModelPricing(
            inputPerMillion: 0.50,
            cacheReadPerMillion: 0.05,
            outputPerMillion: 3.00
        )
    }

    // Gemini 2.5 family (check flash-lite before flash)
    if model.hasPrefix("gemini-2.5-pro") {
        return GeminiModelPricing(
            inputPerMillion: 1.25,
            cacheReadPerMillion: 0.125,
            outputPerMillion: 10.00,
            longContextThreshold: 200_000,
            longContextInputPerMillion: 2.50,
            longContextCacheReadPerMillion: 0.25,
            longContextOutputPerMillion: 15.00
        )
    }
    if model.hasPrefix("gemini-2.5-flash-lite") {
        return GeminiModelPricing(
            inputPerMillion: 0.10,
            cacheReadPerMillion: 0.01,
            outputPerMillion: 0.40
        )
    }
    if model.hasPrefix("gemini-2.5-flash") {
        return GeminiModelPricing(
            inputPerMillion: 0.30,
            cacheReadPerMillion: 0.03,
            outputPerMillion: 2.50
        )
    }

    return nil
}

/// 1 回の PLANNER_RESPONSE ステップのトークン数から USD コストを計算する。
/// `inputTokens` は agy transcript の仕様どおりキャッシュ読み込み分を除いた新規入力トークン数。
nonisolated func stepCostUSD(
    model: String,
    inputTokens: Int,
    cacheReadTokens: Int,
    outputTokens: Int,
    at date: Date = Date()
) -> Double? {
    guard let pricing = geminiModelPricing(for: model, at: date) else {
        return nil
    }
    let nonCachedInput = max(0, inputTokens)
    let cachedRead = max(0, cacheReadTokens)
    let output = max(0, outputTokens)
    let totalPromptTokens = nonCachedInput + cachedRead

    let isLongContext = pricing.longContextThreshold.map { totalPromptTokens > $0 } ?? false

    let inputRate = isLongContext
        ? (pricing.longContextInputPerMillion ?? pricing.inputPerMillion)
        : pricing.inputPerMillion
    let cacheRate = isLongContext
        ? (pricing.longContextCacheReadPerMillion ?? pricing.cacheReadPerMillion)
        : pricing.cacheReadPerMillion
    let outputRate = isLongContext
        ? (pricing.longContextOutputPerMillion ?? pricing.outputPerMillion)
        : pricing.outputPerMillion

    let million = 1_000_000.0
    return (Double(nonCachedInput) * inputRate
        + Double(cachedRead) * cacheRate
        + Double(output) * outputRate) / million
}

// MARK: - Transcript Parsing

private nonisolated struct TranscriptLineRecord: Decodable {
    let type: String?
    let model: String?
    let inputTokens: Int?
    let cacheReadTokens: Int?
    let outputTokens: Int?
    let createdAt: String?
    let content: String?

    enum CodingKeys: String, CodingKey {
        case type
        case model
        case inputTokens = "input_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case outputTokens = "output_tokens"
        case createdAt = "created_at"
        case content
    }
}

private nonisolated func deduplicatedFileURLs(_ candidates: [URL]) -> [URL] {
    var urls: [URL] = []
    var seenPaths: Set<String> = []
    for url in candidates {
        let standardized = url.standardizedFileURL
        if seenPaths.insert(standardized.path).inserted {
            urls.append(standardized)
        }
    }
    return urls
}

/// `invoke_subagent` の出力テキストから、起動されたサブエージェントの `transcript.jsonl` URL を抽出する。
nonisolated func extractChildTranscriptURLs(
    from content: String,
    brainDirectoryURL: URL
) -> [URL] {
    guard content.contains("Created the following subagent:") else {
        return []
    }

    let logURIURLs = content
        .matches(of: #/"logAbsoluteUri"\s*:\s*"([^"]+)"/#)
        .compactMap { match -> URL? in
            guard let url = URL(string: String(match.output.1)), url.isFileURL else {
                return nil
            }
            return url
        }
    if !logURIURLs.isEmpty {
        return deduplicatedFileURLs(logURIURLs)
    }

    // `logAbsoluteUri` が無い場合でも `conversationId` から解決する。
    let fallbackURLs = content
        .matches(of: #/"conversationId"\s*:\s*"([0-9a-fA-F-]+)"/#)
        .map { match in
            agyTranscriptFileURL(
                sessionId: String(match.output.1),
                brainDirectoryURL: brainDirectoryURL
            )
        }
    return deduplicatedFileURLs(fallbackURLs)
}

/// 1 ファイル分の `transcript.jsonl` テキストを解析し、コストと子サブエージェントのログ URL を返す。
nonisolated func parseTranscriptCostContribution(
    from text: String,
    brainDirectoryURL: URL,
    fallbackDate: Date = Date()
) -> TranscriptCostContribution {
    let decoder = JSONDecoder()
    var totalCost = 0.0
    var stepCount = 0
    var hasPricedSteps = false
    var hasUnpricedModels = false
    var childURLs: [URL] = []
    var seenChildPaths: Set<String> = []

    text.enumerateLines { line, _ in
        let isPlannerResponse = line.contains("PLANNER_RESPONSE")
        let isSubagentCreation = line.contains("Created the following subagent:")
        guard isPlannerResponse || isSubagentCreation else {
            return
        }

        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let record = try? decoder.decode(TranscriptLineRecord.self, from: data) else {
            return
        }

        if isPlannerResponse, record.type == "PLANNER_RESPONSE", let model = record.model, !model.isEmpty {
            let normalized = normalizedGeminiModelID(model)
            let stepDate: Date = if isPromoDatedGemini3Flash(normalized) {
                record.createdAt.flatMap(parseISO8601Date) ?? fallbackDate
            } else {
                fallbackDate
            }
            stepCount += 1
            if let cost = stepCostUSD(
                model: model,
                inputTokens: record.inputTokens ?? 0,
                cacheReadTokens: record.cacheReadTokens ?? 0,
                outputTokens: record.outputTokens ?? 0,
                at: stepDate
            ) {
                totalCost += cost
                hasPricedSteps = true
            } else {
                hasUnpricedModels = true
            }
        }

        if isSubagentCreation, let content = record.content {
            for childURL in extractChildTranscriptURLs(
                from: content,
                brainDirectoryURL: brainDirectoryURL
            ) {
                if seenChildPaths.insert(childURL.path).inserted {
                    childURLs.append(childURL)
                }
            }
        }
    }

    return TranscriptCostContribution(
        costUSD: totalCost,
        stepCount: stepCount,
        hasPricedSteps: hasPricedSteps,
        hasUnpricedModels: hasUnpricedModels,
        childTranscriptURLs: childURLs
    )
}

// MARK: - File System I/O Boundary

/// agy のデフォルト brain ディレクトリ（`~/.gemini/antigravity-cli/brain`）。
nonisolated func defaultAgyBrainDirectoryURL(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
) -> URL {
    homeDirectory
        .appendingPathComponent(".gemini", isDirectory: true)
        .appendingPathComponent("antigravity-cli", isDirectory: true)
        .appendingPathComponent("brain", isDirectory: true)
}

/// 指定セッションの `transcript.jsonl` のパス。
nonisolated func agyTranscriptFileURL(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> URL {
    brainDirectoryURL
        .appendingPathComponent(sessionId, isDirectory: true)
        .appendingPathComponent(".system_generated", isDirectory: true)
        .appendingPathComponent("logs", isDirectory: true)
        .appendingPathComponent("transcript.jsonl", isDirectory: false)
}

nonisolated struct SessionCostFileStamp: Equatable, Sendable {
    let path: String
    let modificationDate: Date?
    let fileSize: Int64?
}

nonisolated struct SessionCostPollStamp: Equatable, Sendable {
    let files: [SessionCostFileStamp]
}

private nonisolated func sessionCostFileStamp(atPath path: String) -> SessionCostFileStamp {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    return SessionCostFileStamp(
        path: path,
        modificationDate: attributes?[.modificationDate] as? Date,
        fileSize: (attributes?[.size] as? NSNumber)?.int64Value
    )
}

/// セッションおよびサブエージェントの `transcript.jsonl` 更新スタンプを確認し、変化があれば再集計して返す（副作用: ファイル I/O）。
/// 変化がない場合は `nil`（更新不要）を返す。
nonisolated func aggregateSessionCostIfChanged(
    sessionId: String,
    previousStamp: SessionCostPollStamp?,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL(),
    fallbackDate: Date = Date()
) -> (summary: SessionCostSummary?, stamp: SessionCostPollStamp)? {
    let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedId.isEmpty else { return nil }

    if let previousStamp,
       !previousStamp.files.isEmpty,
       previousStamp.files.allSatisfy({ sessionCostFileStamp(atPath: $0.path) == $0 }) {
        return nil
    }

    let rootURL = agyTranscriptFileURL(
        sessionId: trimmedId,
        brainDirectoryURL: brainDirectoryURL
    ).standardizedFileURL

    var stamps: [SessionCostFileStamp] = [sessionCostFileStamp(atPath: rootURL.path)]

    guard let rootText = try? String(contentsOf: rootURL, encoding: .utf8) else {
        return (summary: nil, stamp: SessionCostPollStamp(files: stamps))
    }

    let rootContribution = parseTranscriptCostContribution(
        from: rootText,
        brainDirectoryURL: brainDirectoryURL,
        fallbackDate: fallbackDate
    )

    var visitedPaths: Set<String> = [rootURL.path]
    var queue: [URL] = rootContribution.childTranscriptURLs.filter {
        visitedPaths.insert($0.standardizedFileURL.path).inserted
    }

    var subagentsCostUSD = 0.0
    var subagentCount = 0
    var totalStepCount = rootContribution.stepCount
    var hasPricedSteps = rootContribution.hasPricedSteps
    var hasUnpricedModels = rootContribution.hasUnpricedModels

    var queueIndex = 0
    while queueIndex < queue.count {
        guard !Task.isCancelled else { return nil }
        let childURL = queue[queueIndex]
        queueIndex += 1

        stamps.append(sessionCostFileStamp(atPath: childURL.path))

        guard let childText = try? String(contentsOf: childURL, encoding: .utf8) else {
            continue
        }

        let contribution = parseTranscriptCostContribution(
            from: childText,
            brainDirectoryURL: brainDirectoryURL,
            fallbackDate: fallbackDate
        )
        subagentCount += 1
        subagentsCostUSD += contribution.costUSD
        totalStepCount += contribution.stepCount
        hasPricedSteps = hasPricedSteps || contribution.hasPricedSteps
        hasUnpricedModels = hasUnpricedModels || contribution.hasUnpricedModels

        for grandChildURL in contribution.childTranscriptURLs {
            let standardized = grandChildURL.standardizedFileURL
            if visitedPaths.insert(standardized.path).inserted {
                queue.append(standardized)
            }
        }
    }

    let stamp = SessionCostPollStamp(files: stamps)
    guard totalStepCount > 0 else {
        return (summary: nil, stamp: stamp)
    }

    let summary = SessionCostSummary(
        mainCostUSD: rootContribution.costUSD,
        subagentsCostUSD: subagentsCostUSD,
        subagentCount: subagentCount,
        hasPricedSteps: hasPricedSteps,
        hasUnpricedModels: hasUnpricedModels
    )
    return (summary: summary, stamp: stamp)
}

/// 親セッションとその配下の全サブエージェント（再帰的）の `transcript.jsonl` を読み取り、
/// セッション全体の累積コストを集計する。親の transcript が存在しない場合は `nil` を返す。
nonisolated func aggregateSessionCost(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL(),
    fallbackDate: Date = Date()
) -> SessionCostSummary? {
    aggregateSessionCostIfChanged(
        sessionId: sessionId,
        previousStamp: nil,
        brainDirectoryURL: brainDirectoryURL,
        fallbackDate: fallbackDate
    )?.summary
}
