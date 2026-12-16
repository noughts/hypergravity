import Foundation

// サブエージェントの `transcript.jsonl` を読み取り、実行中のアクティビティと最終更新時刻を提供する。
// パースと対応づけは純粋関数に分離し、ファイル I/O は境界関数に限定する。

nonisolated struct SubagentToolCallSummary: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let detail: String?
}

nonisolated struct SubagentTranscriptStep: Equatable, Sendable, Identifiable {
    let stepIndex: Int
    let createdAt: Date?
    let thinkingTitle: String?
    let thinkingBody: String?
    let toolCalls: [SubagentToolCallSummary]
    let message: String?

    var id: Int { stepIndex }
}

nonisolated struct SubagentTranscriptSnapshot: Equatable, Sendable {
    let steps: [SubagentTranscriptStep]
    let totalStepCount: Int
    let lastUpdatedAt: Date?
    let model: String?
}

nonisolated struct SubagentTranscriptFileStamp: Equatable, Sendable {
    let modificationDate: Date?
    let fileSize: Int64?
}

/// サブエージェントの最終更新からこの秒数以上経過したら停滞（オレンジ）とみなす。
nonisolated let subagentActivityStaleThreshold: TimeInterval = 60

nonisolated enum SubagentActivityFreshness: Equatable, Sendable {
    case active
    case stale
    case unknown
}

/// サブエージェントの最終更新時刻からアクティビティの鮮度を判定する。
nonisolated func subagentActivityFreshness(
    lastUpdatedAt: Date?,
    now: Date
) -> SubagentActivityFreshness {
    guard let lastUpdatedAt else { return .unknown }
    return now.timeIntervalSince(lastUpdatedAt) >= subagentActivityStaleThreshold ? .stale : .active
}

// MARK: - Private Decodable Records

private nonisolated struct SubagentTranscriptToolCallRecord: Decodable {
    let name: String?
    let args: [String: String]?
}

private nonisolated struct SubagentTranscriptMetadataRecord: Decodable {
    let createdAt: String?
    let model: String?

    private enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case model
    }
}

private nonisolated struct SubagentTranscriptLineRecord: Decodable {
    let stepIndex: Int?
    let type: String?
    let createdAt: String?
    let model: String?
    let thinking: String?
    let content: String?
    let toolCalls: [SubagentTranscriptToolCallRecord]?

    private enum CodingKeys: String, CodingKey {
        case stepIndex = "step_index"
        case type
        case createdAt = "created_at"
        case model
        case thinking
        case content
        case toolCalls = "tool_calls"
    }
}

// MARK: - Pure Functions

/// 対象 `AgySubagentInvocation` に対応するサブエージェントの `transcript.jsonl` URL を解決する。
/// 1. `invocation.outputText` に直接出力があればそれを使う。
/// 2. 無ければ親セッションの `transcript.jsonl`（最後の `USER_INPUT` 以降）から対応する起動結果を探す。
nonisolated func resolveSubagentTranscriptURL(
    for invocation: AgySubagentInvocation,
    among invocations: [AgySubagentInvocation],
    parentTranscriptText: String?,
    brainDirectoryURL: URL
) -> URL? {
    if let direct = directSubagentTranscriptURL(for: invocation, brainDirectoryURL: brainDirectoryURL) {
        return direct
    }

    guard let parentTranscriptText, !parentTranscriptText.isEmpty else {
        return nil
    }

    let paired = extractCurrentTurnSubagentURLs(
        fromParentTranscript: parentTranscriptText,
        brainDirectoryURL: brainDirectoryURL
    )
    return resolveSubagentTranscriptURL(
        for: invocation,
        among: invocations,
        paired: paired
    )
}

/// 複数の `AgySubagentInvocation` に対応する `transcript.jsonl` URL をまとめて解決する。
nonisolated func resolveSubagentTranscriptURLs(
    for invocations: [AgySubagentInvocation],
    parentTranscriptText: String?,
    brainDirectoryURL: URL
) -> [String: URL] {
    var result: [String: URL] = [:]
    var unresolved: [AgySubagentInvocation] = []

    for invocation in invocations {
        if let direct = directSubagentTranscriptURL(for: invocation, brainDirectoryURL: brainDirectoryURL) {
            result[invocation.id] = direct
        } else {
            unresolved.append(invocation)
        }
    }

    guard !unresolved.isEmpty,
          let parentTranscriptText,
          !parentTranscriptText.isEmpty else {
        return result
    }

    let paired = extractCurrentTurnSubagentURLs(
        fromParentTranscript: parentTranscriptText,
        brainDirectoryURL: brainDirectoryURL
    )
    guard !paired.isEmpty else {
        return result
    }

    for invocation in unresolved {
        if let url = resolveSubagentTranscriptURL(for: invocation, among: invocations, paired: paired) {
            result[invocation.id] = url
        }
    }

    return result
}

private nonisolated func directSubagentTranscriptURL(
    for invocation: AgySubagentInvocation,
    brainDirectoryURL: URL
) -> URL? {
    guard let outputText = invocation.outputText else { return nil }
    return extractChildTranscriptURLs(
        from: outputText,
        brainDirectoryURL: brainDirectoryURL
    ).first
}

private nonisolated func resolveSubagentTranscriptURL(
    for invocation: AgySubagentInvocation,
    among invocations: [AgySubagentInvocation],
    paired: [ParentSubagentPairing]
) -> URL? {
    guard !paired.isEmpty else {
        return nil
    }

    let targetIndex = invocations.firstIndex(where: { $0.id == invocation.id })
    let targetOccurrence: Int
    if let targetIndex {
        targetOccurrence = invocations[..<targetIndex].count {
            $0.role == invocation.role && $0.typeName == invocation.typeName
        }
    } else {
        targetOccurrence = 0
    }

    let matchingKeyURLs = paired.filter {
        $0.role == invocation.role && $0.typeName == invocation.typeName
    }
    if targetOccurrence < matchingKeyURLs.count {
        return matchingKeyURLs[targetOccurrence].url
    }

    if let targetIndex, targetIndex < paired.count {
        return paired[targetIndex].url
    }

    return nil
}

private nonisolated struct ParentSubagentPairing {
    let role: String
    let typeName: String
    let url: URL
}

private nonisolated func extractCurrentTurnSubagentURLs(
    fromParentTranscript text: String,
    brainDirectoryURL: URL
) -> [ParentSubagentPairing] {
    let decoder = JSONDecoder()
    var pendingInvocations: [(role: String, typeName: String)] = []
    var pairings: [ParentSubagentPairing] = []

    text.enumerateLines { line, _ in
        let isUserInput = line.contains("\"USER_INPUT\"")
        let isPlannerInvoke = line.contains("\"PLANNER_RESPONSE\"") && line.contains("\"invoke_subagent\"")
        let isSubagentCreation = line.contains("Created the following subagent:")
        guard isUserInput || isPlannerInvoke || isSubagentCreation else {
            return
        }

        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let record = try? decoder.decode(SubagentTranscriptLineRecord.self, from: data) else {
            return
        }

        if record.type == "USER_INPUT" {
            pendingInvocations.removeAll()
            pairings.removeAll()
            return
        }

        if record.type == "PLANNER_RESPONSE", let toolCalls = record.toolCalls {
            for call in toolCalls where call.name == "invoke_subagent" {
                let role = decodeTranscriptArgString(call.args?["Role"], decoder: decoder) ?? ""
                let typeName = decodeTranscriptArgString(call.args?["TypeName"], decoder: decoder) ?? ""
                pendingInvocations.append((role: role, typeName: typeName))
            }
            return
        }

        if record.type == "GENERIC",
           let content = record.content,
           let url = extractChildTranscriptURLs(from: content, brainDirectoryURL: brainDirectoryURL).first {
            let meta = pendingInvocations.isEmpty
                ? (role: "", typeName: "")
                : pendingInvocations.removeFirst()
            pairings.append(ParentSubagentPairing(role: meta.role, typeName: meta.typeName, url: url))
        }
    }

    return pairings
}

/// サブエージェントの `transcript.jsonl` テキストを解析し、スナップショットを返す。
nonisolated func parseSubagentTranscript(
    from text: String,
    fileModificationDate: Date? = nil
) -> SubagentTranscriptSnapshot {
    let decoder = JSONDecoder()
    let standardISO = Date.ISO8601FormatStyle()
    let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    var steps: [SubagentTranscriptStep] = []
    var totalStepCount = 0
    var latestStepDate: Date?
    var latestModel: String?

    text.enumerateLines { line, _ in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8) else {
            return
        }

        let isPlannerResponse = trimmed.contains("\"PLANNER_RESPONSE\"")
        if !isPlannerResponse {
            guard let meta = try? decoder.decode(SubagentTranscriptMetadataRecord.self, from: data) else {
                return
            }
            totalStepCount += 1
            if let stepDate = parseTranscriptDate(meta.createdAt, standard: standardISO, fractional: fractionalISO) {
                latestStepDate = latestStepDate.map { max($0, stepDate) } ?? stepDate
            }
            if let model = meta.model, !model.isEmpty {
                latestModel = model
            }
            return
        }

        guard let record = try? decoder.decode(SubagentTranscriptLineRecord.self, from: data) else {
            return
        }

        totalStepCount += 1

        let stepDate = parseTranscriptDate(record.createdAt, standard: standardISO, fractional: fractionalISO)
        if let stepDate {
            latestStepDate = latestStepDate.map { max($0, stepDate) } ?? stepDate
        }

        if let model = record.model, !model.isEmpty {
            latestModel = model
        }

        guard record.type == "PLANNER_RESPONSE" else {
            return
        }

        let stepIndex = record.stepIndex ?? (totalStepCount - 1)
        let (thinkingTitle, thinkingBody) = splitThinkingHeading(record.thinking)
        let toolCalls = (record.toolCalls ?? []).enumerated().compactMap { index, call -> SubagentToolCallSummary? in
            guard let name = call.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                return nil
            }
            return SubagentToolCallSummary(
                id: "\(stepIndex)-\(index)-\(name)",
                name: name,
                detail: summarizeToolCallArgs(call.args, decoder: decoder)
            )
        }
        let message = trimmedNonEmpty(record.content)

        guard thinkingTitle != nil || thinkingBody != nil || !toolCalls.isEmpty || message != nil else {
            return
        }

        steps.append(
            SubagentTranscriptStep(
                stepIndex: stepIndex,
                createdAt: stepDate,
                thinkingTitle: thinkingTitle,
                thinkingBody: thinkingBody,
                toolCalls: toolCalls,
                message: message
            )
        )
    }

    let lastUpdatedAt = [latestStepDate, fileModificationDate].compactMap(\.self).max()

    return SubagentTranscriptSnapshot(
        steps: steps,
        totalStepCount: totalStepCount,
        lastUpdatedAt: lastUpdatedAt,
        model: latestModel
    )
}

private nonisolated func parseTranscriptDate(
    _ raw: String?,
    standard: Date.ISO8601FormatStyle,
    fractional: Date.ISO8601FormatStyle
) -> Date? {
    guard let raw, !raw.isEmpty else { return nil }
    return (try? standard.parse(raw)) ?? (try? fractional.parse(raw))
}

/// 思考テキストの先頭が `**見出し**` であれば見出しと本文に分離する。
nonisolated func splitThinkingHeading(_ raw: String?) -> (title: String?, body: String?) {
    guard let trimmed = trimmedNonEmpty(raw) else {
        return (nil, nil)
    }

    let lines = trimmed.components(separatedBy: .newlines)
    guard let firstLine = lines.first,
          let title = extractThinkingHeading(firstLine) else {
        return (nil, trimmed)
    }

    let rest = lines.dropFirst()
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return (
        title,
        rest.isEmpty ? nil : rest
    )
}

/// `transcript.jsonl` の `tool_calls.args` は JSON エンコードされた文字列で入ることがあるためデコードする。
nonisolated func decodeTranscriptArgString(
    _ raw: String?,
    decoder: JSONDecoder = JSONDecoder()
) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.hasPrefix("\""),
       let data = trimmed.data(using: .utf8),
       let decoded = try? decoder.decode(String.self, from: data) {
        return decoded
    }
    return trimmed
}

private nonisolated func summarizeToolCallArgs(
    _ args: [String: String]?,
    decoder: JSONDecoder
) -> String? {
    guard let args, !args.isEmpty else { return nil }

    let preferredKeys = [
        "toolSummary",
        "Path",
        "CommandLine",
        "Role",
        "Query",
        "query",
        "Recipient",
        "Action"
    ]

    for key in preferredKeys {
        guard let value = decodeTranscriptArgString(args[key], decoder: decoder),
              let cleaned = trimmedNonEmpty(value) else {
            continue
        }
        if key == "Path" {
            let filename = URL(fileURLWithPath: cleaned).lastPathComponent
            return filename.isEmpty ? cleaned : filename
        }
        return firstLineCompact(cleaned, maxLength: 80)
    }

    return nil
}

private nonisolated func trimmedNonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

private nonisolated func firstLineCompact(_ value: String, maxLength: Int) -> String {
    let firstLine = value
        .components(separatedBy: .newlines)
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? value
    if firstLine.count <= maxLength {
        return firstLine
    }
    return String(firstLine.prefix(maxLength - 1)) + "…"
}

/// 最終更新時刻からの相対経過時間を短いラベルで返す（例: `Just now`, `12s ago`, `3m ago`）。
nonisolated func subagentLastUpdatedRelativeText(
    since date: Date,
    now: Date,
    locale: Locale = .current
) -> String {
    let elapsed = max(0, Int(now.timeIntervalSince(date)))
    if elapsed < 5 {
        return String(localized: "Just now", locale: locale)
    }
    if elapsed < 60 {
        return String(localized: "\(elapsed)s ago", locale: locale)
    }
    let minutes = elapsed / 60
    if minutes < 60 {
        return String(localized: "\(minutes)m ago", locale: locale)
    }
    let hours = minutes / 60
    return String(localized: "\(hours)h ago", locale: locale)
}

// MARK: - File System I/O Boundary

/// 対象サブエージェントの `transcript.jsonl` URL をファイルシステム経由で解決する。
nonisolated func resolveSubagentTranscriptURLFromDisk(
    for invocation: AgySubagentInvocation,
    among invocations: [AgySubagentInvocation],
    parentSessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> URL? {
    if let outputText = invocation.outputText,
       let direct = extractChildTranscriptURLs(
           from: outputText,
           brainDirectoryURL: brainDirectoryURL
       ).first {
        return direct
    }

    let parentURL = agyTranscriptFileURL(
        sessionId: parentSessionId,
        brainDirectoryURL: brainDirectoryURL
    )
    let parentText = try? String(contentsOf: parentURL, encoding: .utf8)
    return resolveSubagentTranscriptURL(
        for: invocation,
        among: invocations,
        parentTranscriptText: parentText,
        brainDirectoryURL: brainDirectoryURL
    )
}

/// 指定した `transcript.jsonl` の変更スタンプを取得し、前回から変化があれば読み直してスナップショットを返す。
/// 変化がない場合は `nil`（更新不要）を返す。
nonisolated func loadSubagentTranscriptSnapshotIfChanged(
    at transcriptURL: URL,
    previousStamp: SubagentTranscriptFileStamp?
) -> (snapshot: SubagentTranscriptSnapshot, stamp: SubagentTranscriptFileStamp)? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: transcriptURL.path)
    let modDate = attributes?[.modificationDate] as? Date
    let fileSize = (attributes?[.size] as? NSNumber)?.int64Value
    let stamp = SubagentTranscriptFileStamp(modificationDate: modDate, fileSize: fileSize)

    if let previousStamp, previousStamp == stamp {
        return nil
    }

    let childText = (try? String(contentsOf: transcriptURL, encoding: .utf8)) ?? ""
    let snapshot = parseSubagentTranscript(
        from: childText,
        fileModificationDate: modDate
    )
    return (snapshot: snapshot, stamp: stamp)
}

/// 対象サブエージェント群の `transcript.jsonl` URL を必要に応じて解決し、各ファイルの最終更新時刻を返す。
/// すでに URL が判明しているサブエージェントについては親トランスクリプトの再読込を行わず、`stat` のみで更新時刻を取得する。
/// 親トランスクリプトのファイルスタンプが前回から変化していない場合も再読込をスキップする。
nonisolated func loadSubagentLastUpdatedDatesFromDisk(
    for invocations: [AgySubagentInvocation],
    parentSessionId: String,
    knownURLs: [String: URL],
    previousParentStamp: SubagentTranscriptFileStamp? = nil,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> (urls: [String: URL], lastUpdatedAt: [String: Date], parentStamp: SubagentTranscriptFileStamp?) {
    var urls = knownURLs
    var parentStamp = previousParentStamp
    let fileManager = FileManager.default

    for invocation in invocations where urls[invocation.id] == nil {
        if let direct = directSubagentTranscriptURL(for: invocation, brainDirectoryURL: brainDirectoryURL) {
            urls[invocation.id] = direct
        }
    }

    let hasUnresolved = invocations.contains { urls[$0.id] == nil }
    if hasUnresolved {
        let parentURL = agyTranscriptFileURL(
            sessionId: parentSessionId,
            brainDirectoryURL: brainDirectoryURL
        )
        let parentAttributes = try? fileManager.attributesOfItem(atPath: parentURL.path)
        let currentParentStamp = SubagentTranscriptFileStamp(
            modificationDate: parentAttributes?[.modificationDate] as? Date,
            fileSize: (parentAttributes?[.size] as? NSNumber)?.int64Value
        )

        if previousParentStamp == nil || previousParentStamp != currentParentStamp {
            parentStamp = currentParentStamp
            if let parentText = try? String(contentsOf: parentURL, encoding: .utf8), !parentText.isEmpty {
                let paired = extractCurrentTurnSubagentURLs(
                    fromParentTranscript: parentText,
                    brainDirectoryURL: brainDirectoryURL
                )
                for invocation in invocations where urls[invocation.id] == nil {
                    if let url = resolveSubagentTranscriptURL(for: invocation, among: invocations, paired: paired) {
                        urls[invocation.id] = url
                    }
                }
            }
        }
    }

    var lastUpdatedAt: [String: Date] = [:]
    for invocation in invocations {
        guard let url = urls[invocation.id],
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let modDate = attributes[.modificationDate] as? Date else {
            continue
        }
        lastUpdatedAt[invocation.id] = modDate
    }

    return (urls: urls, lastUpdatedAt: lastUpdatedAt, parentStamp: parentStamp)
}
