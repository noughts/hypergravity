import Foundation
import Testing
@testable import HypergravityKit

struct PullRequestAutoFixTests {
    private func makePR(
        number: Int = 6201,
        status: PullRequestStatus = .draft,
        headRefOid: String? = "sha-1",
        checks: PullRequestChecksSummary? = nil,
        unresolvedReviewCommentIds: [String] = [],
        unaddressedIssueCommentIds: [String] = []
    ) -> GitHubPullRequest {
        GitHubPullRequest(
            number: number,
            title: "Test PR #\(number)",
            url: URL(string: "https://github.com/smartnews/wanderland/pull/\(number)")!,
            status: status,
            headRefName: "feat/test",
            headRefOid: headRefOid,
            checks: checks,
            unresolvedReviewCommentIds: unresolvedReviewCommentIds,
            unaddressedIssueCommentIds: unaddressedIssueCommentIds
        )
    }

    @Test func triggersOnCompletedFailedChecksAndSkipsWhilePending() throws {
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
        #expect(trigger.failedChecksCount == 2)
        #expect(trigger.newReviewCommentIds.isEmpty)
        #expect(trigger.newIssueCommentIds.isEmpty)

        // 同じ headRefOid に対しては二重発火しない
        let recorded = recordingPullRequestAutoFix(PullRequestAutoFixRecord(), trigger: trigger)
        #expect(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: completedFailedPR,
                record: recorded
            ) == nil
        )

        // 新しいコミットが push されて再度 CI が失敗したら再発火する
        let nextCommitPR = makePR(
            headRefOid: "sha-2",
            checks: PullRequestChecksSummary(passed: 37, failed: 1, pending: 0, skipped: 0)
        )
        let nextTrigger = try #require(
            evaluatePullRequestAutoFix(
                sessionId: "s1",
                cwd: "/repo/a",
                pullRequest: nextCommitPR,
                record: recorded
            )
        )
        #expect(nextTrigger.failedChecksCount == 1)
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
        #expect(first.failedChecksCount == 0)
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

    @Test func ignoresMergedClosedAndMergeQueuePullRequests() {
        let statuses: [PullRequestStatus] = [.inMergeQueue(position: 1), .merged, .closed]
        for status in statuses {
            let pr = makePR(
                status: status,
                checks: PullRequestChecksSummary(passed: 0, failed: 1, pending: 0, skipped: 0),
                unresolvedReviewCommentIds: ["PRRC_1"],
                unaddressedIssueCommentIds: ["IC_1"]
            )
            #expect(
                evaluatePullRequestAutoFix(
                    sessionId: "s1",
                    cwd: "/repo/a",
                    pullRequest: pr,
                    record: PullRequestAutoFixRecord()
                ) == nil
            )
        }
    }

    @Test func resolvesBackgroundSessionsPrefersActivePerCwdAndSkipsArchivedOrBusy() {
        let sessions = [
            ACPSessionSummary(sessionId: "s-archived", cwd: "/repo/archived", title: "Archived", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-bg", cwd: "/repo/bg", title: "Background", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-shared-latest", cwd: "/repo/shared", title: "Shared Latest", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-shared-active", cwd: "/repo/shared", title: "Shared Active", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-running", cwd: "/repo/running", title: "Running", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-loading", cwd: "/repo/loading", title: "Loading", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-inflight", cwd: "/repo/inflight", title: "InFlight", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-errored", cwd: "/repo/errored", title: "Errored", updatedAt: nil)
        ]

        let failingPR = makePR(
            checks: PullRequestChecksSummary(passed: 5, failed: 1, pending: 0, skipped: 0),
            unresolvedReviewCommentIds: ["PRRC_1"]
        )

        let pullRequestsByCwd: [String: GitHubPullRequest] = [
            "/repo/archived": failingPR,
            "/repo/bg": failingPR,
            "/repo/shared": failingPR,
            "/repo/running": failingPR,
            "/repo/loading": failingPR,
            "/repo/inflight": failingPR,
            "/repo/errored": failingPR
        ]

        let loadedSessions: [String: SessionState] = [
            "s-running": SessionState(sessionId: "s-running", cwd: "/repo/running", isRunning: true),
            "s-shared-active": SessionState(sessionId: "s-shared-active", cwd: "/repo/shared", isRunning: false),
            "s-errored": SessionState(sessionId: "s-errored", cwd: "/repo/errored", errorMessage: "load failed")
        ]

        let triggers = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: pullRequestsByCwd,
            sessions: sessions,
            archivedSessionIds: ["s-archived"],
            activeSessionId: "s-shared-active",
            loadedSessions: loadedSessions,
            loadingSessionIds: ["s-loading"],
            inFlightAutoFixSessionIds: ["s-inflight"],
            recordsByPullRequestURL: [:]
        )

        #expect(triggers.map(\.sessionId) == ["s-bg", "s-shared-active"])
    }

    @Test func buildsConcisePromptWithAllDetectedReasons() {
        let trigger = PullRequestAutoFixTrigger(
            sessionId: "s1",
            cwd: "/repo/a",
            pullRequest: makePR(number: 6201),
            failedChecksCount: 2,
            newReviewCommentIds: ["PRRC_1"],
            newIssueCommentIds: ["IC_1", "IC_2"]
        )

        let prompt = buildPullRequestAutoFixPrompt(for: trigger)
        #expect(prompt.contains("PR #6201"))
        #expect(prompt.contains("https://github.com/smartnews/wanderland/pull/6201"))
        #expect(prompt.contains("CI failed (2 checks)"))
        #expect(prompt.contains("1 unresolved review comment"))
        #expect(prompt.contains("2 unaddressed PR comments"))
    }
}
