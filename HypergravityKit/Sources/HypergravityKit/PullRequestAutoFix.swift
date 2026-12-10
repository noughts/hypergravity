import Foundation

nonisolated struct PullRequestAutoFixRecord: Equatable, Sendable {
    var handledFailedCIHeadOid: String?
    var handledReviewCommentIds: Set<String> = []
    var handledIssueCommentIds: Set<String> = []
}

nonisolated struct PullRequestAutoFixTrigger: Equatable, Sendable {
    let sessionId: String
    let cwd: String
    let pullRequest: GitHubPullRequest
    let failedChecksCount: Int
    let newReviewCommentIds: [String]
    let newIssueCommentIds: [String]
}

nonisolated func isAutoFixEligiblePullRequestStatus(_ status: PullRequestStatus) -> Bool {
    switch status {
    case .draft, .open:
        return true
    case .inMergeQueue, .merged, .closed:
        return false
    }
}

/// 1 つのセッションに紐づく PR 状態と処理済み記録から、AutoFix を発火すべきかを判定する。
nonisolated func evaluatePullRequestAutoFix(
    sessionId: String,
    cwd: String,
    pullRequest: GitHubPullRequest,
    record: PullRequestAutoFixRecord
) -> PullRequestAutoFixTrigger? {
    guard isAutoFixEligiblePullRequestStatus(pullRequest.status) else {
        return nil
    }

    let failedChecksCount: Int
    if let checks = pullRequest.checks,
       !checks.isPending,
       checks.failed > 0,
       let headOid = pullRequest.headRefOid,
       !headOid.isEmpty,
       record.handledFailedCIHeadOid != headOid {
        failedChecksCount = checks.failed
    } else {
        failedChecksCount = 0
    }

    let newReviewCommentIds = pullRequest.unresolvedReviewCommentIds.filter {
        !record.handledReviewCommentIds.contains($0)
    }
    let newIssueCommentIds = pullRequest.unaddressedIssueCommentIds.filter {
        !record.handledIssueCommentIds.contains($0)
    }

    guard failedChecksCount > 0 || !newReviewCommentIds.isEmpty || !newIssueCommentIds.isEmpty else {
        return nil
    }

    return PullRequestAutoFixTrigger(
        sessionId: sessionId,
        cwd: cwd,
        pullRequest: pullRequest,
        failedChecksCount: failedChecksCount,
        newReviewCommentIds: newReviewCommentIds,
        newIssueCommentIds: newIssueCommentIds
    )
}

/// 発火した AutoFix トリガーを処理済み記録へ反映する。
nonisolated func recordingPullRequestAutoFix(
    _ record: PullRequestAutoFixRecord,
    trigger: PullRequestAutoFixTrigger
) -> PullRequestAutoFixRecord {
    var next = record
    if trigger.failedChecksCount > 0, let headOid = trigger.pullRequest.headRefOid, !headOid.isEmpty {
        next.handledFailedCIHeadOid = headOid
    }
    next.handledReviewCommentIds.formUnion(trigger.newReviewCommentIds)
    next.handledIssueCommentIds.formUnion(trigger.newIssueCommentIds)
    return next
}

/// 未アーカイブのセッション一覧と取得済み PR 情報から、AutoFix を発火すべき対象一覧を算出する。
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
) -> [PullRequestAutoFixTrigger] {
    guard !pullRequestsByCwd.isEmpty else { return [] }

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
        }
    }

    return triggers
}

/// 検知した PR の異常・未対応コメントを `agy` に伝える最小限のプロンプトを生成する。
nonisolated func buildPullRequestAutoFixPrompt(for trigger: PullRequestAutoFixTrigger) -> String {
    var reasons: [String] = []
    if trigger.failedChecksCount > 0 {
        let label = trigger.failedChecksCount == 1 ? "check" : "checks"
        reasons.append("- CI failed (\(trigger.failedChecksCount) \(label))")
    }
    if !trigger.newReviewCommentIds.isEmpty {
        let count = trigger.newReviewCommentIds.count
        let label = count == 1 ? "comment" : "comments"
        reasons.append("- \(count) unresolved review \(label)")
    }
    if !trigger.newIssueCommentIds.isEmpty {
        let count = trigger.newIssueCommentIds.count
        let label = count == 1 ? "comment" : "comments"
        reasons.append("- \(count) unaddressed PR \(label)")
    }

    return """
    Auto-fix triggered for PR #\(trigger.pullRequest.number) (\(trigger.pullRequest.url.absoluteString)):
    \(reasons.joined(separator: "\n"))

    Please inspect the failing CI checks and unaddressed review/PR comments using `gh`, fix the issues, reply to and resolve addressed review threads, and push your changes.
    """
}
