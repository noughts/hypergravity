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
    static let maxStreamingChunkGap: TimeInterval = 3.0

    let sentAt: Date
    var firstTokenAt: Date?
    var lastStreamingChunkAt: Date?
    var activeStreamingDuration: TimeInterval
    var streamedOutputUTF8Bytes: Int
    var activeStreamedOutputUTF8Bytes: Int
    var didObserveToolCall: Bool
    var activeToolCallIDs: Set<String>
    var toolExecutionStartedAt: Date?
    var toolExecutionDuration: TimeInterval

    init(
        sentAt: Date,
        firstTokenAt: Date? = nil,
        lastStreamingChunkAt: Date? = nil,
        activeStreamingDuration: TimeInterval = 0,
        streamedOutputUTF8Bytes: Int = 0,
        activeStreamedOutputUTF8Bytes: Int = 0,
        didObserveToolCall: Bool = false,
        activeToolCallIDs: Set<String> = [],
        toolExecutionStartedAt: Date? = nil,
        toolExecutionDuration: TimeInterval = 0
    ) {
        self.sentAt = sentAt
        self.firstTokenAt = firstTokenAt
        self.lastStreamingChunkAt = lastStreamingChunkAt
        self.activeStreamingDuration = activeStreamingDuration
        self.streamedOutputUTF8Bytes = streamedOutputUTF8Bytes
        self.activeStreamedOutputUTF8Bytes = activeStreamedOutputUTF8Bytes
        self.didObserveToolCall = didObserveToolCall
        self.activeToolCallIDs = activeToolCallIDs
        self.toolExecutionStartedAt = toolExecutionStartedAt
        self.toolExecutionDuration = toolExecutionDuration
    }

    var timeToFirstToken: TimeInterval? {
        firstTokenAt.map { max(0, $0.timeIntervalSince(sentAt)) }
    }

    var estimatedOutputTokens: Int? {
        estimateTokenCount(utf8ByteCount: streamedOutputUTF8Bytes)
    }

    var estimatedActiveOutputTokens: Int? {
        estimateTokenCount(utf8ByteCount: activeStreamedOutputUTF8Bytes)
    }

    var estimatedGenerationDuration: TimeInterval? {
        activeStreamingDuration > 0 ? activeStreamingDuration : nil
    }

    var estimatedTokensPerSecond: Double? {
        guard let tokens = estimatedActiveOutputTokens, tokens > 0,
              let duration = estimatedGenerationDuration, duration > 0 else {
            return nil
        }
        return Double(tokens) / duration
    }
}

nonisolated struct ResponseMetricsSample: Equatable, Sendable {
    let timeToFirstToken: TimeInterval?
    let outputTokens: Int?
    let generationDuration: TimeInterval?
    let isOutputTokensEstimated: Bool

    init(
        timeToFirstToken: TimeInterval?,
        outputTokens: Int?,
        generationDuration: TimeInterval?,
        isOutputTokensEstimated: Bool = false
    ) {
        self.timeToFirstToken = timeToFirstToken
        self.outputTokens = outputTokens
        self.generationDuration = generationDuration
        self.isOutputTokensEstimated = isOutputTokensEstimated
    }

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
    /// 進行中ターンがある場合は、メッセージ・思考チャンクから推測したトークン数と経過時間も含める。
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
        if let activeTokens = activePrompt?.estimatedActiveOutputTokens, activeTokens > 0,
           let activeDuration = activePrompt?.estimatedGenerationDuration, activeDuration > 0 {
            totalTokens += activeTokens
            totalDuration += activeDuration
        }
        guard totalTokens > 0, totalDuration > 0 else { return nil }
        return Double(totalTokens) / totalDuration
    }

    var latestTokensPerSecond: Double? {
        activePrompt?.estimatedTokensPerSecond ?? samples.reversed().compactMap(\.tokensPerSecond).first
    }

    var isTokensPerSecondEstimated: Bool {
        if activePrompt?.estimatedTokensPerSecond != nil {
            return true
        }
        return samples.contains { sample in
            sample.tokensPerSecond != nil && sample.isOutputTokensEstimated
        }
    }

    var isLatestTokensPerSecondEstimated: Bool {
        if activePrompt?.estimatedTokensPerSecond != nil {
            return true
        }
        return samples.reversed().first { $0.tokensPerSecond != nil }?.isOutputTokensEstimated ?? false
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
    let lastPromptUsage: ACPPromptUsage?
    let responseMetrics: SessionResponseMetrics
    let pendingPermissions: [ACPPermissionRequest]
    let pendingElicitations: [ACPElicitationRequest]
    let isRunning: Bool
    let isWaitingForBackgroundTasks: Bool
    let errorMessage: String?
    let gitBranch: String?
    let isWorktree: Bool

    var isActivelyRunning: Bool {
        isRunning && !isWaitingForBackgroundTasks
    }

    var hasPendingInteraction: Bool {
        !pendingPermissions.isEmpty || !pendingElicitations.isEmpty
    }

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
        lastPromptUsage: ACPPromptUsage? = nil,
        responseMetrics: SessionResponseMetrics = SessionResponseMetrics(),
        pendingPermissions: [ACPPermissionRequest] = [],
        pendingElicitations: [ACPElicitationRequest] = [],
        isRunning: Bool = false,
        isWaitingForBackgroundTasks: Bool = false,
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
        self.lastPromptUsage = lastPromptUsage
        self.responseMetrics = responseMetrics
        self.pendingPermissions = pendingPermissions
        self.pendingElicitations = pendingElicitations
        self.isRunning = isRunning
        self.isWaitingForBackgroundTasks = isRunning ? isWaitingForBackgroundTasks : false
        self.errorMessage = errorMessage
        self.gitBranch = gitBranch
        self.isWorktree = isWorktree
    }

    func updating(
        sessionId: String? = nil,
        additionalDirectories: [String]? = nil,
        title: String? = nil,
        updatedAt: String?? = nil,
        timeline: [TimelineItem]? = nil,
        configOptions: [ACPConfigOption]? = nil,
        availableCommands: [ACPSlashCommand]? = nil,
        usage: ACPUsage?? = nil,
        lastPromptUsage: ACPPromptUsage?? = nil,
        responseMetrics: SessionResponseMetrics? = nil,
        pendingPermissions: [ACPPermissionRequest]? = nil,
        pendingElicitations: [ACPElicitationRequest]? = nil,
        isRunning: Bool? = nil,
        isWaitingForBackgroundTasks: Bool? = nil,
        errorMessage: String?? = nil,
        gitBranch: String?? = nil,
        isWorktree: Bool? = nil
    ) -> SessionState {
        SessionState(
            sessionId: sessionId ?? self.sessionId,
            cwd: cwd,
            additionalDirectories: additionalDirectories ?? self.additionalDirectories,
            title: title ?? self.title,
            updatedAt: updatedAt ?? self.updatedAt,
            timeline: timeline ?? self.timeline,
            configOptions: configOptions ?? self.configOptions,
            availableCommands: availableCommands ?? self.availableCommands,
            usage: usage ?? self.usage,
            lastPromptUsage: lastPromptUsage ?? self.lastPromptUsage,
            responseMetrics: responseMetrics ?? self.responseMetrics,
            pendingPermissions: pendingPermissions ?? self.pendingPermissions,
            pendingElicitations: pendingElicitations ?? self.pendingElicitations,
            isRunning: isRunning ?? self.isRunning,
            isWaitingForBackgroundTasks: isWaitingForBackgroundTasks ?? self.isWaitingForBackgroundTasks,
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

/// セッション一覧を未アーカイブとアーカイブ済みに順序を保って分割する。
nonisolated func partitionSessionsByArchive(
    _ sessions: [ACPSessionSummary],
    archivedIds: Set<String>
) -> (active: [ACPSessionSummary], archived: [ACPSessionSummary]) {
    var active: [ACPSessionSummary] = []
    var archived: [ACPSessionSummary] = []
    for session in sessions {
        if archivedIds.contains(session.sessionId) {
            archived.append(session)
        } else {
            active.append(session)
        }
    }
    return (active: active, archived: archived)
}

/// セッション一覧を `updatedAt` の新しい順（降順）にソートする。
/// `updatedAt` が欠損または不正なセッションは末尾に配置し、同値の場合は元の順序を保つ。
nonisolated func sortSessionsByNewest(_ sessions: [ACPSessionSummary]) -> [ACPSessionSummary] {
    guard sessions.count > 1 else { return sessions }
    return sessions
        .map { (date: $0.updatedAt.flatMap(parseISO8601Date), session: $0) }
        .sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (l?, r?): l > r
            case (_?, nil): true
            case (nil, _): false
            }
        }
        .map(\.session)
}

/// 現在のセッション一覧に存在しなくなったアーカイブ済み ID を取り除く。
nonisolated func prunedArchivedSessionIds(
    _ archivedIds: Set<String>,
    validSessions: [ACPSessionSummary]
) -> Set<String> {
    guard !archivedIds.isEmpty else { return archivedIds }
    let validIds = Set(validSessions.map(\.sessionId))
    return archivedIds.intersection(validIds)
}

/// 推論が完了して応答が返ったセッションを未読としてマークすべきか判定する。
/// 現在そのセッションを表示中の場合や、キャンセル・エラー終了時は未読にしない。
nonisolated func shouldMarkSessionUnread(
    sessionId: String,
    displayedSessionId: String?,
    didCompleteResponse: Bool
) -> Bool {
    didCompleteResponse && displayedSessionId != sessionId
}

/// 現在のセッション一覧に存在しない、またはアーカイブ済みの未読 ID を取り除く。
nonisolated func prunedUnreadSessionIds(
    _ unreadIds: Set<String>,
    validSessions: [ACPSessionSummary],
    archivedIds: Set<String>
) -> Set<String> {
    guard !unreadIds.isEmpty else { return unreadIds }
    return unreadIds.filter { sessionId in
        !archivedIds.contains(sessionId)
            && validSessions.contains { $0.sessionId == sessionId }
    }
}

/// セッションに紐づく PR（現在ブランチ + このセッションで作成された PR）が 1 件以上あり、
/// そのすべてがマージ済みかどうかを判定する。
nonisolated func isSessionAllPullRequestsMerged(
    _ session: ACPSessionSummary,
    pullRequestsByCwd: [String: GitHubPullRequest],
    pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest] = [:],
    loadedSessions: [String: SessionState] = [:],
    repositoriesByCwd: [String: Set<GitHubRepositoryRef>]? = nil
) -> Bool {
    let normalized = normalizeWorkspacePath(session.cwd)
    if let loaded = loadedSessions[session.sessionId] {
        let allowed = repositoriesByCwd.map { $0[normalized] ?? [] }
        let prs = resolvedPullRequests(
            for: loaded,
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            allowedRepositories: allowed
        )
        return !prs.isEmpty && prs.allSatisfy { $0.status == .merged }
    }
    guard !normalized.isEmpty else { return false }
    return pullRequestsByCwd[normalized]?.status == .merged
}

/// 未アーカイブのセッション一覧から、紐づくすべての PR がマージ済みのセッションを抽出する。
nonisolated func mergedActiveSessions(
    from activeSessions: [ACPSessionSummary],
    pullRequestsByCwd: [String: GitHubPullRequest],
    pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest] = [:],
    loadedSessions: [String: SessionState] = [:],
    repositoriesByCwd: [String: Set<GitHubRepositoryRef>]? = nil
) -> [ACPSessionSummary] {
    guard !pullRequestsByCwd.isEmpty || !pullRequestsByRef.isEmpty else { return [] }
    return activeSessions.filter { session in
        isSessionAllPullRequestsMerged(
            session,
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            loadedSessions: loadedSessions,
            repositoriesByCwd: repositoriesByCwd
        )
    }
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
    var lastPromptUsage = state.lastPromptUsage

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
        let existingIndex = timeline.firstIndex { item in
            if case .toolCall(let existing, _) = item {
                return existing.toolCallId == incoming.toolCallId
            }
            return false
        }
        let existing: ToolCallState?
        let existingTimestamp: Date?
        if let existingIndex, case .toolCall(let call, let timestamp) = timeline[existingIndex] {
            existing = call
            existingTimestamp = timestamp
        } else {
            existing = nil
            existingTimestamp = nil
        }

        let startedAt = existing?.startedAt ?? incoming.startedAt ?? receivedAt
        let completedAt: Date? = incoming.status.isActive
            ? nil
            : (existing?.completedAt ?? incoming.completedAt ?? receivedAt)
        let merged = ToolCallState(
            toolCallId: incoming.toolCallId,
            name: incoming.name.isEmpty ? (existing?.name ?? "") : incoming.name,
            title: incoming.title.isEmpty ? (existing?.title ?? "") : incoming.title,
            kind: incoming.kind ?? existing?.kind,
            status: incoming.status,
            locations: incoming.locations.isEmpty ? (existing?.locations ?? []) : incoming.locations,
            diffs: incoming.diffs.isEmpty ? (existing?.diffs ?? []) : incoming.diffs,
            images: incoming.images.isEmpty ? (existing?.images ?? []) : incoming.images,
            rawInput: incoming.rawInput ?? existing?.rawInput,
            outputText: incoming.outputText ?? existing?.outputText,
            startedAt: startedAt,
            completedAt: completedAt
        )
        let item = TimelineItem.toolCall(merged, timestamp: existingTimestamp ?? receivedAt)
        if let existingIndex {
            timeline[existingIndex] = item
        } else {
            timeline.append(item)
        }

    case .configOptionUpdate(let options):
        if !options.isEmpty {
            configOptions = options
        }

    case .availableCommandsUpdate(let commands):
        availableCommands = commands

    case .usageUpdate(let newUsage, let turnUsage):
        usage = newUsage
        if let turnUsage {
            lastPromptUsage = turnUsage
        }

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

    let responseMetrics = recordActivePromptMetrics(update, receivedAt: receivedAt, in: state.responseMetrics)
    let isWaitingForBackgroundTasks = nextWaitingForBackgroundTasks(
        after: update,
        timeline: timeline,
        isRunning: state.isRunning,
        current: state.isWaitingForBackgroundTasks
    )

    return state.updating(
        title: title,
        updatedAt: .some(updatedAt),
        timeline: timeline,
        configOptions: configOptions,
        availableCommands: availableCommands,
        usage: .some(usage),
        lastPromptUsage: .some(lastPromptUsage),
        responseMetrics: responseMetrics,
        isWaitingForBackgroundTasks: isWaitingForBackgroundTasks
    )
}

private nonisolated func nextWaitingForBackgroundTasks(
    after update: ACPSessionUpdate,
    timeline: [TimelineItem],
    isRunning: Bool,
    current: Bool
) -> Bool {
    guard isRunning else { return false }
    switch update {
    case .usageUpdate:
        if case .agentMessage = timeline.last {
            return true
        }
        return false
    case .userMessageChunk, .agentMessageChunk, .agentThoughtChunk, .toolCall, .toolCallUpdate, .plan:
        return false
    case .configOptionUpdate, .availableCommandsUpdate, .sessionInfoUpdate, .currentModeUpdate, .ignored:
        return current
    }
}

nonisolated func beginPromptMetrics(
    in state: SessionState,
    sentAt: Date
) -> SessionState {
    let nextMetrics = SessionResponseMetrics(
        activePrompt: ActivePromptMetrics(sentAt: sentAt),
        samples: state.responseMetrics.samples
    )
    return state.updating(responseMetrics: nextMetrics)
}

nonisolated func recordActivePromptMetrics(
    _ update: ACPSessionUpdate,
    receivedAt: Date?,
    in metrics: SessionResponseMetrics
) -> SessionResponseMetrics {
    guard let receivedAt,
          let active = metrics.activePrompt else {
        return metrics
    }

    var next = active

    switch update {
    case .agentMessageChunk(let chunk), .agentThoughtChunk(let chunk):
        let chunkUTF8Bytes = chunk.utf8.count
        guard chunkUTF8Bytes > 0 else { return metrics }

        if let previous = next.lastStreamingChunkAt {
            let gap = receivedAt.timeIntervalSince(previous)
            if gap >= 0 {
                if gap <= ActivePromptMetrics.maxStreamingChunkGap {
                    next.activeStreamingDuration += gap
                    next.activeStreamedOutputUTF8Bytes += chunkUTF8Bytes
                }
                next.lastStreamingChunkAt = receivedAt
            }
        } else {
            next.lastStreamingChunkAt = receivedAt
        }

        next.firstTokenAt = next.firstTokenAt ?? receivedAt
        next.streamedOutputUTF8Bytes += chunkUTF8Bytes

    case .toolCall(let tool), .toolCallUpdate(let tool):
        if case .toolCall = update {
            next.firstTokenAt = next.firstTokenAt ?? receivedAt
            next.didObserveToolCall = true
        }
        next.lastStreamingChunkAt = nil

        if tool.status.isActive {
            if next.activeToolCallIDs.isEmpty {
                next.toolExecutionStartedAt = receivedAt
            }
            next.activeToolCallIDs.insert(tool.toolCallId)
        } else if next.activeToolCallIDs.remove(tool.toolCallId) != nil, next.activeToolCallIDs.isEmpty {
            if let startedAt = next.toolExecutionStartedAt {
                next.toolExecutionDuration += max(0, receivedAt.timeIntervalSince(startedAt))
            }
            next.toolExecutionStartedAt = nil
        }

    case .plan:
        next.lastStreamingChunkAt = nil

    default:
        return metrics
    }

    guard next != active else {
        return metrics
    }
    return SessionResponseMetrics(activePrompt: next, samples: metrics.samples)
}

nonisolated func estimateTokenCount(utf8ByteCount: Int) -> Int? {
    guard utf8ByteCount > 0 else { return nil }
    return max(1, Int((Double(utf8ByteCount) / 4.0).rounded()))
}

nonisolated func finishPromptMetrics(
    in state: SessionState,
    completedAt: Date,
    usage: ACPPromptUsage?
) -> SessionState {
    let updatedLastPromptUsage = usage ?? state.lastPromptUsage
    guard let active = state.responseMetrics.activePrompt else {
        guard updatedLastPromptUsage != state.lastPromptUsage else {
            return state
        }
        return state.updating(lastPromptUsage: .some(updatedLastPromptUsage))
    }
    let ttft = active.timeToFirstToken
    let exactOutputTokens = usage.flatMap { usage -> Int? in
        if usage.outputTokens > 0 {
            return usage.outputTokens
        }
        if let thoughtTokens = usage.thoughtTokens, thoughtTokens > 0 {
            return thoughtTokens
        }
        return nil
    }
    let rawDuration = completedAt.timeIntervalSince(active.firstTokenAt ?? active.sentAt)
    let fallbackDuration: TimeInterval? = rawDuration > 0 ? rawDuration : nil
    let openToolDuration = active.toolExecutionStartedAt.map { max(0, completedAt.timeIntervalSince($0)) } ?? 0
    let netGenerationDuration = rawDuration - (active.toolExecutionDuration + openToolDuration)
    let exactGenerationDuration: TimeInterval? = netGenerationDuration > 0 ? netGenerationDuration : nil

    let activeDuration = active.estimatedGenerationDuration
    let outputTokens: Int?
    let generationDuration: TimeInterval?

    if let exactOutputTokens {
        outputTokens = exactOutputTokens
        generationDuration = exactGenerationDuration
    } else if let activeDuration {
        outputTokens = active.estimatedActiveOutputTokens
        generationDuration = activeDuration
    } else if !active.didObserveToolCall {
        outputTokens = active.estimatedOutputTokens
        generationDuration = fallbackDuration
    } else {
        outputTokens = nil
        generationDuration = nil
    }
    let isEstimated = exactOutputTokens == nil && outputTokens != nil

    var samples = state.responseMetrics.samples
    if ttft != nil || (outputTokens != nil && generationDuration != nil) {
        samples.append(
            ResponseMetricsSample(
                timeToFirstToken: ttft,
                outputTokens: outputTokens,
                generationDuration: generationDuration,
                isOutputTokensEstimated: isEstimated
            )
        )
    }

    return state.updating(
        lastPromptUsage: .some(updatedLastPromptUsage),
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

nonisolated func formatTokensPerSecond(_ tokensPerSecond: Double, isEstimated: Bool = false) -> String {
    let formatted = String(format: "%.1f tok/s", max(0, tokensPerSecond))
    return isEstimated ? "~\(formatted)" : formatted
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

/// agy の ACP サーバー起動引数。
/// - `--process-per-session` でセッションごとにワーカープロセスを分離し、別リポジトリのワークスペースやルールが混入しないようにする
/// - 権限確認のスキップは ACP のモードに無く、起動フラグでしか指定できない
nonisolated func agyACPArguments(skipPermissions: Bool) -> [String] {
    var args = ["acp", "--process-per-session"]
    if skipPermissions {
        args.append("--dangerously-skip-permissions")
    }
    return args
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
        return commands
    }
    let lowered = query.lowercased()
    return commands.filter {
        $0.name.lowercased().contains(lowered) || $0.description.lowercased().contains(lowered)
    }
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

nonisolated func promptCacheTokenCounts(_ usage: ACPPromptUsage) -> (cached: Int, totalInput: Int)? {
    guard let cachedRead = usage.cachedReadTokens, cachedRead >= 0 else {
        return nil
    }
    let uncachedInput = max(usage.inputTokens, 0)
    let cachedWrite = max(usage.cachedWriteTokens ?? 0, 0)
    let totalInput = uncachedInput + cachedRead + cachedWrite
    guard totalInput > 0 else { return nil }
    return (cached: cachedRead, totalInput: totalInput)
}

nonisolated func promptCacheHitRate(_ usage: ACPPromptUsage) -> Double? {
    guard let counts = promptCacheTokenCounts(usage) else { return nil }
    return min(max(Double(counts.cached) / Double(counts.totalInput), 0), 1)
}

nonisolated func promptCacheHitPercent(_ usage: ACPPromptUsage) -> Int? {
    guard let rate = promptCacheHitRate(usage) else { return nil }
    return Int((rate * 100.0).rounded())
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

private nonisolated let iso8601FractionalFormatStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
private nonisolated let iso8601StandardFormatStyle = Date.ISO8601FormatStyle()

nonisolated func parseISO8601Date(_ value: String) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let date = try? Date(trimmed, strategy: iso8601FractionalFormatStyle) {
        return date
    }
    return try? Date(trimmed, strategy: iso8601StandardFormatStyle)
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

private nonisolated func isFavoriteWorkspaceOrderedBefore(_ lhs: String, _ rhs: String) -> Bool {
    let lhsName = URL(fileURLWithPath: lhs).lastPathComponent
    let rhsName = URL(fileURLWithPath: rhs).lastPathComponent
    let nameOrder = lhsName.localizedStandardCompare(rhsName)
    if nameOrder != .orderedSame {
        return nameOrder == .orderedAscending
    }
    let pathOrder = lhs.localizedStandardCompare(rhs)
    if pathOrder != .orderedSame {
        return pathOrder == .orderedAscending
    }
    return lhs < rhs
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
    return result.sorted(by: isFavoriteWorkspaceOrderedBefore)
}

nonisolated func addFavoriteWorkspace(_ path: String, to favorites: [String]) -> [String] {
    let normalized = normalizeWorkspacePath(path)
    guard !normalized.isEmpty else { return normalizedFavoriteWorkspaces(favorites) }
    return normalizedFavoriteWorkspaces(favorites + [normalized])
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
    return (existing + [normalized]).sorted(by: isFavoriteWorkspaceOrderedBefore)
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

nonisolated func workspaceDisplayName(
    for cwd: String,
    resolvedRoots: [String: String],
    worktreesBaseDirectory: String = defaultWorktreesBaseDirectory()
) -> String {
    let normalized = normalizeWorkspacePath(cwd)
    guard !normalized.isEmpty else { return "" }

    if let rawRoot = resolvedRoots[cwd] ?? resolvedRoots[normalized] {
        let normalizedRoot = normalizeWorkspacePath(rawRoot)
        if !normalizedRoot.isEmpty && normalizedRoot != normalized {
            let rootName = URL(fileURLWithPath: normalizedRoot).lastPathComponent
            if !rootName.isEmpty {
                return rootName
            }
        }
    }

    if let managedRepo = managedWorktreeRepositorySlug(for: normalized, baseDirectory: worktreesBaseDirectory) {
        return managedRepo
    }

    let folder = URL(fileURLWithPath: normalized).lastPathComponent
    return folder.isEmpty ? normalized : folder
}

nonisolated struct SessionProjectGroup: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let workspacePath: String?
    let sessions: [ACPSessionSummary]
}

private nonisolated func resolvedWorkspaceRoot(
    for rawCwd: String,
    normalizedCwd: String,
    resolvedRoots: [String: String]
) -> String {
    if let rawRoot = resolvedRoots[rawCwd] ?? resolvedRoots[normalizedCwd] {
        let normalizedRoot = normalizeWorkspacePath(rawRoot)
        if !normalizedRoot.isEmpty {
            return normalizedRoot
        }
    }
    return normalizedCwd
}

/// 新規セッション画面を開くときに選択状態にするワークスペースパスを決定する。
/// アクティブなセッションがある場合はそのセッションのワークスペース（worktree ならメインリポジトリルート）を優先し、
/// なければ保存済みワークスペースが未設定のときだけ最新セッションのワークスペースへフォールバックする。
nonisolated func preferredNewSessionWorkspacePath(
    activeSessionCwd: String?,
    fallbackLatestCwd: String?,
    hasSavedWorkspacePath: Bool,
    resolvedRoots: [String: String] = [:]
) -> String? {
    for case let rawCwd? in [activeSessionCwd, hasSavedWorkspacePath ? nil : fallbackLatestCwd] {
        let normalized = normalizeWorkspacePath(rawCwd)
        if !normalized.isEmpty {
            return resolvedWorkspaceRoot(
                for: rawCwd,
                normalizedCwd: normalized,
                resolvedRoots: resolvedRoots
            )
        }
    }
    return nil
}

/// セッション一覧をプロジェクト（フォルダ）ごとにグルーピングする。
/// グループはフォルダ名のアルファベット順（フォルダ未設定グループは末尾）で固定し、
/// グループ内セッションの順序は元のセッション一覧の出現順（最新順）を保つ。
nonisolated func groupSessionsByProject(
    _ sessions: [ACPSessionSummary],
    resolvedRoots: [String: String] = [:],
    worktreesBaseDirectory: String = defaultWorktreesBaseDirectory()
) -> [SessionProjectGroup] {
    guard !sessions.isEmpty else { return [] }

    var rootsBySlug: [String: Set<String>] = [:]
    for session in sessions {
        let normalizedCwd = normalizeWorkspacePath(session.cwd)
        guard !normalizedCwd.isEmpty else { continue }
        let resolved = resolvedWorkspaceRoot(
            for: session.cwd,
            normalizedCwd: normalizedCwd,
            resolvedRoots: resolvedRoots
        )
        if !isManagedWorktreePath(resolved, baseDirectory: worktreesBaseDirectory) {
            let folderName = URL(fileURLWithPath: resolved).lastPathComponent
            if !folderName.isEmpty {
                rootsBySlug[sanitizeWorktreeSlug(folderName), default: []].insert(resolved)
            }
        }
    }

    var groupsById: [String: (displayName: String, workspacePath: String?, sessions: [ACPSessionSummary])] = [:]

    for session in sessions {
        let normalizedCwd = normalizeWorkspacePath(session.cwd)
        let id: String
        let displayName: String
        let workspacePath: String?

        if normalizedCwd.isEmpty {
            id = ""
            displayName = ""
            workspacePath = nil
        } else {
            let resolved = resolvedWorkspaceRoot(
                for: session.cwd,
                normalizedCwd: normalizedCwd,
                resolvedRoots: resolvedRoots
            )
            if let managedSlug = managedWorktreeRepositorySlug(for: resolved, baseDirectory: worktreesBaseDirectory) {
                if let matchingRoots = rootsBySlug[managedSlug],
                   matchingRoots.count == 1,
                   let uniqueRoot = matchingRoots.first {
                    id = uniqueRoot
                    let folder = URL(fileURLWithPath: uniqueRoot).lastPathComponent
                    displayName = folder.isEmpty ? uniqueRoot : folder
                    workspacePath = uniqueRoot
                } else {
                    id = "worktree:\(managedSlug)"
                    displayName = managedSlug
                    workspacePath = nil
                }
            } else {
                id = resolved
                let folder = URL(fileURLWithPath: resolved).lastPathComponent
                displayName = folder.isEmpty ? resolved : folder
                workspacePath = resolved
            }
        }

        if groupsById[id] != nil {
            groupsById[id]?.sessions.append(session)
        } else {
            groupsById[id] = (displayName: displayName, workspacePath: workspacePath, sessions: [session])
        }
    }

    var result = groupsById.map { id, group in
        SessionProjectGroup(
            id: id,
            displayName: group.displayName,
            workspacePath: group.workspacePath,
            sessions: group.sessions
        )
    }
    result.sort { lhs, rhs in
        if lhs.displayName.isEmpty != rhs.displayName.isEmpty {
            return !lhs.displayName.isEmpty
        }
        let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }
    return result
}

nonisolated enum SessionNavigationDirection: Equatable, Sendable {
    case previous
    case next
}

/// サイドバーに表示中のセッションを上から順にフラットな配列で返す。
/// 折りたたまれているプロジェクトグループや、閉じているアーカイブセクションのセッションは含めない。
nonisolated func visibleSidebarSessions(
    groupedActiveSessions: [SessionProjectGroup],
    collapsedProjectGroupIds: Set<String>,
    archivedSessions: [ACPSessionSummary],
    isArchivedExpanded: Bool
) -> [ACPSessionSummary] {
    var result: [ACPSessionSummary] = []
    for group in groupedActiveSessions where !collapsedProjectGroupIds.contains(group.id) {
        result.append(contentsOf: group.sessions)
    }
    if isArchivedExpanded {
        result.append(contentsOf: archivedSessions)
    }
    return result
}

/// 表示中のセッション一覧において、現在の選択から指定方向へ 1 つ移動した先のセッションを返す。
/// 現在の選択が一覧にない場合は、下方向なら先頭、上方向なら末尾を返す。端にいる場合は nil を返す。
nonisolated func adjacentSession(
    in visibleSessions: [ACPSessionSummary],
    currentSessionId: String?,
    direction: SessionNavigationDirection
) -> ACPSessionSummary? {
    guard !visibleSessions.isEmpty else { return nil }
    if let currentSessionId,
       let currentIndex = visibleSessions.firstIndex(where: { $0.sessionId == currentSessionId }) {
        switch direction {
        case .previous:
            return currentIndex > 0 ? visibleSessions[currentIndex - 1] : nil
        case .next:
            return currentIndex + 1 < visibleSessions.count ? visibleSessions[currentIndex + 1] : nil
        }
    }
    switch direction {
    case .previous:
        return visibleSessions.last
    case .next:
        return visibleSessions.first
    }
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

/// キューから取り出したプロンプトを現在の入力欄の下書きと画像へ戻す純粋関数。
/// 既存の下書きや添付画像がある場合は失わないよう連結する。
nonisolated func mergeRecalledQueuedPrompt(
    _ recalled: QueuedPrompt,
    intoText currentText: String,
    images currentImages: [ACPImageContent]
) -> (text: String, images: [ACPImageContent]) {
    let hasCurrentText = !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let hasRecalledText = !recalled.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let mergedText: String
    if !hasCurrentText {
        mergedText = recalled.text
    } else if !hasRecalledText {
        mergedText = currentText
    } else {
        mergedText = "\(recalled.text)\n\(currentText)"
    }
    return (text: mergedText, images: recalled.images + currentImages)
}

/// モデル変更で選択肢が変わるため、毎回 ACP の最新の応答から次の差分を選ぶ。
nonisolated func nextConfigUpdate(
    desired: [String: String],
    current: [ACPConfigOption]
) -> (configId: String, value: String)? {
    let changes = current.filter { option in
        guard let value = desired[option.id], value != option.currentValue else { return false }
        return isValidConfigChoice(value, for: option)
    }
    guard let option = configOption(matchingCategory: "model", in: changes) ?? changes.first,
          let value = desired[option.id] else { return nil }
    return (option.id, value)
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
    showThoughts: Bool = true,
    hideStreamingTrailingAgentMessage: Bool = false
) -> [TimelineDisplayEntry] {
    let itemsToDisplay: ArraySlice<TimelineItem>
    if hideStreamingTrailingAgentMessage, case .agentMessage = items.last {
        itemsToDisplay = items.dropLast()
    } else {
        itemsToDisplay = items[...]
    }

    var entries: [TimelineDisplayEntry] = []
    var pendingTools: [ToolCallState] = []

    func flushPendingTools() {
        guard let first = pendingTools.first else { return }
        entries.append(.toolCallGroup(id: "tool-group-\(first.toolCallId)", toolCalls: pendingTools))
        pendingTools.removeAll()
    }

    for item in itemsToDisplay {
        if isChecklistTimelineItem(item) { continue }
        if !showThoughts, case .agentThought = item { continue }
        if case .toolCall(let state, _) = item, !isAskQuestionToolCall(state) {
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
    case subagent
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
    // agy のサブエージェント系・manage_task は kind が other なので、名前で専用カテゴリとして数える。
    if agySubagentInvocation(of: call) != nil
        || agySubagentManagementAction(of: call) != nil
        || call.name == "define_subagent" {
        return .subagent
    }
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
        let isActive = calls.contains { $0.status.isActive }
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

nonisolated enum ToolCallGroupStatus: Equatable, Sendable {
    case active
    case failed
    case completed
}

nonisolated func toolCallGroupStatus(_ toolCalls: [ToolCallState]) -> ToolCallGroupStatus {
    if toolCalls.contains(where: { $0.status.isActive }) {
        return .active
    }
    if toolCalls.last?.status == .failed {
        return .failed
    }
    return .completed
}

nonisolated func toolCallDuration(_ toolCall: ToolCallState) -> TimeInterval? {
    guard !toolCall.status.isActive,
          let startedAt = toolCall.startedAt,
          let completedAt = toolCall.completedAt else {
        return nil
    }
    let duration = completedAt.timeIntervalSince(startedAt)
    return duration > 0 ? duration : nil
}

nonisolated func toolCallGroupStartDate(_ toolCalls: [ToolCallState]) -> Date? {
    toolCalls.compactMap(\.startedAt).min()
}

nonisolated func toolCallGroupDuration(_ toolCalls: [ToolCallState]) -> TimeInterval? {
    guard !toolCalls.contains(where: { $0.status.isActive }),
          let earliestStart = toolCallGroupStartDate(toolCalls),
          let latestEnd = toolCalls.compactMap(\.completedAt).max() else {
        return nil
    }
    let duration = latestEnd.timeIntervalSince(earliestStart)
    return duration > 0 ? duration : nil
}

nonisolated enum ToolCallGroupRow: Identifiable, Equatable, Sendable {
    case toolCall(ToolCallState)
    case thinking(id: String, duration: TimeInterval)

    var id: String {
        switch self {
        case .toolCall(let call): return call.id
        case .thinking(let id, _): return id
        }
    }
}

/// グループ展開時の表示行を組み立てる。
/// 直前までのツール完了時刻と次のツール開始時刻の間に空白がある箇所へ、思考の経過時間行を挟む。
nonisolated func toolCallGroupRows(_ toolCalls: [ToolCallState]) -> [ToolCallGroupRow] {
    let minimumThinkingGap: TimeInterval = 0.1
    var rows: [ToolCallGroupRow] = []
    var latestCompletedAt: Date?
    var hasActiveEarlierCall = false

    for call in toolCalls {
        if !hasActiveEarlierCall,
           let previousEnd = latestCompletedAt,
           let startedAt = call.startedAt {
            let gap = startedAt.timeIntervalSince(previousEnd)
            if gap >= minimumThinkingGap {
                rows.append(.thinking(id: "thinking-\(call.toolCallId)", duration: gap))
            }
        }

        rows.append(.toolCall(call))

        if call.status.isActive || call.completedAt == nil {
            hasActiveEarlierCall = true
        }
        if let completedAt = call.completedAt {
            if let existing = latestCompletedAt {
                latestCompletedAt = max(existing, completedAt)
            } else {
                latestCompletedAt = completedAt
            }
        }
    }

    return rows
}

/// 実行中セッションの「思考中...」インジケーターに表示する経過時間の基準時刻を返す。
/// ツール実行の完了後やプロンプト送信後など、現在の思考フェーズが始まった時刻を既存データから導出する。
nonisolated func thinkingStartedAt(for session: SessionState) -> Date? {
    guard session.isActivelyRunning else { return nil }

    let fallbackStart = session.responseMetrics.activePrompt?.sentAt
    var index = session.timeline.count - 1
    var earliestPhaseTimestamp: Date?

    while index >= 0 {
        switch session.timeline[index] {
        case .agentThought(_, _, let timestamp), .plan(_, _, let timestamp):
            if let timestamp {
                earliestPhaseTimestamp = timestamp
            }
            index -= 1
            continue
        default:
            break
        }
        break
    }

    guard index >= 0 else {
        return fallbackStart ?? earliestPhaseTimestamp
    }

    switch session.timeline[index] {
    case .toolCall:
        var trailingCalls: [ToolCallState] = []
        while index >= 0, case .toolCall(let call, _) = session.timeline[index] {
            trailingCalls.append(call)
            index -= 1
        }
        let boundary = trailingCalls.contains { $0.status.isActive }
            ? toolCallGroupStartDate(trailingCalls)
            : trailingCalls.compactMap(\.completedAt).max()
        return boundary ?? fallbackStart

    case .userMessage(_, _, _, let timestamp),
         .agentMessage(_, _, let timestamp),
         .error(_, _, let timestamp):
        return timestamp ?? fallbackStart

    case .agentThought, .plan:
        return fallbackStart ?? earliestPhaseTimestamp
    }
}

private nonisolated func formatDuration(_ seconds: TimeInterval, tenthsCutoffTenths: Int) -> String {
    let clamped = max(0, seconds)
    let roundedTenths = Int((clamped * 10).rounded())
    if roundedTenths < tenthsCutoffTenths {
        return "\(roundedTenths / 10).\(roundedTenths % 10)s"
    }
    let totalSeconds = Int(clamped.rounded())
    if totalSeconds < 60 {
        return "\(totalSeconds)s"
    }
    if totalSeconds < 3600 {
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return remainingSeconds == 0 ? "\(minutes)m" : "\(minutes)m \(remainingSeconds)s"
    }
    let hours = totalSeconds / 3600
    let remainingMinutes = (totalSeconds % 3600) / 60
    return remainingMinutes == 0 ? "\(hours)h" : "\(hours)h \(remainingMinutes)m"
}

nonisolated func formatToolCallDuration(_ seconds: TimeInterval) -> String {
    formatDuration(seconds, tenthsCutoffTenths: 600)
}

/// 実行中の経過時間表示用フォーマット。10 秒未満は 0.1 秒単位、10 秒以降は 1 秒単位で表現する。
nonisolated func formatLiveDuration(_ seconds: TimeInterval) -> String {
    formatDuration(seconds, tenthsCutoffTenths: 100)
}

/// 実行中の経過時間表示の次回更新時刻を返す。10 秒未満は 0.1 秒間隔、10 秒以降（または低頻度モード）は 1 秒間隔。
nonisolated func nextLiveDurationTickDate(
    after date: Date,
    startDate: Date,
    lowFrequency: Bool = false
) -> Date {
    let elapsed = date.timeIntervalSince(startDate)
    if elapsed < 0 {
        return startDate
    }
    if !lowFrequency && elapsed < 10.0 {
        let nextTenth = Int(floor(elapsed * 10.0 + 1e-6)) + 1
        if nextTenth >= 100 {
            return startDate.addingTimeInterval(10.0)
        }
        return startDate.addingTimeInterval(Double(nextTenth) / 10.0)
    }
    let nextSecond = floor(elapsed + 1e-6) + 1.0
    return startDate.addingTimeInterval(nextSecond)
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

    case .subagent:
        let invocations = calls.compactMap { agySubagentInvocation(of: $0) }
        if invocations.count == 1, calls.count == 1 {
            let role = invocations[0].displayName
            return isActive
                ? localized("Launching \(role)", locale: locale)
                : localized("Launched \(role)", locale: locale)
        }
        if !invocations.isEmpty, invocations.count == calls.count {
            let invokedCount = invocations.count
            return isActive
                ? localized("Launching \(invokedCount) subagents", locale: locale)
                : localized("Launched \(invokedCount) subagents", locale: locale)
        }
        return localized("Managed \(count) subagent actions", locale: locale)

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
/// 拡張子が画像でないファイルでも、事前に中身が画像と判明したパス（`resolvedImagePaths`）があれば対象に含める。
nonisolated func toolCallThumbnails(
    for toolCall: ToolCallState,
    cwd: String? = nil,
    resolvedImagePaths: Set<String> = []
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

    for url in readToolCallFileURLs(for: toolCall, cwd: cwd) {
        let normalizedPath = url.standardizedFileURL.path
        guard hasImageFilenameExtension(url) || resolvedImagePaths.contains(normalizedPath) else {
            continue
        }
        if seenFilePaths.insert(normalizedPath).inserted {
            result.append(.file(url))
        }
    }

    return result
}

nonisolated func toolCallGroupThumbnails(
    for toolCalls: [ToolCallState],
    cwd: String? = nil,
    resolvedImagePaths: Set<String> = []
) -> [ToolCallThumbnail] {
    var result: [ToolCallThumbnail] = []
    var seenIDs = Set<String>()
    var seenFilePaths = Set<String>()

    for toolCall in toolCalls {
        for thumbnail in toolCallThumbnails(for: toolCall, cwd: cwd, resolvedImagePaths: resolvedImagePaths) {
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

/// 拡張子からは画像と断定できないが、読み込みコマンドの対象になっているローカルファイル URL を返す。
/// 呼び出し側で非同期にファイル内容を確認し、画像であれば `resolvedImagePaths` 経由でサムネイル表示する。
nonisolated func toolCallCandidateImageFileURLs(
    for toolCall: ToolCallState,
    cwd: String? = nil
) -> [URL] {
    toolCallGroupCandidateImageFileURLs(for: [toolCall], cwd: cwd)
}

nonisolated func toolCallGroupCandidateImageFileURLs(
    for toolCalls: [ToolCallState],
    cwd: String? = nil
) -> [URL] {
    var seenFilePaths = Set<String>()
    for toolCall in toolCalls where toolCall.status != .failed {
        for image in toolCall.images {
            if let fileURL = ToolCallThumbnail.inline(image).fileURL {
                seenFilePaths.insert(fileURL.standardizedFileURL.path)
            }
        }
    }

    var candidates: [URL] = []
    for toolCall in toolCalls {
        for url in readToolCallFileURLs(for: toolCall, cwd: cwd) {
            guard !hasImageFilenameExtension(url) else { continue }
            let normalizedPath = url.standardizedFileURL.path
            if seenFilePaths.insert(normalizedPath).inserted {
                candidates.append(url)
            }
        }
    }
    return candidates
}

private nonisolated func readToolCallFileURLs(
    for toolCall: ToolCallState,
    cwd: String?
) -> [URL] {
    guard toolCall.status != .failed, isImageReadToolCall(toolCall) else {
        return []
    }
    var urls = toolCall.locations.compactMap { resolveLocalFileURL(from: $0, cwd: cwd) }
    if urls.isEmpty,
       let inputPath = extractInputFilePath(from: toolCall.rawInput),
       let url = resolveLocalFileURL(from: inputPath, cwd: cwd) {
        urls.append(url)
    }
    return urls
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

nonisolated func resolveLocalFileURL(from rawPath: String, cwd: String?) -> URL? {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    if trimmed.hasPrefix("file://") {
        guard let parsed = URL(string: trimmed), parsed.isFileURL else { return nil }
        return parsed
    } else if trimmed.hasPrefix("/") {
        return URL(filePath: trimmed)
    } else if let cwd, !cwd.isEmpty {
        return URL(filePath: cwd).appending(path: trimmed)
    } else {
        return nil
    }
}

private nonisolated func hasImageFilenameExtension(_ url: URL) -> Bool {
    let ext = url.pathExtension
    guard !ext.isEmpty,
          let type = UTType(filenameExtension: ext) else {
        return false
    }
    return type.conforms(to: .image)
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
