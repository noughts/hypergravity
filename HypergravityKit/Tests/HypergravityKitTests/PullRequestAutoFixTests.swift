import Foundation
import Testing
@testable import HypergravityKit

struct PullRequestAutoFixTests {
    private func makePR(
        number: Int = 6201,
        status: PullRequestStatus = .draft,
        mergeableState: PullRequestMergeableState = .unknown,
        headRefOid: String? = "sha-1",
        checks: PullRequestChecksSummary? = nil,
        reviews: [PullRequestReviewSummary] = [],
        unresolvedReviewCommentIds: [String] = [],
        unaddressedIssueCommentIds: [String] = []
    ) -> GitHubPullRequest {
        GitHubPullRequest(
            number: number,
            title: "Test PR #\(number)",
            url: URL(string: "https://github.com/smartnews/wanderland/pull/\(number)")!,
            status: status,
            mergeableState: mergeableState,
            headRefName: "feat/test",
            headRefOid: headRefOid,
            checks: checks,
            reviews: reviews,
            unresolvedReviewCommentIds: unresolvedReviewCommentIds,
            unaddressedIssueCommentIds: unaddressedIssueCommentIds
        )
    }

    @Test func triggersOnCompletedFailedChecksAndPassedTransitions() throws {
        let pendingPR = makePR(
            checks: PullRequestChecksSummary(passed: 10, failed: 2, pending: 1, skipped: 0)
        )
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: pendingPR,
                record: PullRequestAutoFixRecord()
            ) == nil
        )

        // 初回でも CI 失敗は通知する
        let completedFailedPR = makePR(
            checks: PullRequestChecksSummary(passed: 36, failed: 2, pending: 0, skipped: 0)
        )
        let trigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: completedFailedPR,
                record: PullRequestAutoFixRecord()
            )
        )
        #expect(trigger.ciEvent == .failed(count: 2))
        #expect(trigger.newReviewCommentIds.isEmpty)
        #expect(trigger.newIssueCommentIds.isEmpty)

        // 同じ headRefOid・同じ失敗結果に対しては二重発火しない
        let recorded = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: trigger)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: completedFailedPR,
                record: recorded
            ) == nil
        )

        // 同じ headRefOid でも Re-run で全通過に変わったら通知する
        let rerunPassedPR = makePR(
            checks: PullRequestChecksSummary(passed: 38, failed: 0, pending: 0, skipped: 0)
        )
        let passedTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: rerunPassedPR,
                record: recorded
            )
        )
        #expect(passedTrigger.ciEvent == .passed(total: 38))

        // 新しいコミットが push されて再度 CI が失敗したら再発火する
        let recordedPassed = recordingPullRequestAutoFix(recorded, trigger: passedTrigger)
        let nextCommitPR = makePR(
            headRefOid: "sha-2",
            checks: PullRequestChecksSummary(passed: 37, failed: 1, pending: 0, skipped: 0)
        )
        let nextTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: nextCommitPR,
                record: recordedPassed
            )
        )
        #expect(nextTrigger.ciEvent == .failed(count: 1))
    }

    @Test func skipsInitialPassedChecksButNotifiesAfterBaseline() throws {
        let alreadyPassedPR = makePR(
            checks: PullRequestChecksSummary(passed: 35, failed: 0, pending: 0, skipped: 0)
        )
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: alreadyPassedPR,
                record: PullRequestAutoFixRecord()
            ) == nil
        )

        let baseline = recordingPullRequestBaseline(PullRequestAutoFixRecord(), pullRequest: alreadyPassedPR)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: alreadyPassedPR,
                record: baseline
            ) == nil
        )

        // 新しいコミットで全通過したら通知する
        let nextCommitPassedPR = makePR(
            headRefOid: "sha-2",
            checks: PullRequestChecksSummary(passed: 35, failed: 0, pending: 0, skipped: 0)
        )
        let trigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: nextCommitPassedPR,
                record: baseline
            )
        )
        #expect(trigger.ciEvent == .passed(total: 35))
    }

    @Test func triggersOnNewReviewsAndDismissalAfterBaseline() throws {
        let copilotReview = PullRequestReviewSummary(
            id: "PRR_copilot",
            state: .commented,
            authorLogin: "copilot-pull-request-reviewer"
        )
        let initialPR = makePR(reviews: [copilotReview])

        // 初回は既存レビューをベースライン記録のみで通知しない
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: initialPR,
                record: PullRequestAutoFixRecord()
            ) == nil
        )
        let baseline = recordingPullRequestBaseline(PullRequestAutoFixRecord(), pullRequest: initialPR)

        // 新しい APPROVED レビューを検知する
        let approvedReview = PullRequestReviewSummary(
            id: "PRR_alice",
            state: .approved,
            authorLogin: "alice"
        )
        let approvedPR = makePR(reviews: [copilotReview, approvedReview])
        let approvedTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: approvedPR,
                record: baseline
            )
        )
        #expect(approvedTrigger.newReviews == [approvedReview])

        // 同じレビューが DISMISSED に変わったら再検知する
        let recordedApproved = recordingPullRequestAutoFix(baseline, trigger: approvedTrigger)
        let dismissedReview = PullRequestReviewSummary(
            id: "PRR_alice",
            state: .dismissed,
            authorLogin: "alice"
        )
        let dismissedPR = makePR(reviews: [copilotReview, dismissedReview])
        let dismissedTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: dismissedPR,
                record: recordedApproved
            )
        )
        #expect(dismissedTrigger.newReviews == [dismissedReview])
    }

    @Test func triggersOnStatusTransitionsAndIgnoresQueuePositionChangesOrInitialTerminalPRs() throws {
        // 初回から merged / closed の PR は通知しない
        for terminalStatus in [PullRequestStatus.merged, .closed] {
            let terminalPR = makePR(
                status: terminalStatus,
                checks: PullRequestChecksSummary(passed: 0, failed: 1, pending: 0, skipped: 0),
                unresolvedReviewCommentIds: ["PRRC_1"],
                unaddressedIssueCommentIds: ["IC_1"]
            )
            #expect(
                evaluatePullRequestAutoFix(
                    sessionId: "s1",
                    cwd: "/repo/a",
                    pullRequest: terminalPR,
                    record: PullRequestAutoFixRecord()
                ) == nil
            )
        }

        // draft -> open (Ready for review)
        let draftPR = makePR(status: .draft)
        let baseline = recordingPullRequestBaseline(PullRequestAutoFixRecord(), pullRequest: draftPR)

        let openPR = makePR(status: .open)
        let readyTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: openPR,
                record: baseline
            )
        )
        #expect(readyTrigger.statusChange == PullRequestStatusChange(from: .draft, to: .open))

        // open -> inMergeQueue
        let recordedOpen = recordingPullRequestAutoFix(baseline, trigger: readyTrigger)
        let queued3PR = makePR(status: .inMergeQueue(position: 3))
        let queuedTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: queued3PR,
                record: recordedOpen
            )
        )
        #expect(queuedTrigger.statusChange == PullRequestStatusChange(from: .open, to: .inMergeQueue(position: 3)))

        // マージキュー順位の変化だけでは通知しない
        let recordedQueued = recordingPullRequestAutoFix(recordedOpen, trigger: queuedTrigger)
        let queued1PR = makePR(status: .inMergeQueue(position: 1))
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: queued1PR,
                record: recordedQueued
            ) == nil
        )

        // inMergeQueue -> merged は 1 回通知し、それ以降は通知しない
        let mergedPR = makePR(
            status: .merged,
            unresolvedReviewCommentIds: ["PRRC_ignored_after_merge"]
        )
        let mergedTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: mergedPR,
                record: recordedQueued
            )
        )
        #expect(mergedTrigger.statusChange == PullRequestStatusChange(from: .inMergeQueue(position: 3), to: .merged))
        #expect(mergedTrigger.newReviewCommentIds.isEmpty)

        let recordedMerged = recordingPullRequestAutoFix(recordedQueued, trigger: mergedTrigger)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: mergedPR,
                record: recordedMerged
            ) == nil
        )
    }

    @Test func triggersOnReviewAndIssueCommentsAndDeduplicatesHandledIds() throws {
        let pr = makePR(
            status: .open,
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 0),
            unresolvedReviewCommentIds: ["PRRC_1"],
            unaddressedIssueCommentIds: ["IC_1"]
        )

        let first = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: pr,
                record: PullRequestAutoFixRecord()
            )
        )
        #expect(first.ciEvent == nil)
        #expect(first.newReviewCommentIds == ["PRRC_1"])
        #expect(first.newIssueCommentIds == ["IC_1"])

        let recorded = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: first)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: pr,
                record: recorded
            ) == nil
        )

        let withNewComment = makePR(
            status: .open,
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 0),
            unresolvedReviewCommentIds: ["PRRC_1", "PRRC_2"],
            unaddressedIssueCommentIds: ["IC_1"]
        )
        let second = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: withNewComment,
                record: recorded
            )
        )
        #expect(second.newReviewCommentIds == ["PRRC_2"])
        #expect(second.newIssueCommentIds.isEmpty)
    }

    @Test func resolvesBackgroundSessionsRecordsBaselinesAndSkipsArchivedOrBusy() {
        let sessions = [
            ACPSessionSummary(sessionId: "s-archived", cwd: "/repo/archived", title: "Archived", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-bg", cwd: "/repo/bg", title: "Background", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-clean", cwd: "/repo/clean", title: "Clean", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-shared-latest", cwd: "/repo/shared", title: "Shared Latest", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-shared-active", cwd: "/repo/shared", title: "Shared Active", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-running", cwd: "/repo/running", title: "Running", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-running-conflict", cwd: "/repo/running-conflict", title: "Running Conflict", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-loading", cwd: "/repo/loading", title: "Loading", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-inflight", cwd: "/repo/inflight", title: "InFlight", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-errored", cwd: "/repo/errored", title: "Errored", updatedAt: nil)
        ]

        let failingPR = makePR(
            number: 6201,
            checks: PullRequestChecksSummary(passed: 5, failed: 1, pending: 0, skipped: 0),
            unresolvedReviewCommentIds: ["PRRC_1"]
        )
        let cleanPR = makePR(
            number: 6202,
            status: .open,
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 0)
        )
        let runningCleanPR = makePR(
            number: 6203,
            status: .open,
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 0)
        )
        let runningConflictPR = makePR(
            number: 6204,
            status: .open,
            mergeableState: .conflicting,
            headRefOid: "sha-conflict"
        )

        let pullRequestsByCwd: [String: GitHubPullRequest] = [
            "/repo/archived": failingPR,
            "/repo/bg": failingPR,
            "/repo/clean": cleanPR,
            "/repo/shared": failingPR,
            "/repo/running": runningCleanPR,
            "/repo/running-conflict": runningConflictPR,
            "/repo/loading": failingPR,
            "/repo/inflight": failingPR,
            "/repo/errored": failingPR
        ]

        let loadedSessions: [String: SessionState] = [
            "s-running": SessionState(sessionId: "s-running", cwd: "/repo/running", isRunning: true),
            "s-running-conflict": SessionState(sessionId: "s-running-conflict", cwd: "/repo/running-conflict", isRunning: true),
            "s-shared-active": SessionState(sessionId: "s-shared-active", cwd: "/repo/shared", isRunning: false),
            "s-errored": SessionState(sessionId: "s-errored", cwd: "/repo/errored", errorMessage: "load failed")
        ]

        let resolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: pullRequestsByCwd,
            sessions: sessions,
            archivedSessionIds: ["s-archived"],
            activeSessionId: "s-shared-active",
            loadedSessions: loadedSessions,
            loadingSessionIds: ["s-loading"],
            inFlightAutoFixSessionIds: ["s-inflight"],
            recordsByPullRequestURL: [:]
        )

        #expect(resolution.triggers.map(\.sessionId) == ["s-bg", "s-shared-active", "s-running-conflict"])
        #expect(resolution.triggers.last?.hasMergeConflict == true)
        #expect(resolution.baselineUpdatesByURL[cleanPR.url]?.hasBaseline == true)
        #expect(resolution.baselineUpdatesByURL[cleanPR.url]?.lastStatus == .open)
        // 実行中セッションの PR も評価対象（通知はステア送信されるためベースラインも進める）
        #expect(resolution.baselineUpdatesByURL[runningCleanPR.url]?.hasBaseline == true)
    }

    @Test func triggersOnMergeConflictDeduplicatesAcrossUnknownAndRetriggersAfterResolutionOrNewCommit() throws {
        // 初回でもコンフリクトは通知する
        let conflictingPR = makePR(status: .open, mergeableState: .conflicting, headRefOid: "sha-1")
        let first = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: conflictingPR,
                record: PullRequestAutoFixRecord()
            )
        )
        #expect(first.hasMergeConflict)

        // 同じ headRefOid でコンフリクト継続中は二重発火しない
        let recorded = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: first)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: conflictingPR,
                record: recorded
            ) == nil
        )

        // 一時的に UNKNOWN になってから同じ headRefOid で CONFLICTING に戻っても二重発火しない
        let unknownPR = makePR(status: .open, mergeableState: .unknown, headRefOid: "sha-1")
        let afterUnknown = recordingPullRequestBaseline(recorded, pullRequest: unknownPR)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: conflictingPR,
                record: afterUnknown
            ) == nil
        )

        // 新しいコミットが push されてまだコンフリクトしている場合は再発火する
        let nextCommitConflictingPR = makePR(status: .open, mergeableState: .conflicting, headRefOid: "sha-2")
        let second = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: nextCommitConflictingPR,
                record: afterUnknown
            )
        )
        #expect(second.hasMergeConflict)

        // 一度 MERGEABLE に解消された後、同じ headRefOid のまま再度コンフリクトしたら再発火する
        let recordedSecond = recordingPullRequestAutoFix(afterUnknown, trigger: second)
        let mergeablePR = makePR(status: .open, mergeableState: .mergeable, headRefOid: "sha-2")
        let afterMergeable = recordingPullRequestBaseline(recordedSecond, pullRequest: mergeablePR)
        let reconflicted = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: nextCommitConflictingPR,
                record: afterMergeable
            )
        )
        #expect(reconflicted.hasMergeConflict)

        // headRefOid が nil でも初回発火・二重抑止・MERGEABLE 後の再発火が機能する
        let noOidConflictingPR = makePR(status: .open, mergeableState: .conflicting, headRefOid: nil)
        let noOidFirst = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: noOidConflictingPR,
                record: PullRequestAutoFixRecord()
            )
        )
        #expect(noOidFirst.hasMergeConflict)
        let noOidRecorded = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: noOidFirst)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: noOidConflictingPR,
                record: noOidRecorded
            ) == nil
        )
        let noOidMergeable = recordingPullRequestBaseline(
            noOidRecorded,
            pullRequest: makePR(status: .open, mergeableState: .mergeable, headRefOid: nil)
        )
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: noOidConflictingPR,
                record: noOidMergeable
            )?.hasMergeConflict == true
        )

        // merged / closed の PR は通知しない
        for terminalStatus in [PullRequestStatus.merged, .closed] {
            let terminalPR = makePR(status: terminalStatus, mergeableState: .conflicting, headRefOid: "sha-3")
            #expect(
                evaluatePullRequestAutoFix(
                    sessionId: "s1",
                    cwd: "/repo/a",
                    pullRequest: terminalPR,
                    record: PullRequestAutoFixRecord()
                ) == nil
            )
        }
    }

    @Test func buildsConcisePromptWithAllDetectedEvents() {
        let trigger = PullRequestAutoFixTrigger(
            sessionId: "s1",
            cwd: "/repo/a",
            pullRequest: makePR(number: 6201),
            statusChange: PullRequestStatusChange(from: .draft, to: .open),
            hasMergeConflict: true,
            ciEvent: .passed(total: 35),
            newReviews: [
                PullRequestReviewSummary(id: "PRR_1", state: .approved, authorLogin: "alice"),
                PullRequestReviewSummary(id: "PRR_2", state: .commented, authorLogin: "copilot-pull-request-reviewer")
            ],
            newReviewCommentIds: ["PRRC_1"],
            newIssueCommentIds: ["IC_1", "IC_2"]
        )

        let prompt = buildPullRequestAutoFixPrompt(for: trigger)
        let expected = """
        PR #6201 (https://github.com/smartnews/wanderland/pull/6201) updated:
        - Status changed: draft -> open
        - Merge conflicts detected
        - Review from @alice: APPROVED
        - Review from @copilot-pull-request-reviewer: COMMENTED
        - CI passed (35 checks)
        - 1 unresolved review comment
        - 2 unaddressed PR comments
        """
        #expect(prompt == expected)
    }

    @Test func resolvesAutoFixAcrossMultiplePullRequestsInSingleSession() throws {
        let cwdPR = makePR(
            number: 100,
            status: .open,
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 0)
        )
        let timelinePR = makePR(
            number: 200,
            status: .open,
            checks: PullRequestChecksSummary(passed: 8, failed: 1, pending: 0, skipped: 0)
        )
        let session = SessionState(
            sessionId: "s1",
            cwd: "/repo/a",
            timeline: [
                .agentMessage(id: "a1", text: "Created \(timelinePR.url.absoluteString)")
            ]
        )
        let summary = ACPSessionSummary(sessionId: "s1", cwd: "/repo/a", title: "Multi PR", updatedAt: nil)

        let resolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: ["/repo/a": cwdPR],
            pullRequestsByRef: [timelinePR.ref!: timelinePR],
            sessions: [summary],
            archivedSessionIds: [],
            activeSessionId: "s1",
            loadedSessions: ["s1": session],
            loadingSessionIds: [],
            inFlightAutoFixSessionIds: [],
            recordsByPullRequestURL: [:]
        )

        #expect(resolution.triggers.count == 1)
        let trigger = try #require(resolution.triggers.first)
        #expect(trigger.sessionId == "s1")
        #expect(trigger.pullRequest.number == 200)
        #expect(trigger.ciEvent == .failed(count: 1))
        #expect(resolution.baselineUpdatesByURL[cwdPR.url]?.lastStatus == .open)
    }

    @Test func limitsToOneTriggerPerSessionWhenMultiplePullRequestsFailSimultaneously() throws {
        let firstPR = makePR(
            number: 100,
            status: .open,
            checks: PullRequestChecksSummary(passed: 5, failed: 1, pending: 0, skipped: 0)
        )
        let secondPR = makePR(
            number: 200,
            status: .open,
            checks: PullRequestChecksSummary(passed: 5, failed: 2, pending: 0, skipped: 0)
        )
        let session = SessionState(
            sessionId: "s1",
            cwd: "/repo/a",
            timeline: [
                .agentMessage(id: "a1", text: "Created \(secondPR.url.absoluteString)")
            ]
        )
        let summary = ACPSessionSummary(sessionId: "s1", cwd: "/repo/a", title: "Multi PR", updatedAt: nil)

        let firstResolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: ["/repo/a": firstPR],
            pullRequestsByRef: [secondPR.ref!: secondPR],
            sessions: [summary],
            archivedSessionIds: [],
            activeSessionId: "s1",
            loadedSessions: ["s1": session],
            loadingSessionIds: [],
            inFlightAutoFixSessionIds: [],
            recordsByPullRequestURL: [:]
        )
        #expect(firstResolution.triggers.count == 1)
        let firstTrigger = try #require(firstResolution.triggers.first)
        #expect(firstTrigger.pullRequest.number == 100)

        let updatedRecord = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: firstTrigger)
        let secondResolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: ["/repo/a": firstPR],
            pullRequestsByRef: [secondPR.ref!: secondPR],
            sessions: [summary],
            archivedSessionIds: [],
            activeSessionId: "s1",
            loadedSessions: ["s1": session],
            loadingSessionIds: [],
            inFlightAutoFixSessionIds: [],
            recordsByPullRequestURL: [firstPR.url: updatedRecord]
        )
        #expect(secondResolution.triggers.count == 1)
        #expect(secondResolution.triggers.first?.pullRequest.number == 200)
    }

    @Test func prefersActiveSessionWhenSamePullRequestAppearsInMultipleSessions() throws {
        let sharedPR = makePR(
            number: 300,
            status: .open,
            checks: PullRequestChecksSummary(passed: 5, failed: 1, pending: 0, skipped: 0)
        )
        let s1 = SessionState(
            sessionId: "s1",
            cwd: "/repo/a",
            timeline: [.userMessage(id: "u1", text: sharedPR.url.absoluteString)]
        )
        let s2 = SessionState(
            sessionId: "s2",
            cwd: "/repo/b",
            timeline: [.userMessage(id: "u2", text: sharedPR.url.absoluteString)]
        )
        let resolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: [:],
            pullRequestsByRef: [sharedPR.ref!: sharedPR],
            sessions: [
                ACPSessionSummary(sessionId: "s1", cwd: "/repo/a", title: "S1", updatedAt: nil),
                ACPSessionSummary(sessionId: "s2", cwd: "/repo/b", title: "S2", updatedAt: nil)
            ],
            archivedSessionIds: [],
            activeSessionId: "s2",
            loadedSessions: ["s1": s1, "s2": s2],
            loadingSessionIds: [],
            inFlightAutoFixSessionIds: [],
            recordsByPullRequestURL: [:]
        )
        #expect(resolution.triggers.count == 1)
        #expect(resolution.triggers.first?.sessionId == "s2")
    }

    @Test func ignoresUnrelatedRepositoryTimelinePullRequestsWhenRepositoriesByCwdIsProvided() {
        let projectPR = makePR(
            number: 50,
            status: .open,
            checks: PullRequestChecksSummary(passed: 5, failed: 0, pending: 0, skipped: 0)
        )
        let unrelatedPR = GitHubPullRequest(
            number: 4592,
            title: "Unrelated failing PR",
            url: URL(string: "https://github.com/microsoft/typescript-go/pull/4592")!,
            status: .open,
            headRefName: "tsc-build",
            headRefOid: "deadbeef",
            checks: PullRequestChecksSummary(passed: 0, failed: 1, pending: 0, skipped: 0)
        )
        let session = SessionState(
            sessionId: "s1",
            cwd: "/repo/a",
            timeline: [.agentMessage(id: "a1", text: "See \(unrelatedPR.url.absoluteString)")]
        )
        let resolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: ["/repo/a": projectPR],
            pullRequestsByRef: [unrelatedPR.ref!: unrelatedPR],
            repositoriesByCwd: [
                "/repo/a": [GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity")]
            ],
            sessions: [ACPSessionSummary(sessionId: "s1", cwd: "/repo/a", title: "S1", updatedAt: nil)],
            archivedSessionIds: [],
            activeSessionId: "s1",
            loadedSessions: ["s1": session],
            loadingSessionIds: [],
            inFlightAutoFixSessionIds: [],
            recordsByPullRequestURL: [:]
        )

        #expect(resolution.triggers.isEmpty)
        #expect(resolution.baselineUpdatesByURL[unrelatedPR.url] == nil)
    }
}
