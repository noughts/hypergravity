import Foundation
import UniformTypeIdentifiers

nonisolated enum TimelineItem: Identifiable, Equatable, Sendable {
    case userMessage(id: String, text: String, images: [ACPImageContent] = [], timestamp: Date? = nil)
    case agentMessage(id: String, text: String, timestamp: Date? = nil)
    case agentThought(id: String, text: String, timestamp: Date? = nil)
    case toolCall(ToolCallState, timestamp: Date? = nil)
    case plan(id: String, entries: [PlanEntry], timestamp: Date? = nil)
    case error(id: String, text: String, timestamp: Date? = nil)

    var id: String {
        switch self {
        case .userMessage(let id, _, _, _): return id
        case .agentMessage(let id, _, _): return id
        case .agentThought(let id, _, _): return id
        case .toolCall(let state, _): return "tool-\(state.toolCallId)"
        case .plan(let id, _, _): return id
        case .error(let id, _, _): return id
        }
    }

    var timestamp: Date? {
        switch self {
        case .userMessage(_, _, _, let timestamp),
             .agentMessage(_, _, let timestamp),
             .agentThought(_, _, let timestamp),
             .toolCall(_, let timestamp),
             .plan(_, _, let timestamp),
             .error(_, _, let timestamp):
            return timestamp
        }
    }
}

nonisolated struct ActivePromptMetrics: Equatable, Sendable {
    let sentAt: Date
    let firstTokenAt: Date?

    var timeToFirstToken: TimeInterval? {
        firstTokenAt.map { max(0, $0.timeIntervalSince(sentAt)) }
    }
}

nonisolated struct ResponseMetricsSample: Equatable, Sendable {
    let timeToFirstToken: TimeInterval?
    let outputTokens: Int?
    let generationDuration: TimeInterval?

    var tokensPerSecond: Double? {
        guard let outputTokens, outputTokens > 0,
              let generationDuration, generationDuration > 0 else {
            return nil
        }
        return Double(outputTokens) / generationDuration
    }
}

nonisolated struct SessionResponseMetrics: Equatable, Sendable {
    let activePrompt: ActivePromptMetrics?
    let samples: [ResponseMetricsSample]

    init(activePrompt: ActivePromptMetrics? = nil, samples: [ResponseMetricsSample] = []) {
        self.activePrompt = activePrompt
        self.samples = samples
    }

    var responseCount: Int {
        samples.count
    }

    /// 完了済みターンと進行中ターン（最初のトークン到着済み）の TTFT 平均。
    var averageTimeToFirstToken: TimeInterval? {
        var values = samples.compactMap(\.timeToFirstToken)
        if let activeTTFT = activePrompt?.timeToFirstToken {
            values.append(activeTTFT)
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    var latestTimeToFirstToken: TimeInterval? {
        activePrompt?.timeToFirstToken ?? samples.reversed().compactMap(\.timeToFirstToken).first
    }

    /// セッション全体の加重平均 TPS（総出力トークン数 / 総生成時間）。
    var averageTokensPerSecond: Double? {
        var totalTokens = 0
        var totalDuration: TimeInterval = 0
        for sample in samples {
            guard let tokens = sample.outputTokens, tokens > 0,
                  let duration = sample.generationDuration, duration > 0 else {
                continue
            }
            totalTokens += tokens
            totalDuration += duration
        }
        guard totalTokens > 0, totalDuration > 0 else { return nil }
        return Double(totalTokens) / totalDuration
    }

    var latestTokensPerSecond: Double? {
        samples.reversed().compactMap(\.tokensPerSecond).first
    }

    var hasAnyMetrics: Bool {
        averageTimeToFirstToken != nil || averageTokensPerSecond != nil
    }
}

nonisolated struct SessionState: Equatable, Sendable {
    let sessionId: String
    let cwd: String
    let additionalDirectories: [String]
    let title: String
    let updatedAt: String?
    let timeline: [TimelineItem]
    let configOptions: [ACPConfigOption]
    let availableCommands: [ACPSlashCommand]
    let usage: ACPUsage?
    let responseMetrics: SessionResponseMetrics
    let pendingPermissions: [ACPPermissionRequest]
    let pendingElicitations: [ACPElicitationRequest]
    let isRunning: Bool
    let errorMessage: String?
    let gitBranch: String?
    let isWorktree: Bool

    init(
        sessionId: String,
        cwd: String,
        additionalDirectories: [String] = [],
        title: String = String(localized: "New Conversation"),
        updatedAt: String? = nil,
        timeline: [TimelineItem] = [],
        configOptions: [ACPConfigOption] = [],
        availableCommands: [ACPSlashCommand] = [],
        usage: ACPUsage? = nil,
        responseMetrics: SessionResponseMetrics = SessionResponseMetrics(),
        pendingPermissions: [ACPPermissionRequest] = [],
        pendingElicitations: [ACPElicitationRequest] = [],
        isRunning: Bool = false,
        errorMessage: String? = nil,
        gitBranch: String? = nil,
        isWorktree: Bool = false
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.additionalDirectories = additionalDirectories
        self.title = title
        self.updatedAt = updatedAt
        self.timeline = timeline
        self.configOptions = configOptions
        self.availableCommands = availableCommands
        self.usage = usage
        self.responseMetrics = responseMetrics
        self.pendingPermissions = pendingPermissions
        self.pendingElicitations = pendingElicitations
        self.isRunning = isRunning
        self.errorMessage = errorMessage
        self.gitBranch = gitBranch
        self.isWorktree = isWorktree
    }

    func updating(
        additionalDirectories: [String]? = nil,
        title: String? = nil,
        updatedAt: String?? = nil,
        timeline: [TimelineItem]? = nil,
        configOptions: [ACPConfigOption]? = nil,
        availableCommands: [ACPSlashCommand]? = nil,
        usage: ACPUsage?? = nil,
        responseMetrics: SessionResponseMetrics? = nil,
        pendingPermissions: [ACPPermissionRequest]? = nil,
        pendingElicitations: [ACPElicitationRequest]? = nil,
        isRunning: Bool? = nil,
        errorMessage: String?? = nil,
        gitBranch: String?? = nil,
        isWorktree: Bool? = nil
    ) -> SessionState {
        SessionState(
            sessionId: sessionId,
            cwd: cwd,
            additionalDirectories: additionalDirectories ?? self.additionalDirectories,
            title: title ?? self.title,
            updatedAt: updatedAt ?? self.updatedAt,
            timeline: timeline ?? self.timeline,
            configOptions: configOptions ?? self.configOptions,
            availableCommands: availableCommands ?? self.availableCommands,
            usage: usage ?? self.usage,
            responseMetrics: responseMetrics ?? self.responseMetrics,
            pendingPermissions: pendingPermissions ?? self.pendingPermissions,
            pendingElicitations: pendingElicitations ?? self.pendingElicitations,
            isRunning: isRunning ?? self.isRunning,
            errorMessage: errorMessage ?? self.errorMessage,
            gitBranch: gitBranch ?? self.gitBranch,
            isWorktree: isWorktree ?? self.isWorktree
        )
    }
}

nonisolated func shouldLoadSession(
    sessionId: String,
    loadedSessions: [String: SessionState],
    loadingSessionIds: Set<String>
) -> Bool {
    loadedSessions[sessionId] == nil && !loadingSessionIds.contains(sessionId)
}

/// `session/list` の結果と、このクライアントで新規作成済みだがまだ `session/list` に載っていないセッションを統合する。
/// `session/list` に現れたセッションは `remainingPendingIds` から取り除き、ACP 側の情報を優先する。
nonisolated func reconcileSessionSummaries(
    listed: [ACPSessionSummary],
    pendingIds: [String],
    loadedSessions: [String: SessionState],
    deletedIds: Set<String>
) -> (sessions: [ACPSessionSummary], remainingPendingIds: [String]) {
    let filteredListed = listed.filter { !deletedIds.contains($0.sessionId) }
    let listedIds = Set(filteredListed.map(\.sessionId))

    var seenPending = Set<String>()
    var remainingPendingIds: [String] = []
    var prepended: [ACPSessionSummary] = []

    for sessionId in pendingIds {
        guard !deletedIds.contains(sessionId),
              !listedIds.contains(sessionId),
              seenPending.insert(sessionId).inserted,
              let state = loadedSessions[sessionId] else {
            continue
        }
        remainingPendingIds.append(sessionId)
        prepended.append(
            ACPSessionSummary(
                sessionId: state.sessionId,
                cwd: state.cwd,
                title: state.title,
                updatedAt: state.updatedAt,
                additionalDirectories: state.additionalDirectories
            )
        )
    }

    return (sessions: prepended + filteredListed, remainingPendingIds: remainingPendingIds)
}

/// `session_info_update` で受け取ったタイトルや更新日時をセッション一覧へ反映する。
/// まだ一覧に存在せず `loadedSession` がある（かつ削除済みでない）場合は先頭に追加する。
nonisolated func applySessionInfoUpdateToSummaries(
    sessionId: String,
    title: String?,
    updatedAt: String? = nil,
    to sessions: [ACPSessionSummary],
    loadedSession: SessionState?,
    deletedIds: Set<String>
) -> [ACPSessionSummary] {
    guard !deletedIds.contains(sessionId) else {
        return sessions
    }
    let normalizedTitle: String? = title.flatMap {
        $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
    }
    guard normalizedTitle != nil || updatedAt != nil else {
        return sessions
    }

    if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
        let old = sessions[idx]
        var updated = sessions
        updated[idx] = ACPSessionSummary(
            sessionId: old.sessionId,
            cwd: old.cwd,
            title: normalizedTitle ?? old.title,
            updatedAt: updatedAt ?? old.updatedAt,
            additionalDirectories: old.additionalDirectories
        )
        return updated
    }

    guard let loadedSession else {
        return sessions
    }
    let summary = ACPSessionSummary(
        sessionId: loadedSession.sessionId,
        cwd: loadedSession.cwd,
        title: normalizedTitle ?? loadedSession.title,
        updatedAt: updatedAt ?? loadedSession.updatedAt,
        additionalDirectories: loadedSession.additionalDirectories
    )
    return [summary] + sessions
}

nonisolated func appendPermissionRequest(
    _ request: ACPPermissionRequest,
    to state: SessionState
) -> SessionState {
    if state.pendingPermissions.contains(where: { $0.id == request.id }) {
        return state
    }
    return state.updating(pendingPermissions: state.pendingPermissions + [request])
}

nonisolated func removePermissionRequest(
    id: String,
    from state: SessionState
) -> SessionState {
    state.updating(pendingPermissions: state.pendingPermissions.filter { $0.id != id })
}

nonisolated func applySessionUpdate(
    _ update: ACPSessionUpdate,
    to state: SessionState,
    receivedAt: Date? = nil
) -> SessionState {
    var timeline = state.timeline
    var title = state.title
    var updatedAt = state.updatedAt
    var configOptions = state.configOptions
    var availableCommands = state.availableCommands
    var usage = state.usage

    switch update {
    case .userMessageChunk(let block):
        switch block {
        case .text(let chunk):
            guard !chunk.isEmpty else { return state }
            if case .userMessage(let id, let existingText, let existingImages, let timestamp) = timeline.last {
                timeline[timeline.count - 1] = .userMessage(
                    id: id,
                    text: existingText + chunk,
                    images: existingImages,
                    timestamp: timestamp
                )
            } else {
                timeline.append(.userMessage(id: "user-\(timeline.count)", text: chunk, images: [], timestamp: receivedAt))
            }
        case .image(let image):
            if case .userMessage(let id, let existingText, let existingImages, let timestamp) = timeline.last {
                timeline[timeline.count - 1] = .userMessage(
                    id: id,
                    text: existingText,
                    images: existingImages + [image],
                    timestamp: timestamp
                )
            } else {
                timeline.append(.userMessage(id: "user-\(timeline.count)", text: "", images: [image], timestamp: receivedAt))
            }
        }

    case .agentMessageChunk(let chunk):
        guard !chunk.isEmpty else { return state }
        if case .agentMessage(let id, let existing, let timestamp) = timeline.last {
            timeline[timeline.count - 1] = .agentMessage(id: id, text: existing + chunk, timestamp: timestamp)
        } else {
            timeline.append(.agentMessage(id: "agent-\(timeline.count)", text: chunk, timestamp: receivedAt))
        }

    case .agentThoughtChunk(let chunk):
        // agy は思考を1セクションずつ1チャンクで送るため、連結せずチャンクごとに1ブロックにする。
        guard !chunk.isEmpty else { return state }
        timeline.append(.agentThought(id: "thought-\(timeline.count)", text: chunk, timestamp: receivedAt))

    case .toolCall(let incoming), .toolCallUpdate(let incoming):
        if let index = timeline.firstIndex(where: { item in
            if case .toolCall(let existing, _) = item {
                return existing.toolCallId == incoming.toolCallId
            }
            return false
        }) {
            if case .toolCall(let existing, let existingTimestamp) = timeline[index] {
                let merged = ToolCallState(
                    toolCallId: incoming.toolCallId,
                    name: incoming.name.isEmpty ? existing.name : incoming.name,
                    title: incoming.title.isEmpty ? existing.title : incoming.title,
                    kind: incoming.kind ?? existing.kind,
                    status: incoming.status,
                    locations: incoming.locations.isEmpty ? existing.locations : incoming.locations,
                    diffs: incoming.diffs.isEmpty ? existing.diffs : incoming.diffs,
                    images: incoming.images.isEmpty ? existing.images : incoming.images,
                    rawInput: incoming.rawInput ?? existing.rawInput,
                    outputText: incoming.outputText ?? existing.outputText
                )
                timeline[index] = .toolCall(merged, timestamp: existingTimestamp ?? receivedAt)
            }
        } else {
            timeline.append(.toolCall(incoming, timestamp: receivedAt))
        }

    case .configOptionUpdate(let options):
        if !options.isEmpty {
            configOptions = options
        }

    case .availableCommandsUpdate(let commands):
        availableCommands = commands

    case .usageUpdate(let newUsage):
        usage = newUsage

    case .sessionInfoUpdate(let newTitle, let newUpdatedAt):
        if let newTitle, !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = newTitle
        }
        if let newUpdatedAt, !newUpdatedAt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updatedAt = newUpdatedAt
        }

    case .currentModeUpdate(let modeId):
        configOptions = configOptions.map { option in
            guard option.id == "mode" else { return option }
            return ACPConfigOption(
                id: option.id,
                name: option.name,
                category: option.category,
                type: option.type,
                currentValue: modeId,
                options: option.options
            )
        }

    case .plan(let entries):
        guard !entries.isEmpty else { return state }
        if let index = timeline.lastIndex(where: {
            if case .plan = $0 { return true }
            return false
        }) {
            let existingTimestamp = timeline[index].timestamp
            timeline[index] = .plan(id: timeline[index].id, entries: entries, timestamp: existingTimestamp ?? receivedAt)
        } else {
            timeline.append(.plan(id: "plan-\(timeline.count)", entries: entries, timestamp: receivedAt))
        }

    case .ignored:
        return state
    }

    let responseMetrics = recordFirstTokenIfNeeded(update, receivedAt: receivedAt, in: state.responseMetrics)

    return SessionState(
        sessionId: state.sessionId,
        cwd: state.cwd,
        additionalDirectories: state.additionalDirectories,
        title: title,
        updatedAt: updatedAt,
        timeline: timeline,
        configOptions: configOptions,
        availableCommands: availableCommands,
        usage: usage,
        responseMetrics: responseMetrics,
        pendingPermissions: state.pendingPermissions,
        pendingElicitations: state.pendingElicitations,
        isRunning: state.isRunning,
        errorMessage: state.errorMessage,
        gitBranch: state.gitBranch,
        isWorktree: state.isWorktree
    )
}

nonisolated func beginPromptMetrics(
    in state: SessionState,
    sentAt: Date
) -> SessionState {
    let nextMetrics = SessionResponseMetrics(
        activePrompt: ActivePromptMetrics(sentAt: sentAt, firstTokenAt: nil),
        samples: state.responseMetrics.samples
    )
    return state.updating(responseMetrics: nextMetrics)
}

nonisolated func recordFirstTokenIfNeeded(
    _ update: ACPSessionUpdate,
    receivedAt: Date?,
    in metrics: SessionResponseMetrics
) -> SessionResponseMetrics {
    guard let receivedAt,
          let active = metrics.activePrompt,
          active.firstTokenAt == nil,
          isFirstTokenSessionUpdate(update) else {
        return metrics
    }
    return SessionResponseMetrics(
        activePrompt: ActivePromptMetrics(sentAt: active.sentAt, firstTokenAt: receivedAt),
        samples: metrics.samples
    )
}

private nonisolated func isFirstTokenSessionUpdate(_ update: ACPSessionUpdate) -> Bool {
    switch update {
    case .agentMessageChunk(let chunk), .agentThoughtChunk(let chunk):
        return !chunk.isEmpty
    case .toolCall:
        return true
    default:
        return false
    }
}

nonisolated func finishPromptMetrics(
    in state: SessionState,
    completedAt: Date,
    usage: ACPPromptUsage?
) -> SessionState {
    guard let active = state.responseMetrics.activePrompt else {
        return state
    }
    let ttft = active.timeToFirstToken
    let outputTokens = usage.flatMap { $0.outputTokens > 0 ? $0.outputTokens : nil }
    let referenceStart = active.firstTokenAt ?? active.sentAt
    let rawDuration = completedAt.timeIntervalSince(referenceStart)
    let generationDuration: TimeInterval? = rawDuration > 0 ? rawDuration : nil

    var samples = state.responseMetrics.samples
    if ttft != nil || (outputTokens != nil && generationDuration != nil) {
        samples.append(
            ResponseMetricsSample(
                timeToFirstToken: ttft,
                outputTokens: outputTokens,
                generationDuration: generationDuration
            )
        )
    }

    return state.updating(
        responseMetrics: SessionResponseMetrics(activePrompt: nil, samples: samples)
    )
}

nonisolated func cancelPromptMetrics(in state: SessionState) -> SessionState {
    guard state.responseMetrics.activePrompt != nil else {
        return state
    }
    return state.updating(
        responseMetrics: SessionResponseMetrics(activePrompt: nil, samples: state.responseMetrics.samples)
    )
}

nonisolated func formatTimeToFirstToken(_ seconds: TimeInterval) -> String {
    let clamped = max(0, seconds)
    if clamped < 0.9995 {
        return "\(Int((clamped * 1000).rounded())) ms"
    }
    if clamped < 10.0 {
        return String(format: "%.2f s", clamped)
    }
    return String(format: "%.1f s", clamped)
}

nonisolated func formatTokensPerSecond(_ tokensPerSecond: Double) -> String {
    String(format: "%.1f tok/s", max(0, tokensPerSecond))
}

nonisolated func formatTimelineTimestamp(
    _ date: Date,
    calendar: Calendar = .current
) -> String {
    let components = calendar.dateComponents([.hour, .minute, .second], from: date)
    let hour = components.hour ?? 0
    let minute = components.minute ?? 0
    let second = components.second ?? 0
    return String(format: "%02d:%02d:%02d", hour, minute, second)
}

nonisolated func resolveAgyExecutablePath(
    environment: [String: String],
    homeDirectory: String,
    isExecutable: (String) -> Bool
) -> String? {
    var candidates: [String] = []
    if let override = environment["AGY_PATH"], !override.isEmpty {
        candidates.append(override)
    }
    candidates.append("\(homeDirectory)/.local/bin/agy")
    candidates.append("/opt/homebrew/bin/agy")
    candidates.append("/usr/local/bin/agy")

    if let pathEnv = environment["PATH"] {
        for dir in pathEnv.split(separator: ":") {
            candidates.append("\(dir)/agy")
        }
    }

    var seen = Set<String>()
    for candidate in candidates where seen.insert(candidate).inserted {
        if isExecutable(candidate) {
            return candidate
        }
    }
    return nil
}

/// 副作用: 現在のプロセス環境とホームディレクトリから agy の実行ファイルを探す。
nonisolated func resolveDefaultAgyExecutablePath() throws -> String {
    guard let path = resolveAgyExecutablePath(
        environment: ProcessInfo.processInfo.environment,
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path,
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
    ) else {
        throw ACPClientError.executableNotFound
    }
    return path
}

/// agy の ACP サーバー起動引数。権限確認のスキップは ACP のモードに無く、起動フラグでしか指定できない
nonisolated func agyACPArguments(skipPermissions: Bool) -> [String] {
    skipPermissions ? ["acp", "--dangerously-skip-permissions"] : ["acp"]
}

nonisolated func visibleConfigOptions(
    _ options: [ACPConfigOption],
    skipPermissionPrompts: Bool
) -> [ACPConfigOption] {
    guard skipPermissionPrompts else { return options }
    return options.filter { $0.category != "mode" && $0.id != "mode" }
}

nonisolated func filterSlashCommands(
    _ commands: [ACPSlashCommand],
    for input: String
) -> [ACPSlashCommand] {
    guard input.hasPrefix("/") else { return [] }
    let query = String(input.dropFirst())
    if query.contains(" ") || query.contains("\n") {
        return []
    }
    if query.isEmpty {
        return Array(commands.prefix(8))
    }
    let lowered = query.lowercased()
    return Array(
        commands
            .filter { $0.name.lowercased().contains(lowered) || $0.description.lowercased().contains(lowered) }
            .prefix(8)
    )
}

nonisolated func usageFraction(_ usage: ACPUsage) -> Double {
    guard usage.size > 0 else { return 0 }
    return min(max(Double(usage.used) / Double(usage.size), 0), 1)
}

nonisolated func usagePercent(_ usage: ACPUsage) -> Int {
    guard usage.size > 0 else { return 0 }
    return Int((Double(usage.used) / Double(usage.size) * 100.0).rounded())
}

nonisolated func formatTokenCountPair(_ usage: ACPUsage) -> String {
    guard usage.size > 0 else { return "" }
    return "\(formatCompactCount(usage.used)) / \(formatCompactCount(usage.size))"
}

nonisolated func formatSessionCost(
    _ cost: ACPCost,
    locale: Locale = .autoupdatingCurrent
) -> String {
    let currency = cost.currency.trimmingCharacters(in: .whitespacesAndNewlines)
    let isISOCurrency = currency.count == 3 && currency.allSatisfy { $0.isASCII && $0.isUppercase }
    let fractionDigits = (cost.amount > 0 && cost.amount < 0.01) ? 4 : 2
    if isISOCurrency {
        return cost.amount.formatted(
            .currency(code: currency)
                .precision(.fractionLength(fractionDigits))
                .locale(locale)
        )
    }
    let formattedAmount = cost.amount.formatted(
        .number
            .precision(.fractionLength(0...fractionDigits))
            .locale(locale)
    )
    return currency.isEmpty ? formattedAmount : "\(formattedAmount) \(currency)"
}

nonisolated func parseISO8601Date(_ value: String) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: trimmed) {
        return date
    }
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    return standard.date(from: trimmed)
}

nonisolated func formatCompactCount(_ count: Int) -> String {
    if count >= 1_000_000 {
        return String(format: "%.1fM", Double(count) / 1_000_000.0)
    }
    if count >= 1_000 {
        return String(format: "%.1fk", Double(count) / 1_000.0)
    }
    return "\(count)"
}

nonisolated func normalizeWorkspacePath(_ path: String) -> String {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 1 else { return trimmed }
    var normalized = trimmed
    while normalized.count > 1 && normalized.hasSuffix("/") {
        normalized.removeLast()
    }
    return normalized
}

nonisolated func normalizedFavoriteWorkspaces(_ paths: [String]) -> [String] {
    var result: [String] = []
    var seen = Set<String>()
    for raw in paths {
        let path = normalizeWorkspacePath(raw)
        if !path.isEmpty && seen.insert(path).inserted {
            result.append(path)
        }
    }
    return result
}

nonisolated func addFavoriteWorkspace(_ path: String, to favorites: [String]) -> [String] {
    let normalized = normalizeWorkspacePath(path)
    guard !normalized.isEmpty else { return normalizedFavoriteWorkspaces(favorites) }
    let existing = normalizedFavoriteWorkspaces(favorites)
    if existing.contains(normalized) {
        return existing
    }
    return existing + [normalized]
}

nonisolated func removeFavoriteWorkspace(_ path: String, from favorites: [String]) -> [String] {
    let normalized = normalizeWorkspacePath(path)
    return normalizedFavoriteWorkspaces(favorites).filter { $0 != normalized }
}

nonisolated func toggleFavoriteWorkspace(_ path: String, in favorites: [String]) -> [String] {
    let normalized = normalizeWorkspacePath(path)
    guard !normalized.isEmpty else { return normalizedFavoriteWorkspaces(favorites) }
    let existing = normalizedFavoriteWorkspaces(favorites)
    if existing.contains(normalized) {
        return existing.filter { $0 != normalized }
    }
    return existing + [normalized]
}

nonisolated func recentWorkspaceDirectories(
    from sessions: [ACPSessionSummary],
    selectedPath: String,
    resolvedRoots: [String: String] = [:],
    excluding: Set<String> = []
) -> [String] {
    var result: [String] = []
    var seen = Set(excluding.map(normalizeWorkspacePath))

    for session in sessions {
        let rawPath = normalizeWorkspacePath(session.cwd)
        guard !rawPath.isEmpty else { continue }
        let path = normalizeWorkspacePath(resolvedRoots[rawPath] ?? resolvedRoots[session.cwd] ?? rawPath)
        if !path.isEmpty && seen.insert(path).inserted {
            result.append(path)
        }
    }

    let trimmedSelected = normalizeWorkspacePath(selectedPath)
    if !trimmedSelected.isEmpty && seen.insert(trimmedSelected).inserted {
        result.insert(trimmedSelected, at: 0)
    }

    return result
}

nonisolated func configOption(
    matchingCategory target: String,
    in options: [ACPConfigOption]
) -> ACPConfigOption? {
    options.first { $0.category == target || $0.id == target }
}

nonisolated func configOptionChoices(
    for option: ACPConfigOption,
    selectedValue: String?
) -> [ACPConfigChoice] {
    guard let selectedValue, !selectedValue.isEmpty else {
        return option.options
    }
    if option.options.contains(where: { $0.value == selectedValue }) {
        return option.options
    }
    return option.options + [ACPConfigChoice(value: selectedValue, name: selectedValue, description: nil)]
}

private nonisolated func isValidConfigChoice(_ value: String, for option: ACPConfigOption) -> Bool {
    option.options.isEmpty || option.options.contains(where: { $0.value == value })
}

nonisolated func configOptionsForModel(
    _ model: String?,
    agentDefaultConfigOptions: [ACPConfigOption],
    configOptionsByModel: [String: [ACPConfigOption]]
) -> [ACPConfigOption]? {
    if let model, !model.isEmpty {
        return configOptionsByModel[model]
    }
    return agentDefaultConfigOptions.isEmpty ? nil : agentDefaultConfigOptions
}

nonisolated func reconciledThoughtLevel(
    _ currentThoughtLevel: String?,
    forModelConfigOptions options: [ACPConfigOption]?
) -> String? {
    guard let currentThoughtLevel, !currentThoughtLevel.isEmpty else {
        return nil
    }
    guard let options else {
        return currentThoughtLevel
    }
    guard let thoughtOption = configOption(matchingCategory: "thought_level", in: options),
          isValidConfigChoice(currentThoughtLevel, for: thoughtOption) else {
        return nil
    }
    return currentThoughtLevel
}

nonisolated func pruneIncompatibleOverrides(
    _ overrides: [String: String],
    for options: [ACPConfigOption]
) -> [String: String] {
    overrides.filter { configId, value in
        guard let option = options.first(where: { $0.id == configId }) else {
            return false
        }
        return isValidConfigChoice(value, for: option)
    }
}

private nonisolated func draftConfigOverrides(
    for options: [ACPConfigOption],
    defaultModel: String?,
    defaultThoughtLevel: String?,
    pendingOverrides: [String: String]
) -> [String: String] {
    var overrides: [String: String] = [:]
    if let defaultModel, !defaultModel.isEmpty,
       let modelOption = configOption(matchingCategory: "model", in: options) {
        overrides[modelOption.id] = defaultModel
    }
    if let defaultThoughtLevel, !defaultThoughtLevel.isEmpty,
       let thoughtOption = configOption(matchingCategory: "thought_level", in: options) {
        overrides[thoughtOption.id] = defaultThoughtLevel
    }
    for (key, value) in pendingOverrides {
        overrides[key] = value
    }
    return overrides
}

nonisolated func resolvedDraftConfigOptions(
    _ options: [ACPConfigOption],
    configOptionsByModel: [String: [ACPConfigOption]] = [:],
    defaultModel: String?,
    defaultThoughtLevel: String?,
    pendingOverrides: [String: String]
) -> [ACPConfigOption] {
    let modelOption = configOption(matchingCategory: "model", in: options)
    let effectiveModel: String? = {
        guard let modelOption else { return nil }
        if let pending = pendingOverrides[modelOption.id], !pending.isEmpty {
            return pending
        }
        if let defaultModel, !defaultModel.isEmpty {
            return defaultModel
        }
        return modelOption.currentValue
    }()

    if let effectiveModel,
       let modelTemplate = configOptionsByModel[effectiveModel],
       !modelTemplate.isEmpty {
        let inheritedValues = configValues(of: options)
        let explicitOverrides = draftConfigOverrides(
            for: modelTemplate,
            defaultModel: defaultModel,
            defaultThoughtLevel: defaultThoughtLevel,
            pendingOverrides: pendingOverrides
        )

        return modelTemplate.map { templateOption in
            let candidate = explicitOverrides[templateOption.id]
                ?? inheritedValues[templateOption.id]
                ?? templateOption.currentValue
            return ACPConfigOption(
                id: templateOption.id,
                name: templateOption.name,
                category: templateOption.category,
                type: templateOption.type,
                currentValue: isValidConfigChoice(candidate, for: templateOption) ? candidate : templateOption.currentValue,
                options: templateOption.options
            )
        }
    }

    let overrides = draftConfigOverrides(
        for: options,
        defaultModel: defaultModel,
        defaultThoughtLevel: defaultThoughtLevel,
        pendingOverrides: pendingOverrides
    )
    return applyConfigOverrides(options, overrides: overrides)
}

nonisolated func applyConfigOverrides(
    _ options: [ACPConfigOption],
    overrides: [String: String]
) -> [ACPConfigOption] {
    guard !overrides.isEmpty else { return options }
    return options.map { option in
        guard let overrideValue = overrides[option.id] else { return option }
        return ACPConfigOption(
            id: option.id,
            name: option.name,
            category: option.category,
            type: option.type,
            currentValue: overrideValue,
            options: option.options
        )
    }
}

nonisolated func configValues(of options: [ACPConfigOption]) -> [String: String] {
    Dictionary(options.map { ($0.id, $0.currentValue) }, uniquingKeysWith: { _, last in last })
}

nonisolated func canSendPrompt(
    isReady: Bool,
    text: String,
    images: [ACPImageContent]
) -> Bool {
    guard isReady else { return false }
    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
}

nonisolated struct ConfigOptionUpdate: Equatable, Sendable {
    let configId: String
    let value: String
}

nonisolated func orderedConfigOptionUpdates(
    from desired: [ACPConfigOption]
) -> [ConfigOptionUpdate] {
    let modelOptions = desired.filter { $0.category == "model" || $0.id == "model" }
    let otherOptions = desired.filter { $0.category != "model" && $0.id != "model" }
    return (modelOptions + otherOptions).map {
        ConfigOptionUpdate(configId: $0.id, value: $0.currentValue)
    }
}

nonisolated func shouldApplyConfigOptionUpdate(
    _ update: ConfigOptionUpdate,
    to current: [ACPConfigOption]
) -> Bool {
    guard let option = current.first(where: { $0.id == update.configId }) else {
        return false
    }
    if option.currentValue == update.value {
        return false
    }
    return isValidConfigChoice(update.value, for: option)
}

// MARK: - Timeline Grouping & Tool Call Summary

nonisolated enum TimelineDisplayEntry: Identifiable, Equatable, Sendable {
    case item(TimelineItem)
    case toolCallGroup(id: String, toolCalls: [ToolCallState])

    var id: String {
        switch self {
        case .item(let item): return item.id
        case .toolCallGroup(let id, _): return id
        }
    }
}

nonisolated func groupTimelineItems(
    _ items: [TimelineItem],
    groupToolCalls: Bool
) -> [TimelineDisplayEntry] {
    let visibleItems = items.filter { !isChecklistTimelineItem($0) }
    guard groupToolCalls else {
        return visibleItems.map { .item($0) }
    }

    var entries: [TimelineDisplayEntry] = []
    var pendingTools: [ToolCallState] = []

    func flushPendingTools() {
        guard let first = pendingTools.first else { return }
        entries.append(.toolCallGroup(id: "tool-group-\(first.toolCallId)", toolCalls: pendingTools))
        pendingTools.removeAll()
    }

    for item in visibleItems {
        if case .toolCall(let state, _) = item {
            pendingTools.append(state)
        } else {
            flushPendingTools()
            entries.append(.item(item))
        }
    }
    flushPendingTools()

    return entries
}

nonisolated enum ToolCallSummaryCategory: CaseIterable, Equatable, Sendable {
    case edit
    case explore
    case fetch
    case backgroundTask
    case other
    case execute
}

nonisolated struct ToolCallSummarySegment: Identifiable, Equatable, Sendable {
    let id: String
    let category: ToolCallSummaryCategory
    let text: String
    let isActive: Bool
}

nonisolated func toolCallSummaryCategory(for call: ToolCallState) -> ToolCallSummaryCategory {
    // agy の manage_task は kind が other なので、名前でバックグラウンドタスク操作として数える。
    if agyTaskAction(of: call) != nil { return .backgroundTask }
    switch call.kind {
    case "edit", "delete", "move":
        return .edit
    case "read", "search":
        return .explore
    case "execute":
        return .execute
    case "fetch":
        return .fetch
    default:
        return .other
    }
}

nonisolated func summarizeToolCallGroup(
    _ toolCalls: [ToolCallState],
    locale: Locale = .autoupdatingCurrent
) -> [ToolCallSummarySegment] {
    guard !toolCalls.isEmpty else { return [] }

    var grouped: [ToolCallSummaryCategory: [ToolCallState]] = [:]
    for call in toolCalls {
        let category = toolCallSummaryCategory(for: call)
        grouped[category, default: []].append(call)
    }

    let segments: [ToolCallSummarySegment] = ToolCallSummaryCategory.allCases.compactMap { category in
        guard let calls = grouped[category], !calls.isEmpty else { return nil }
        let isActive = calls.contains { $0.status == .inProgress || $0.status == .pending }
        let text = formatSummaryText(category: category, calls: calls, isActive: isActive, locale: locale)
        return ToolCallSummarySegment(
            id: "\(category)",
            category: category,
            text: text,
            isActive: isActive
        )
    }

    let active = segments.filter(\.isActive)
    let inactive = segments.filter { !$0.isActive }
    return active + inactive
}

private nonisolated func localized(_ resource: LocalizedStringResource, locale: Locale) -> String {
    var resource = resource
    resource.locale = locale
    return String(localized: resource)
}

private nonisolated func formatSummaryText(
    category: ToolCallSummaryCategory,
    calls: [ToolCallState],
    isActive: Bool,
    locale: Locale
) -> String {
    let count = calls.count
    switch category {
    case .edit:
        let fileNames = uniqueFileNames(from: calls)
        if fileNames.count == 1 || fileNames.count == 2 {
            let joined = fileNames.joined(separator: ", ")
            return isActive
                ? localized("Editing \(joined)", locale: locale)
                : localized("Edited \(joined)", locale: locale)
        }
        let targetCount = fileNames.isEmpty ? count : fileNames.count
        return isActive
            ? localized("Editing \(targetCount) files", locale: locale)
            : localized("Edited \(targetCount) files", locale: locale)

    case .explore:
        let fileNames = uniqueFileNames(from: calls)
        let targetCount = fileNames.isEmpty ? count : max(fileNames.count, count)
        return isActive
            ? localized("Exploring \(targetCount) files", locale: locale)
            : localized("Explored \(targetCount) files", locale: locale)

    case .fetch:
        return isActive
            ? localized("Fetching \(count) sources", locale: locale)
            : localized("Fetched \(count) sources", locale: locale)

    case .backgroundTask:
        return localized("Managed \(count) background tasks", locale: locale)

    case .other:
        return localized("\(count) tools", locale: locale)

    case .execute:
        return isActive
            ? localized("Running \(count) commands", locale: locale)
            : localized("Ran \(count) commands", locale: locale)
    }
}

private nonisolated func uniqueFileNames(from calls: [ToolCallState]) -> [String] {
    var names: [String] = []
    var seen = Set<String>()
    for call in calls {
        for path in call.locations {
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty && seen.insert(name).inserted {
                names.append(name)
            }
        }
    }
    return names
}

// MARK: - Tool Call Image Thumbnails

nonisolated enum ToolCallThumbnail: Identifiable, Equatable, Sendable {
    case inline(ACPImageContent)
    case file(URL)

    var id: String {
        switch self {
        case .inline(let image): return "inline-\(image.id)"
        case .file(let url): return "file-\(url.standardizedFileURL.path)"
        }
    }

    var fileURL: URL? {
        switch self {
        case .inline(let image):
            guard let uri = image.uri, let url = URL(string: uri), url.isFileURL else {
                return nil
            }
            return url
        case .file(let url):
            return url
        }
    }

    var label: String {
        switch self {
        case .inline(let image):
            return image.filename ?? fileURL?.lastPathComponent ?? String(localized: "Image")
        case .file(let url):
            return url.lastPathComponent
        }
    }
}

/// ツールコールからサムネイル表示すべき画像を導出する。
/// ACP の `content` に含まれる `image` ブロックに加え、画像ファイルの読み込みコマンド（`kind == "read"` 等）の
/// ローカルファイルパス（`locations` または入力 JSON のパス）を対象とする。
nonisolated func toolCallThumbnails(
    for toolCall: ToolCallState,
    cwd: String? = nil
) -> [ToolCallThumbnail] {
    guard toolCall.status != .failed else { return [] }

    var result: [ToolCallThumbnail] = []
    var seenFilePaths = Set<String>()

    for image in toolCall.images {
        let thumbnail = ToolCallThumbnail.inline(image)
        result.append(thumbnail)
        if let fileURL = thumbnail.fileURL {
            seenFilePaths.insert(fileURL.standardizedFileURL.path)
        }
    }

    guard isImageReadToolCall(toolCall) else {
        return result
    }

    var imageURLs = toolCall.locations.compactMap { resolveLocalImageURL(from: $0, cwd: cwd) }
    if imageURLs.isEmpty, let inputPath = extractInputFilePath(from: toolCall.rawInput),
       let url = resolveLocalImageURL(from: inputPath, cwd: cwd) {
        imageURLs.append(url)
    }

    for url in imageURLs {
        let normalizedPath = url.standardizedFileURL.path
        if seenFilePaths.insert(normalizedPath).inserted {
            result.append(.file(url))
        }
    }

    return result
}

nonisolated func toolCallGroupThumbnails(
    for toolCalls: [ToolCallState],
    cwd: String? = nil
) -> [ToolCallThumbnail] {
    var result: [ToolCallThumbnail] = []
    var seenIDs = Set<String>()
    var seenFilePaths = Set<String>()

    for toolCall in toolCalls {
        for thumbnail in toolCallThumbnails(for: toolCall, cwd: cwd) {
            if let fileURL = thumbnail.fileURL {
                let path = fileURL.standardizedFileURL.path
                guard seenFilePaths.insert(path).inserted else { continue }
            }
            if seenIDs.insert(thumbnail.id).inserted {
                result.append(thumbnail)
            }
        }
    }

    return result
}

private nonisolated func isImageReadToolCall(_ toolCall: ToolCallState) -> Bool {
    if toolCall.kind == "read" {
        return true
    }
    return toolCall.kind == nil && toolCall.name == "read_file"
}

private nonisolated func extractInputFilePath(from rawInput: JSONValue?) -> String? {
    guard let object = rawInput?.objectValue else {
        return nil
    }
    for key in ["Path", "path", "file_path", "filePath"] {
        if let path = object[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !path.isEmpty {
            return path
        }
    }
    return nil
}

private nonisolated func resolveLocalImageURL(from rawPath: String, cwd: String?) -> URL? {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let url: URL
    if trimmed.hasPrefix("file://") {
        guard let parsed = URL(string: trimmed), parsed.isFileURL else { return nil }
        url = parsed
    } else if trimmed.hasPrefix("/") {
        url = URL(filePath: trimmed)
    } else if let cwd, !cwd.isEmpty {
        url = URL(filePath: cwd).appending(path: trimmed)
    } else {
        return nil
    }

    let ext = url.pathExtension
    guard !ext.isEmpty,
          let type = UTType(filenameExtension: ext),
          type.conforms(to: .image) else {
        return nil
    }
    return url
}

nonisolated func thumbnailDisplaySize(
    for imageSize: CGSize,
    maxWidth: CGFloat = 200,
    maxHeight: CGFloat = 120
) -> CGSize {
    guard imageSize.width > 0, imageSize.height > 0 else {
        return CGSize(width: maxWidth, height: maxHeight)
    }
    let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height, 1.0)
    return CGSize(
        width: max(1, (imageSize.width * scale).rounded()),
        height: max(1, (imageSize.height * scale).rounded())
    )
}

// MARK: - Session Changes Summary (ACP ToolCallContent Diff)

nonisolated struct FileChangeSummary: Identifiable, Equatable, Sendable {
    let path: String
    let addedLines: Int
    let removedLines: Int
    let isNewFile: Bool

    var id: String { path }

    var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

nonisolated struct SessionChangesSummary: Equatable, Sendable {
    let files: [FileChangeSummary]

    var totalAddedLines: Int {
        files.reduce(0) { $0 + $1.addedLines }
    }

    var totalRemovedLines: Int {
        files.reduce(0) { $0 + $1.removedLines }
    }

    var isEmpty: Bool {
        files.isEmpty
    }
}

nonisolated func completedToolDiffs(from timeline: [TimelineItem]) -> [ACPFileDiff] {
    var result: [ACPFileDiff] = []
    for item in timeline {
        guard case .toolCall(let state, _) = item,
              state.status == .completed,
              !state.diffs.isEmpty else {
            continue
        }
        result.append(contentsOf: state.diffs)
    }
    return result
}

nonisolated func diffLineCounts(oldText: String?, newText: String) -> (added: Int, removed: Int) {
    guard let oldText else {
        return (added: splitDiffLines(newText).count, removed: 0)
    }
    if oldText == newText {
        return (added: 0, removed: 0)
    }

    let oldLines = splitDiffLines(oldText)
    let newLines = splitDiffLines(newText)

    var prefix = 0
    let minCount = min(oldLines.count, newLines.count)
    while prefix < minCount && oldLines[prefix] == newLines[prefix] {
        prefix += 1
    }

    var oldEnd = oldLines.count
    var newEnd = newLines.count
    while oldEnd > prefix && newEnd > prefix && oldLines[oldEnd - 1] == newLines[newEnd - 1] {
        oldEnd -= 1
        newEnd -= 1
    }

    let oldMiddle = oldLines[prefix..<oldEnd]
    let newMiddle = newLines[prefix..<newEnd]
    if oldMiddle.isEmpty {
        return (added: newMiddle.count, removed: 0)
    }
    if newMiddle.isEmpty {
        return (added: 0, removed: oldMiddle.count)
    }

    if oldMiddle.count + newMiddle.count <= 4_000 {
        let diff = newMiddle.difference(from: oldMiddle)
        return (added: diff.insertions.count, removed: diff.removals.count)
    }

    // 巨大な全面書き換え時の安全フォールバック
    return (added: newMiddle.count, removed: oldMiddle.count)
}

nonisolated func summarizeSessionChanges(from diffs: [ACPFileDiff]) -> SessionChangesSummary {
    guard !diffs.isEmpty else { return SessionChangesSummary(files: []) }

    var orderedPaths: [String] = []
    var diffsByPath: [String: [ACPFileDiff]] = [:]
    for diff in diffs {
        if diffsByPath[diff.path] == nil {
            orderedPaths.append(diff.path)
        }
        diffsByPath[diff.path, default: []].append(diff)
    }

    let files: [FileChangeSummary] = orderedPaths.compactMap { path in
        guard let fileDiffs = diffsByPath[path], let first = fileDiffs.first else {
            return nil
        }

        // 連続するファイル全体スナップショット（前の newText == 次の oldText）は1つにまとめて正味差分を出す。
        // スニペット形式や外部編集を挟んだ場合はセグメントごとの増減を合算する。
        var chainOld = first.oldText
        var chainNew = first.newText
        var added = 0
        var removed = 0
        let isNewFile = (first.oldText == nil)

        for diff in fileDiffs.dropFirst() {
            if let nextOld = diff.oldText, nextOld == chainNew {
                chainNew = diff.newText
            } else {
                let counts = diffLineCounts(oldText: chainOld, newText: chainNew)
                added += counts.added
                removed += counts.removed
                chainOld = diff.oldText
                chainNew = diff.newText
            }
        }
        let finalCounts = diffLineCounts(oldText: chainOld, newText: chainNew)
        added += finalCounts.added
        removed += finalCounts.removed

        guard added > 0 || removed > 0 else { return nil }
        return FileChangeSummary(
            path: path,
            addedLines: added,
            removedLines: removed,
            isNewFile: isNewFile
        )
    }

    return SessionChangesSummary(files: files)
}

private nonisolated func splitDiffLines(_ text: String) -> [Substring] {
    guard !text.isEmpty else { return [] }
    var lines: [Substring] = []
    var lineStart = text.startIndex
    var index = text.startIndex

    while index < text.endIndex {
        let ch = text[index]
        if ch == "\n" || ch == "\r\n" {
            lines.append(text[lineStart..<index])
            index = text.index(after: index)
            lineStart = index
        } else if ch == "\r" {
            lines.append(text[lineStart..<index])
            index = text.index(after: index)
            lineStart = index
        } else {
            index = text.index(after: index)
        }
    }

    if lineStart < text.endIndex {
        lines.append(text[lineStart..<text.endIndex])
    }
    return lines
}
