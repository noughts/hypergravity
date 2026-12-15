import Foundation

nonisolated struct PullRequestStatusChange: Equatable, Sendable {
    let from: PullRequestStatus
    let to: PullRequestStatus
}

nonisolated enum PullRequestCIEvent: Equatable, Sendable {
    case passed(total: Int)
    case failed(count: Int)
}

nonisolated struct PullRequestAutoFixRecord: Equatable, Sendable {
    var lastStatus: PullRequestStatus?
    var handledCIHeadOid: String?
    var handledCIFailed: Bool?
    var handledMergeConflictKey: String?
    var handledReviewStatesById: [String: PullRequestReviewState] = [:]
    var handledReviewCommentIds: Set<String> = []
    var handledIssueCommentIds: Set<String> = []

    var hasBaseline: Bool { lastStatus != nil }
}

nonisolated struct PullRequestAutoFixTrigger: Equatable, Sendable {
    let sessionId: String
    let cwd: String
    let pullRequest: GitHubPullRequest
    let statusChange: PullRequestStatusChange?
    let hasMergeConflict: Bool
    let ciEvent: PullRequestCIEvent?
    let newReviews: [PullRequestReviewSummary]
    let newReviewCommentIds: [String]
    let newIssueCommentIds: [String]

    init(
        sessionId: String,
        cwd: String,
        pullRequest: GitHubPullRequest,
        statusChange: PullRequestStatusChange? = nil,
        hasMergeConflict: Bool = false,
        ciEvent: PullRequestCIEvent? = nil,
        newReviews: [PullRequestReviewSummary] = [],
        newReviewCommentIds: [String] = [],
        newIssueCommentIds: [String] = []
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.pullRequest = pullRequest
        self.statusChange = statusChange
        self.hasMergeConflict = hasMergeConflict
        self.ciEvent = ciEvent
        self.newReviews = newReviews
        self.newReviewCommentIds = newReviewCommentIds
        self.newIssueCommentIds = newIssueCommentIds
    }
}

nonisolated struct PullRequestAutoFixResolution: Equatable, Sendable {
    let triggers: [PullRequestAutoFixTrigger]
    let baselineUpdatesByURL: [URL: PullRequestAutoFixRecord]
}

nonisolated func isSamePullRequestStatusKind(_ lhs: PullRequestStatus, _ rhs: PullRequestStatus) -> Bool {
    switch (lhs, rhs) {
    case (.draft, .draft),
         (.open, .open),
         (.inMergeQueue, .inMergeQueue),
         (.merged, .merged),
         (.closed, .closed):
        return true
    default:
        return false
    }
}

private nonisolated func completedCIResult(
    for pullRequest: GitHubPullRequest
) -> (headOid: String, checks: PullRequestChecksSummary)? {
    guard let checks = pullRequest.checks,
          !checks.isPending,
          checks.total > 0,
          let headOid = pullRequest.headRefOid,
          !headOid.isEmpty else {
        return nil
    }
    return (headOid, checks)
}

private nonisolated func evaluateCIEvent(
    for pullRequest: GitHubPullRequest,
    record: PullRequestAutoFixRecord
) -> PullRequestCIEvent? {
    guard let (headOid, checks) = completedCIResult(for: pullRequest) else {
        return nil
    }
    let isFailed = checks.failed > 0
    guard record.handledCIHeadOid != headOid || record.handledCIFailed != isFailed else {
        return nil
    }
    if isFailed {
        return .failed(count: checks.failed)
    }
    return record.hasBaseline ? .passed(total: checks.total) : nil
}

private nonisolated func evaluateMergeConflict(
    for pullRequest: GitHubPullRequest,
    record: PullRequestAutoFixRecord
) -> Bool {
    guard pullRequest.hasMergeConflict else {
        return false
    }
    return record.handledMergeConflictKey != (pullRequest.headRefOid ?? "")
}

/// 1 つのセッションに紐づく PR 状態と既読ベースラインから、エージェントへ通知すべき PR イベントを判定する。
nonisolated func evaluatePullRequestAutoFix(
    sessionId: String,
    cwd: String,
    pullRequest: GitHubPullRequest,
    record: PullRequestAutoFixRecord
) -> PullRequestAutoFixTrigger? {
    let statusChange: PullRequestStatusChange?
    if let previousStatus = record.lastStatus,
       !isSamePullRequestStatusKind(previousStatus, pullRequest.status) {
        statusChange = PullRequestStatusChange(from: previousStatus, to: pullRequest.status)
    } else {
        statusChange = nil
    }

    guard isOpenPullRequestStatus(pullRequest.status) else {
        guard let statusChange else { return nil }
        return PullRequestAutoFixTrigger(
            sessionId: sessionId,
            cwd: cwd,
            pullRequest: pullRequest,
            statusChange: statusChange
        )
    }

    let hasMergeConflict = evaluateMergeConflict(for: pullRequest, record: record)
    let ciEvent = evaluateCIEvent(for: pullRequest, record: record)

    let newReviews: [PullRequestReviewSummary]
    if record.hasBaseline {
        newReviews = pullRequest.reviews.filter { review in
            record.handledReviewStatesById[review.id] != review.state
        }
    } else {
        newReviews = []
    }

    let newReviewCommentIds = pullRequest.unresolvedReviewCommentIds.filter {
        !record.handledReviewCommentIds.contains($0)
    }
    let newIssueCommentIds = pullRequest.unaddressedIssueCommentIds.filter {
        !record.handledIssueCommentIds.contains($0)
    }

    guard statusChange != nil
        || hasMergeConflict
        || ciEvent != nil
        || !newReviews.isEmpty
        || !newReviewCommentIds.isEmpty
        || !newIssueCommentIds.isEmpty else {
        return nil
    }

    return PullRequestAutoFixTrigger(
        sessionId: sessionId,
        cwd: cwd,
        pullRequest: pullRequest,
        statusChange: statusChange,
        hasMergeConflict: hasMergeConflict,
        ciEvent: ciEvent,
        newReviews: newReviews,
        newReviewCommentIds: newReviewCommentIds,
        newIssueCommentIds: newIssueCommentIds
    )
}

/// PR の現在状態を既読ベースラインとして記録する（未通知の初回状態や変化なしの観測結果を反映）。
nonisolated func recordingPullRequestBaseline(
    _ record: PullRequestAutoFixRecord,
    pullRequest: GitHubPullRequest
) -> PullRequestAutoFixRecord {
    var next = record
    next.lastStatus = pullRequest.status

    if let (headOid, checks) = completedCIResult(for: pullRequest) {
        next.handledCIHeadOid = headOid
        next.handledCIFailed = checks.failed > 0
    }

    if pullRequest.mergeableState == .mergeable {
        next.handledMergeConflictKey = nil
    }

    for review in pullRequest.reviews {
        next.handledReviewStatesById[review.id] = review.state
    }

    return next
}

/// 発火した PR イベント通知トリガーを処理済み記録・ベースラインへ反映する。
nonisolated func recordingPullRequestAutoFix(
    _ record: PullRequestAutoFixRecord,
    trigger: PullRequestAutoFixTrigger
) -> PullRequestAutoFixRecord {
    var next = recordingPullRequestBaseline(record, pullRequest: trigger.pullRequest)
    if trigger.hasMergeConflict {
        next.handledMergeConflictKey = trigger.pullRequest.headRefOid ?? ""
    }
    next.handledReviewCommentIds.formUnion(trigger.newReviewCommentIds)
    next.handledIssueCommentIds.formUnion(trigger.newIssueCommentIds)
    return next
}

/// 未アーカイブのセッション一覧と取得済み PR 情報から、通知すべきトリガーとベースライン更新対象を算出する。
/// 同じ `cwd` に複数セッションがある場合は、アクティブセッションを優先し、なければ先頭（最新）1 件のみを対象にする。
nonisolated func resolvePullRequestAutoFixTargets(
    pullRequestsByCwd: [String: GitHubPullRequest],
    sessions: [ACPSessionSummary],
    archivedSessionIds: Set<String>,
    activeSessionId: String?,
    loadedSessions: [String: SessionState],
    loadingSessionIds: Set<String>,
    inFlightAutoFixSessionIds: Set<String>,
    recordsByPullRequestURL: [URL: PullRequestAutoFixRecord]
) -> PullRequestAutoFixResolution {
    guard !pullRequestsByCwd.isEmpty else {
        return PullRequestAutoFixResolution(triggers: [], baselineUpdatesByURL: [:])
    }

    var representativeSessionIdByCwd: [String: String] = [:]
    var orderedCwds: [String] = []

    func registerCandidate(sessionId: String, rawCwd: String) {
        guard !archivedSessionIds.contains(sessionId) else { return }
        let normalized = normalizeWorkspacePath(rawCwd)
        guard !normalized.isEmpty, pullRequestsByCwd[normalized] != nil else { return }
        if representativeSessionIdByCwd[normalized] == nil {
            orderedCwds.append(normalized)
            representativeSessionIdByCwd[normalized] = sessionId
        } else if sessionId == activeSessionId {
            representativeSessionIdByCwd[normalized] = sessionId
        }
    }

    for summary in sessions {
        registerCandidate(sessionId: summary.sessionId, rawCwd: summary.cwd)
    }

    if let activeSessionId, let activeSession = loadedSessions[activeSessionId] {
        registerCandidate(sessionId: activeSessionId, rawCwd: activeSession.cwd)
    }

    var triggers: [PullRequestAutoFixTrigger] = []
    var baselineUpdatesByURL: [URL: PullRequestAutoFixRecord] = [:]

    for cwd in orderedCwds {
        guard let pullRequest = pullRequestsByCwd[cwd],
              let sessionId = representativeSessionIdByCwd[cwd],
              !loadingSessionIds.contains(sessionId),
              !inFlightAutoFixSessionIds.contains(sessionId) else {
            continue
        }
        if let loaded = loadedSessions[sessionId],
           loaded.isRunning || loaded.errorMessage != nil {
            continue
        }

        let record = recordsByPullRequestURL[pullRequest.url] ?? PullRequestAutoFixRecord()
        if let trigger = evaluatePullRequestAutoFix(
            sessionId: sessionId,
            cwd: cwd,
            pullRequest: pullRequest,
            record: record
        ) {
            triggers.append(trigger)
        } else {
            let updatedBaseline = recordingPullRequestBaseline(record, pullRequest: pullRequest)
            if updatedBaseline != record {
                baselineUpdatesByURL[pullRequest.url] = updatedBaseline
            }
        }
    }

    return PullRequestAutoFixResolution(
        triggers: triggers,
        baselineUpdatesByURL: baselineUpdatesByURL
    )
}

private nonisolated func pullRequestPromptStatusLabel(_ status: PullRequestStatus) -> String {
    switch status {
    case .draft:
        return "draft"
    case .open:
        return "open"
    case .inMergeQueue:
        return "in merge queue"
    case .merged:
        return "merged"
    case .closed:
        return "closed"
    }
}

/// 検知した PR の変化イベントを `agy` に伝える最小限のプロンプトを生成する。
nonisolated func buildPullRequestAutoFixPrompt(for trigger: PullRequestAutoFixTrigger) -> String {
    var events: [String] = []
    if let statusChange = trigger.statusChange {
        events.append("- Status changed: \(pullRequestPromptStatusLabel(statusChange.from)) -> \(pullRequestPromptStatusLabel(statusChange.to))")
    }
    if trigger.hasMergeConflict {
        events.append("- Merge conflicts detected")
    }
    for review in trigger.newReviews {
        events.append("- Review from @\(review.authorLogin): \(review.state.rawValue)")
    }
    if let ciEvent = trigger.ciEvent {
        switch ciEvent {
        case .passed(let total):
            let label = total == 1 ? "check" : "checks"
            events.append("- CI passed (\(total) \(label))")
        case .failed(let count):
            let label = count == 1 ? "check" : "checks"
            events.append("- CI failed (\(count) \(label))")
        }
    }
    if !trigger.newReviewCommentIds.isEmpty {
        let count = trigger.newReviewCommentIds.count
        let label = count == 1 ? "comment" : "comments"
        events.append("- \(count) unresolved review \(label)")
    }
    if !trigger.newIssueCommentIds.isEmpty {
        let count = trigger.newIssueCommentIds.count
        let label = count == 1 ? "comment" : "comments"
        events.append("- \(count) unaddressed PR \(label)")
    }

    return """
    PR #\(trigger.pullRequest.number) (\(trigger.pullRequest.url.absoluteString)) updated:
    \(events.joined(separator: "\n"))
    """
}
