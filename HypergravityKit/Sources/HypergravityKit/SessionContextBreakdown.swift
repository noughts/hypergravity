import Foundation

// `transcript_full.jsonl`（未生成時は `transcript.jsonl`）からコンテキスト使用量のカテゴリ別概算内訳を算出する。
// パースと按分計算は純粋関数に分離し、ファイル I/O は境界関数に限定する。

// MARK: - Models

nonisolated enum ContextBreakdownCategory: String, CaseIterable, Equatable, Sendable, Identifiable {
    case systemAndTools
    case toolCalls
    case agentResponses
    case userMessages

    var id: String { rawValue }
}

nonisolated struct ContextBreakdownSegment: Equatable, Sendable, Identifiable {
    let category: ContextBreakdownCategory
    let tokens: Int

    var id: ContextBreakdownCategory { category }
}

nonisolated struct SessionContextBreakdown: Equatable, Sendable {
    let totalUsedTokens: Int
    let contextWindowSize: Int
    let segments: [ContextBreakdownSegment]
    let compactionCount: Int
    let lastTurnUsage: ACPPromptUsage?

    var freeTokens: Int {
        max(0, contextWindowSize - totalUsedTokens)
    }

    func tokens(for category: ContextBreakdownCategory) -> Int {
        segments.first(where: { $0.category == category })?.tokens ?? 0
    }

    /// 全体（使用中トークン）に対するこのカテゴリの比率（0.0...1.0）。
    func shareOfUsed(for category: ContextBreakdownCategory) -> Double {
        guard totalUsedTokens > 0 else { return 0 }
        return min(max(Double(tokens(for: category)) / Double(totalUsedTokens), 0), 1)
    }

    /// コンテキストウィンドウ全体に対するこのカテゴリの比率（0.0...1.0）。
    func shareOfWindow(for category: ContextBreakdownCategory) -> Double {
        guard contextWindowSize > 0 else { return 0 }
        return min(max(Double(tokens(for: category)) / Double(contextWindowSize), 0), 1)
    }
}

// MARK: - Private Decodable Records

private nonisolated struct ContextTranscriptToolCallRecord: Decodable {
    let name: String?
    let args: JSONValue?
}

private nonisolated struct ContextTranscriptLineRecord: Decodable {
    let type: String?
    let content: String?
    let thinking: String?
    let error: String?
    let toolCalls: [ContextTranscriptToolCallRecord]?
    let inputTokens: Int?
    let cacheReadTokens: Int?
    let outputTokens: Int?

    private enum CodingKeys: String, CodingKey {
        case type
        case content
        case thinking
        case error
        case toolCalls = "tool_calls"
        case inputTokens = "input_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case outputTokens = "output_tokens"
    }
}

// MARK: - Pure Functions

/// UTF-8 バイト数から概算トークン数を見積もる。英語・コード・日本語の混在テキストで扱いやすい係数を使う。
nonisolated func estimatedTextTokens(_ text: String?) -> Int {
    guard let text, !text.isEmpty else { return 0 }
    return max(1, Int((Double(text.utf8.count) / 3.8).rounded()))
}

private nonisolated func estimatedJSONBytes(_ value: JSONValue) -> Int {
    switch value {
    case .null:
        return 4
    case .bool(let flag):
        return flag ? 4 : 5
    case .number(let number):
        return String(number).utf8.count
    case .string(let text):
        return text.utf8.count + 2
    case .array(let items):
        return 2 + items.reduce(0) { $0 + estimatedJSONBytes($1) + 1 }
    case .object(let dict):
        return 2 + dict.reduce(0) { partial, entry in
            partial + entry.key.utf8.count + estimatedJSONBytes(entry.value) + 4
        }
    }
}

private nonisolated func estimatedToolCallsTokens(_ toolCalls: [ContextTranscriptToolCallRecord]?) -> Int {
    guard let toolCalls, !toolCalls.isEmpty else { return 0 }
    var bytes = 0
    for call in toolCalls {
        if let name = call.name {
            bytes += name.utf8.count + 4
        }
        if let args = call.args {
            bytes += estimatedJSONBytes(args)
        }
    }
    guard bytes > 0 else { return 0 }
    return max(1, Int((Double(bytes) / 3.8).rounded()))
}

private nonisolated func lastTurnUsage(from records: [ContextTranscriptLineRecord]) -> ACPPromptUsage? {
    var inputTokens = 0
    var cachedReadTokens: Int?
    var outputTokens = 0
    var hasTokens = false

    for record in records.reversed() {
        if record.type == "USER_INPUT", hasTokens {
            break
        }
        guard record.type == "PLANNER_RESPONSE",
              record.inputTokens != nil || record.cacheReadTokens != nil || record.outputTokens != nil else {
            continue
        }
        inputTokens += max(record.inputTokens ?? 0, 0)
        if let cachedRead = record.cacheReadTokens {
            cachedReadTokens = (cachedReadTokens ?? 0) + max(cachedRead, 0)
        }
        outputTokens += max(record.outputTokens ?? 0, 0)
        hasTokens = true
    }

    guard hasTokens else { return nil }
    return ACPPromptUsage(
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        cachedReadTokens: cachedReadTokens,
        totalTokens: inputTokens + (cachedReadTokens ?? 0) + outputTokens
    )
}

/// `transcript_full.jsonl`（または `transcript.jsonl`）のテキストと ACP の `usage` から
/// コンテキスト使用量のカテゴリ別概算内訳を計算する。
nonisolated func parseSessionContextBreakdown(
    from text: String,
    reportedUsage: ACPUsage?
) -> SessionContextBreakdown? {
    let decoder = JSONDecoder()
    var records: [ContextTranscriptLineRecord] = []

    text.enumerateLines { line, _ in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let record = try? decoder.decode(ContextTranscriptLineRecord.self, from: data) else {
            return
        }
        records.append(record)
    }

    guard !records.isEmpty else { return nil }

    var firstTotalInput: Int?
    var preFirstConversationTokens = 0
    var runningPreFirstTokens = 0
    var previousTotalInput = 0
    var activeStartIndex = 0
    var compactionCount = 0
    var lastObservedUsedTokens = 0

    for (index, record) in records.enumerated() {
        switch record.type {
        case "PLANNER_RESPONSE":
            let totalInput = max(record.inputTokens ?? 0, 0) + max(record.cacheReadTokens ?? 0, 0)
            let outputTokens = max(record.outputTokens ?? 0, 0)
            if totalInput > 0 {
                if firstTotalInput == nil {
                    firstTotalInput = totalInput
                    preFirstConversationTokens = runningPreFirstTokens
                }
                if previousTotalInput > 0,
                   Double(totalInput) < Double(previousTotalInput) * 0.75,
                   (previousTotalInput - totalInput) > 10_000 {
                    activeStartIndex = index
                    compactionCount += 1
                }
                previousTotalInput = totalInput
                lastObservedUsedTokens = totalInput + outputTokens
            }
        case "USER_INPUT":
            if firstTotalInput == nil {
                runningPreFirstTokens += estimatedTextTokens(record.content)
            }
        case "SYSTEM_MESSAGE", "ERROR_MESSAGE":
            if firstTotalInput == nil {
                runningPreFirstTokens += estimatedTextTokens(record.content) + estimatedTextTokens(record.error)
            }
        default:
            break
        }
    }

    let reportedUsed = reportedUsage?.used ?? 0
    let totalUsedTokens = reportedUsed > 0 ? reportedUsed : lastObservedUsedTokens
    guard totalUsedTokens > 0 else { return nil }

    let contextWindowSize = reportedUsage?.size ?? 0
    let rawSystemBaseline = max(0, (firstTotalInput ?? 0) - preFirstConversationTokens)
    let systemBaseline = min(rawSystemBaseline, totalUsedTokens)

    var userWeight = 0
    var agentWeight = 0
    var toolWeight = 0
    var systemMessageWeight = 0

    for record in records[activeStartIndex...] {
        switch record.type {
        case "USER_INPUT":
            userWeight += estimatedTextTokens(record.content)
        case "PLANNER_RESPONSE":
            agentWeight += estimatedTextTokens(record.content) + estimatedTextTokens(record.thinking)
            toolWeight += estimatedToolCallsTokens(record.toolCalls)
        case "GENERIC":
            toolWeight += estimatedTextTokens(record.content) + estimatedTextTokens(record.error)
        case "SYSTEM_MESSAGE", "ERROR_MESSAGE":
            systemMessageWeight += estimatedTextTokens(record.content) + estimatedTextTokens(record.error)
        default:
            break
        }
    }

    let conversationBudget = max(0, totalUsedTokens - systemBaseline)
    let totalWeight = userWeight + agentWeight + toolWeight + systemMessageWeight

    let userTokens: Int
    let agentTokens: Int
    let toolTokens: Int
    let systemMessageTokens: Int

    if totalWeight > 0 && conversationBudget > 0 {
        let scaledUser = Int((Double(conversationBudget) * Double(userWeight) / Double(totalWeight)).rounded())
        let scaledAgent = Int((Double(conversationBudget) * Double(agentWeight) / Double(totalWeight)).rounded())
        let scaledTool = Int((Double(conversationBudget) * Double(toolWeight) / Double(totalWeight)).rounded())

        userTokens = min(scaledUser, conversationBudget)
        let afterUser = max(0, conversationBudget - userTokens)
        agentTokens = min(scaledAgent, afterUser)
        let afterAgent = max(0, afterUser - agentTokens)
        toolTokens = min(scaledTool, afterAgent)
        systemMessageTokens = max(0, afterAgent - toolTokens)
    } else {
        userTokens = 0
        agentTokens = 0
        toolTokens = 0
        systemMessageTokens = conversationBudget
    }

    let systemAndToolsTokens = systemBaseline + systemMessageTokens

    let segments = [
        ContextBreakdownSegment(category: .systemAndTools, tokens: systemAndToolsTokens),
        ContextBreakdownSegment(category: .toolCalls, tokens: toolTokens),
        ContextBreakdownSegment(category: .agentResponses, tokens: agentTokens),
        ContextBreakdownSegment(category: .userMessages, tokens: userTokens),
    ]

    return SessionContextBreakdown(
        totalUsedTokens: totalUsedTokens,
        contextWindowSize: contextWindowSize,
        segments: segments,
        compactionCount: compactionCount,
        lastTurnUsage: lastTurnUsage(from: records)
    )
}

// MARK: - File System I/O Boundary

/// 指定セッションの `transcript_full.jsonl` のパス。
nonisolated func agyTranscriptFullFileURL(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> URL {
    brainDirectoryURL
        .appendingPathComponent(sessionId, isDirectory: true)
        .appendingPathComponent(".system_generated", isDirectory: true)
        .appendingPathComponent("logs", isDirectory: true)
        .appendingPathComponent("transcript_full.jsonl", isDirectory: false)
}

nonisolated struct SessionContextBreakdownFileStamp: Equatable, Sendable {
    let modificationDate: Date?
    let fileSize: Int64?
}

nonisolated struct SessionContextBreakdownPollStamp: Equatable, Sendable {
    let sourcePath: String?
    let fileStamp: SessionContextBreakdownFileStamp
    let reportedUsage: ACPUsage?
}

private nonisolated func contextBreakdownFileStamp(at url: URL) -> SessionContextBreakdownFileStamp {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return SessionContextBreakdownFileStamp(
        modificationDate: attributes?[.modificationDate] as? Date,
        fileSize: (attributes?[.size] as? NSNumber)?.int64Value
    )
}

/// `transcript_full.jsonl` / `transcript.jsonl` の更新スタンプを確認し、変化があれば再計算して返す（副作用: ファイル I/O）。
/// 変化がない場合は `nil`（更新不要）を返す。
nonisolated func loadSessionContextBreakdownIfChanged(
    sessionId: String,
    reportedUsage: ACPUsage?,
    previousStamp: SessionContextBreakdownPollStamp?,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> (breakdown: SessionContextBreakdown?, stamp: SessionContextBreakdownPollStamp)? {
    let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedId.isEmpty else { return nil }

    let fullURL = agyTranscriptFullFileURL(
        sessionId: trimmedId,
        brainDirectoryURL: brainDirectoryURL
    )
    let fullStamp = contextBreakdownFileStamp(at: fullURL)

    let targetURL: URL?
    let activeStamp: SessionContextBreakdownFileStamp
    if fullStamp.modificationDate != nil {
        targetURL = fullURL
        activeStamp = fullStamp
    } else {
        let compactURL = agyTranscriptFileURL(
            sessionId: trimmedId,
            brainDirectoryURL: brainDirectoryURL
        )
        let compactStamp = contextBreakdownFileStamp(at: compactURL)
        if compactStamp.modificationDate != nil {
            targetURL = compactURL
            activeStamp = compactStamp
        } else {
            targetURL = nil
            activeStamp = compactStamp
        }
    }

    let stamp = SessionContextBreakdownPollStamp(
        sourcePath: targetURL?.path,
        fileStamp: activeStamp,
        reportedUsage: reportedUsage
    )
    if let previousStamp, previousStamp == stamp {
        return nil
    }

    guard let targetURL,
          let text = try? String(contentsOf: targetURL, encoding: .utf8) else {
        return (breakdown: nil, stamp: stamp)
    }

    return (
        breakdown: parseSessionContextBreakdown(from: text, reportedUsage: reportedUsage),
        stamp: stamp
    )
}

/// 副作用: 指定セッションの `transcript_full.jsonl`（無ければ `transcript.jsonl`）を読み込み、
/// コンテキスト使用量のカテゴリ別概算内訳を返す。
nonisolated func loadSessionContextBreakdown(
    sessionId: String,
    reportedUsage: ACPUsage?,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> SessionContextBreakdown? {
    loadSessionContextBreakdownIfChanged(
        sessionId: sessionId,
        reportedUsage: reportedUsage,
        previousStamp: nil,
        brainDirectoryURL: brainDirectoryURL
    )?.breakdown
}
