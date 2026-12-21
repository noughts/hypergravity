import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct SessionMetricsAndArchiveTests {
    @Test func parsePromptResponseExtractsUsageAndStopReason() {
        let json = """
        {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"inputTokens":2160,"outputTokens":479,"cachedReadTokens":11335,"cachedWriteTokens":0,"thoughtTokens":231,"totalTokens":13974}}}
        """
        guard case .response(_, let result, nil) = parseACPMessage(from: Data(json.utf8)) else {
            Issue.record("Expected JSON-RPC response")
            return
        }
        let parsed = parsePromptResponse(from: result)
        #expect(parsed.stopReason == "end_turn")
        #expect(
            parsed.usage == ACPPromptUsage(
                inputTokens: 2160,
                outputTokens: 479,
                thoughtTokens: 231,
                cachedReadTokens: 11335,
                cachedWriteTokens: 0,
                totalTokens: 13974
            )
        )

        let emptyParsed = parsePromptResponse(from: .object(["stopReason": .string("cancelled")]))
        #expect(emptyParsed.stopReason == "cancelled")
        #expect(emptyParsed.usage == nil)
    }

    @Test func responseMetricsTracksTTFTAndWeightedTokensPerSecondAcrossTurns() {
        var state = SessionState(sessionId: "s-perf", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1ターン目: 非トークンイベントやリプレイ (receivedAt == nil) は TTFT に影響しない
        state = beginPromptMetrics(in: state, sentAt: t0)
        state = applySessionUpdate(
            .sessionInfoUpdate(title: "Title"),
            to: state,
            receivedAt: t0.addingTimeInterval(0.5)
        )
        state = applySessionUpdate(
            .agentMessageChunk("replayed"),
            to: state,
            receivedAt: nil
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == nil)

        // 最初の thought チャンクで TTFT が確定し、後続チャンクでは上書きされない
        state = applySessionUpdate(
            .agentThoughtChunk("Thinking..."),
            to: state,
            receivedAt: t0.addingTimeInterval(1.5)
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == nil)

        // 2つ目のチャンクが到着すると進行中でも推測 TPS を算出する ("Answer" = 6 bytes -> 2 tokens / 1.0s = 2.0 tok/s)
        state = applySessionUpdate(
            .agentMessageChunk("Answer"),
            to: state,
            receivedAt: t0.addingTimeInterval(2.5)
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == 2.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // ターン完了: 実測 usage が来たら確定値に切り替わる
        // ツール実行がないため総生成時間 (5.5 - 1.5 = 4.0s) を分母にする
        // outputTokens = 400 / 4.0s = 100 tok/s
        state = finishPromptMetrics(
            in: state,
            completedAt: t0.addingTimeInterval(5.5),
            usage: ACPPromptUsage(inputTokens: 1000, outputTokens: 400, totalTokens: 1400)
        )
        #expect(state.responseMetrics.responseCount == 1)
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == 100.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == false)

        // 2ターン目: toolCall が最初のトークンになるケース（ツール実行区間 0.5s を除外する）
        let t1 = t0.addingTimeInterval(10.0)
        state = beginPromptMetrics(in: state, sentAt: t1)
        let tool = ToolCallState(
            toolCallId: "tool-1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .inProgress,
            outputText: nil
        )
        state = applySessionUpdate(.toolCall(tool), to: state, receivedAt: t1.addingTimeInterval(0.5))
        // 進行中の TTFT も平均に反映: (1.5 + 0.5) / 2 = 1.0s
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.0)
        #expect(state.responseMetrics.latestTimeToFirstToken == 0.5)

        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "tool-1",
                name: "read_file",
                title: "Read",
                kind: "read",
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t1.addingTimeInterval(1.0)
        )

        // ターン完了: generationDuration = (3.0 - 0.5) - 0.5 = 2.0s, outputTokens = 100 -> 50 tok/s
        // セッション全体の加重平均 TPS = (400 + 100) / (4.0 + 2.0) = 500 / 6.0
        state = finishPromptMetrics(
            in: state,
            completedAt: t1.addingTimeInterval(3.0),
            usage: ACPPromptUsage(inputTokens: 1500, outputTokens: 100, totalTokens: 1600)
        )
        #expect(state.responseMetrics.responseCount == 2)
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.0)
        #expect(state.responseMetrics.latestTokensPerSecond == 50.0)
        if let avgTPS = state.responseMetrics.averageTokensPerSecond {
            #expect(abs(avgTPS - (500.0 / 6.0)) < 0.001)
        } else {
            Issue.record("Expected averageTokensPerSecond")
        }

        // エラー等でキャンセルされた進行中ターンは既存サンプルを保ったまま破棄される
        state = beginPromptMetrics(in: state, sentAt: t1.addingTimeInterval(10.0))
        state = cancelPromptMetrics(in: state)
        #expect(state.responseMetrics.activePrompt == nil)
        #expect(state.responseMetrics.responseCount == 2)
    }

    @Test func formatPerformanceMetricsHandlesBoundaries() {
        #expect(formatTimeToFirstToken(0) == "0 ms")
        #expect(formatTimeToFirstToken(0.425) == "425 ms")
        #expect(formatTimeToFirstToken(0.9996) == "1.00 s")
        #expect(formatTimeToFirstToken(1.42) == "1.42 s")
        #expect(formatTimeToFirstToken(12.34) == "12.3 s")

        #expect(formatTokensPerSecond(0) == "0.0 tok/s")
        #expect(formatTokensPerSecond(84.56) == "84.6 tok/s")
        #expect(formatTokensPerSecond(165.4) == "165.4 tok/s")
        #expect(formatTokensPerSecond(42.34, isEstimated: true) == "~42.3 tok/s")
    }

    @Test func responseMetricsEstimatesTokensPerSecondFromThoughtChunksAndFallbacks() {
        var state = SessionState(sessionId: "s-thought", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1ターン目: 思考チャンクのみストリーミング中でも推測 TPS が表示される
        state = beginPromptMetrics(in: state, sentAt: t0)
        let chunk40Bytes = String(repeating: "a", count: 40) // 10 tokens
        let chunk80Bytes = String(repeating: "b", count: 80) // 20 tokens
        state = applySessionUpdate(.agentThoughtChunk(chunk40Bytes), to: state, receivedAt: t0.addingTimeInterval(2.0))
        #expect(state.responseMetrics.averageTimeToFirstToken == 2.0)
        #expect(state.responseMetrics.averageTokensPerSecond == nil)

        // 2つ目の思考チャンクが 2 秒後に到着 -> 20 tokens / 2.0s = 10.0 tok/s
        state = applySessionUpdate(.agentThoughtChunk(chunk80Bytes), to: state, receivedAt: t0.addingTimeInterval(4.0))
        #expect(state.responseMetrics.averageTokensPerSecond == 10.0)
        #expect(state.responseMetrics.latestTokensPerSecond == 10.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // usage なしで完了してもアクティブ生成区間 (20 tokens / 2.0s = 10.0 tok/s) を維持し、完了待ち時間は含めない
        state = finishPromptMetrics(in: state, completedAt: t0.addingTimeInterval(5.0), usage: nil)
        #expect(state.responseMetrics.responseCount == 1)
        #expect(state.responseMetrics.averageTokensPerSecond == 10.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // 2ターン目: outputTokens == 0 でも thoughtTokens > 0 なら実測値として採用
        let t1 = t0.addingTimeInterval(10.0)
        state = beginPromptMetrics(in: state, sentAt: t1)
        state = applySessionUpdate(.agentThoughtChunk(chunk40Bytes), to: state, receivedAt: t1.addingTimeInterval(1.0))
        state = finishPromptMetrics(
            in: state,
            completedAt: t1.addingTimeInterval(3.0),
            usage: ACPPromptUsage(inputTokens: 500, outputTokens: 0, thoughtTokens: 60, totalTokens: 560)
        )
        #expect(state.responseMetrics.latestTokensPerSecond == 30.0)
    }

    @Test func responseMetricsExcludesToolExecutionAndIdleGapsFromGenerationDuration() {
        var state = SessionState(sessionId: "s-burst", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let chunk320Bytes = String(repeating: "a", count: 320) // 80 tokens

        // バースト1: 1.0s で 80 tokens (= 80 tok/s)
        state = beginPromptMetrics(in: state, sentAt: t0)
        state = applySessionUpdate(.agentThoughtChunk("start"), to: state, receivedAt: t0.addingTimeInterval(1.0))
        state = applySessionUpdate(.agentThoughtChunk(chunk320Bytes), to: state, receivedAt: t0.addingTimeInterval(2.0))
        #expect(state.responseMetrics.averageTokensPerSecond == 80.0)

        // ツール呼び出しと 30 秒の実行時間を挟む
        let tool = ToolCallState(
            toolCallId: "tool-slow",
            name: "run_command",
            title: "Run tests",
            kind: "execute",
            status: .inProgress,
            outputText: nil
        )
        state = applySessionUpdate(.toolCall(tool), to: state, receivedAt: t0.addingTimeInterval(2.2))
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "tool-slow",
                name: "run_command",
                title: "Run tests",
                kind: "execute",
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(32.2)
        )
        // ツール実行中もこれまでのバースト速度を維持する
        #expect(state.responseMetrics.averageTokensPerSecond == 80.0)

        // バースト2: ツール完了後、1.0s でさらに 80 tokens (= 合計 160 tokens / 2.0s = 80 tok/s)
        state = applySessionUpdate(.agentMessageChunk("done: "), to: state, receivedAt: t0.addingTimeInterval(35.0))
        state = applySessionUpdate(.agentMessageChunk(chunk320Bytes), to: state, receivedAt: t0.addingTimeInterval(36.0))
        #expect(state.responseMetrics.averageTokensPerSecond == 80.0)

        // 長い無音ギャップ (10 秒) の後にバースト3: 1.0s で 80 tokens (= 合計 240 tokens / 3.0s = 80 tok/s)
        state = applySessionUpdate(.agentMessageChunk("more: "), to: state, receivedAt: t0.addingTimeInterval(46.0))
        state = applySessionUpdate(.agentMessageChunk(chunk320Bytes), to: state, receivedAt: t0.addingTimeInterval(47.0))
        #expect(state.responseMetrics.averageTokensPerSecond == 80.0)

        // usage なしで完了しても完了待ち時間 (5.0s) は含まれず 80 tok/s を維持
        state = finishPromptMetrics(in: state, completedAt: t0.addingTimeInterval(52.0), usage: nil)
        #expect(state.responseMetrics.averageTokensPerSecond == 80.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)
    }

    @Test func responseMetricsDoesNotFabricateEstimatedTPSForToolOnlyTurnWithoutUsage() {
        var state = SessionState(sessionId: "s-tool-only", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        state = beginPromptMetrics(in: state, sentAt: t0)
        state = applySessionUpdate(.agentThoughtChunk("Checking"), to: state, receivedAt: t0.addingTimeInterval(1.0))
        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "tool-1",
                name: "run_command",
                title: "Build",
                kind: "execute",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(1.2)
        )
        // ストリーミング区間が計測できず、ツール実行に 20 秒かかって usage なしで完了
        state = finishPromptMetrics(in: state, completedAt: t0.addingTimeInterval(21.2), usage: nil)
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.0)
        #expect(state.responseMetrics.averageTokensPerSecond == nil)
    }

    @Test func responseMetricsWithExactUsageExcludesOverlappingToolExecutionWithoutInflatingTPS() {
        var state = SessionState(sessionId: "s-exact-tools", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        state = beginPromptMetrics(in: state, sentAt: t0)
        // 思考 1 チャンクのみ到着 (firstTokenAt = +3.0s)
        state = applySessionUpdate(.agentThoughtChunk("Thinking summary"), to: state, receivedAt: t0.addingTimeInterval(3.0))

        // 並列ツール 2 つが重なって実行される: tool-a (+3.5s .. +13.5s), tool-b (+5.5s .. +18.5s) -> 和集合は 15.0s
        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "tool-a",
                name: "run_command",
                title: "A",
                kind: "execute",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(3.5)
        )
        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "tool-b",
                name: "run_command",
                title: "B",
                kind: "execute",
                status: .pending,
                outputText: nil
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(5.5)
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "tool-a",
                name: "run_command",
                title: "A",
                kind: "execute",
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(13.5)
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "tool-b",
                name: "run_command",
                title: "B",
                kind: "execute",
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t0.addingTimeInterval(18.5)
        )

        // 最終返答はごく短い 2 チャンク (間隔 0.05s)
        state = applySessionUpdate(.agentMessageChunk("Done"), to: state, receivedAt: t0.addingTimeInterval(20.9))
        state = applySessionUpdate(.agentMessageChunk("."), to: state, receivedAt: t0.addingTimeInterval(20.95))

        // 完了: rawDuration = 21.0 - 3.0 = 18.0s, ツール実行和集合 = 15.0s -> net = 3.0s
        // outputTokens = 300 / 3.0s = 100.0 tok/s (0.05s で割って 6000 tok/s に暴走しない)
        state = finishPromptMetrics(
            in: state,
            completedAt: t0.addingTimeInterval(21.0),
            usage: ACPPromptUsage(inputTokens: 1000, outputTokens: 300, thoughtTokens: 150, totalTokens: 1300)
        )
        #expect(state.responseMetrics.isTokensPerSecondEstimated == false)
        if let tps = state.responseMetrics.averageTokensPerSecond {
            #expect(abs(tps - 100.0) < 0.001)
        } else {
            Issue.record("Expected averageTokensPerSecond")
        }
    }

    @Test func windowNavigationTitleReflectsActiveSessionAndState() {
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: true,
                activeSessionTitle: "PR状態のサイドバー表示追加"
            ) == "PR状態のサイドバー表示追加"
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: true,
                activeSessionTitle: "  Trimmed Title  \n"
            ) == "Trimmed Title"
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: true,
                activeSessionTitle: "   "
            ) == "Hypergravity"
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: true,
                activeSessionTitle: nil
            ) == String(localized: "New Session")
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: false,
                activeSessionTitle: "Ignored While Disconnected"
            ) == "Hypergravity"
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: .mcpServers,
                isConnected: true,
                activeSessionTitle: "Active Session"
            ) == String(localized: "MCP Servers")
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: .plugins,
                isConnected: true,
                activeSessionTitle: "Active Session"
            ) == String(localized: "Plugins")
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: nil,
                isConnected: true,
                activeSessionTitle: "Active Session",
                hasMultipleSessionsSelected: true
            ) == String(localized: "Multiple Sessions Selected")
        )
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: .mcpServers,
                isConnected: true,
                activeSessionTitle: "Active Session",
                hasMultipleSessionsSelected: true
            ) == String(localized: "Multiple Sessions Selected")
        )
    }

    @Test func multiSelectedSessionCountCountsOnlyExistingSessionsWhenMultipleSelected() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp", title: "One", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp", title: "Two", updatedAt: nil)
        let s3 = ACPSessionSummary(sessionId: "s3", cwd: "/tmp", title: "Three", updatedAt: nil)
        let sessions = [s1, s2, s3]

        #expect(multiSelectedSessionCount(in: [], sessions: sessions) == nil)
        #expect(multiSelectedSessionCount(in: [.session("s1")], sessions: sessions) == nil)
        #expect(multiSelectedSessionCount(in: [.session("s1"), .session("s2")], sessions: sessions) == 2)
        #expect(multiSelectedSessionCount(in: [.session("s1"), .session("s2"), .session("s3")], sessions: sessions) == 3)
        #expect(multiSelectedSessionCount(in: [.utility(.mcpServers), .session("s1")], sessions: sessions) == nil)
        #expect(multiSelectedSessionCount(in: [.session("s1"), .session("missing")], sessions: sessions) == nil)
    }

    @Test func partitionSessionsByArchiveSplitsPreservingOrder() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp", title: "One", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp", title: "Two", updatedAt: nil)
        let s3 = ACPSessionSummary(sessionId: "s3", cwd: "/tmp", title: "Three", updatedAt: nil)
        let all = [s1, s2, s3]

        let noneArchived = partitionSessionsByArchive(all, archivedIds: [])
        #expect(noneArchived.active.map(\.sessionId) == ["s1", "s2", "s3"])
        #expect(noneArchived.archived.isEmpty)

        let mixed = partitionSessionsByArchive(all, archivedIds: ["s2", "unknown"])
        #expect(mixed.active.map(\.sessionId) == ["s1", "s3"])
        #expect(mixed.archived.map(\.sessionId) == ["s2"])

        let allArchived = partitionSessionsByArchive(all, archivedIds: ["s1", "s2", "s3"])
        #expect(allArchived.active.isEmpty)
        #expect(allArchived.archived.map(\.sessionId) == ["s1", "s2", "s3"])
    }

    @Test func sortSessionsByNewestOrdersByUpdatedAtDescendingWithStableFallback() {
        let oldest = ACPSessionSummary(sessionId: "oldest", cwd: "/tmp", title: "Oldest", updatedAt: "2026-12-20T09:00:00Z")
        let newest = ACPSessionSummary(sessionId: "newest", cwd: "/tmp", title: "Newest", updatedAt: "2026-12-21T15:42:31+09:00")
        let middleA = ACPSessionSummary(sessionId: "middle-a", cwd: "/tmp", title: "Middle A", updatedAt: "2026-12-21T06:30:00.000Z")
        let middleB = ACPSessionSummary(sessionId: "middle-b", cwd: "/tmp", title: "Middle B", updatedAt: "2026-12-21T06:30:00Z")
        let missingA = ACPSessionSummary(sessionId: "missing-a", cwd: "/tmp", title: "Missing A", updatedAt: nil)
        let invalid = ACPSessionSummary(sessionId: "invalid", cwd: "/tmp", title: "Invalid", updatedAt: "not-a-date")
        let missingB = ACPSessionSummary(sessionId: "missing-b", cwd: "/tmp", title: "Missing B", updatedAt: "")

        let sorted = sortSessionsByNewest([missingA, oldest, middleA, invalid, newest, middleB, missingB])
        #expect(sorted.map(\.sessionId) == [
            "newest",
            "middle-a",
            "middle-b",
            "oldest",
            "missing-a",
            "invalid",
            "missing-b"
        ])

        #expect(sortSessionsByNewest([]).isEmpty)
        #expect(sortSessionsByNewest([oldest]).map(\.sessionId) == ["oldest"])
    }

    @Test @MainActor func storeArchivedSessionsAreSortedNewestFirst() {
        let suiteName = "HypergravityTests.ArchiveSort.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let sOld = ACPSessionSummary(sessionId: "s-old", cwd: "/tmp/a", title: "Old", updatedAt: "2026-12-21T00:50:37Z")
        let sActive = ACPSessionSummary(sessionId: "s-active", cwd: "/tmp/b", title: "Active", updatedAt: "2026-12-21T06:45:00Z")
        let sNew = ACPSessionSummary(sessionId: "s-new", cwd: "/tmp/c", title: "New", updatedAt: "2026-12-21T06:42:19Z")
        let sMid = ACPSessionSummary(sessionId: "s-mid", cwd: "/tmp/d", title: "Mid", updatedAt: "2026-12-21T05:53:22Z")
        let sNil = ACPSessionSummary(sessionId: "s-nil", cwd: "/tmp/e", title: "Nil", updatedAt: nil)

        store.sessions = [sOld, sActive, sNil, sMid, sNew]
        store.archivedSessionIds = ["s-old", "s-nil", "s-mid", "s-new"]

        #expect(store.archivedSessions.map(\.sessionId) == ["s-new", "s-mid", "s-old", "s-nil"])
        #expect(store.activeSessions.map(\.sessionId) == ["s-active"])
    }

    @Test func prunedArchivedSessionIdsRemovesStaleEntries() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp", title: "One", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp", title: "Two", updatedAt: nil)

        #expect(prunedArchivedSessionIds(["s1", "stale"], validSessions: [s1, s2]) == ["s1"])
        #expect(prunedArchivedSessionIds([], validSessions: [s1, s2]).isEmpty)
        #expect(prunedArchivedSessionIds(["s1"], validSessions: []).isEmpty)
    }

    private func makePR(_ number: Int, status: PullRequestStatus) -> GitHubPullRequest {
        GitHubPullRequest(
            number: number,
            title: "PR #\(number)",
            url: URL(string: "https://github.com/example/repo/pull/\(number)")!,
            status: status,
            headRefName: "branch-\(number)"
        )
    }

    @Test func mergedActiveSessionsExtractsOnlyMergedPullRequests() {
        let sOpen = ACPSessionSummary(sessionId: "s-open", cwd: "/tmp/open", title: "Open", updatedAt: nil)
        let sMerged1 = ACPSessionSummary(sessionId: "s-merged-1", cwd: "/tmp/merged-1/", title: "Merged 1", updatedAt: nil)
        let sDraft = ACPSessionSummary(sessionId: "s-draft", cwd: "/tmp/draft", title: "Draft", updatedAt: nil)
        let sQueue = ACPSessionSummary(sessionId: "s-queue", cwd: "/tmp/queue", title: "Queue", updatedAt: nil)
        let sClosed = ACPSessionSummary(sessionId: "s-closed", cwd: "/tmp/closed", title: "Closed", updatedAt: nil)
        let sMerged2 = ACPSessionSummary(sessionId: "s-merged-2", cwd: "/tmp/merged-2", title: "Merged 2", updatedAt: nil)
        let sNoPR = ACPSessionSummary(sessionId: "s-nopr", cwd: "/tmp/nopr", title: "No PR", updatedAt: nil)
        let sEmptyCwd = ACPSessionSummary(sessionId: "s-empty", cwd: "   ", title: "Empty", updatedAt: nil)

        let pullRequests: [String: GitHubPullRequest] = [
            "/tmp/open": makePR(1, status: .open),
            "/tmp/merged-1": makePR(2, status: .merged),
            "/tmp/draft": makePR(3, status: .draft),
            "/tmp/queue": makePR(4, status: .inMergeQueue(position: 1)),
            "/tmp/closed": makePR(5, status: .closed),
            "/tmp/merged-2": makePR(6, status: .merged)
        ]

        let result = mergedActiveSessions(
            from: [sOpen, sMerged1, sDraft, sQueue, sClosed, sMerged2, sNoPR, sEmptyCwd],
            pullRequestsByCwd: pullRequests
        )

        #expect(result.map(\.sessionId) == ["s-merged-1", "s-merged-2"])
        #expect(mergedActiveSessions(from: [sMerged1], pullRequestsByCwd: [:]).isEmpty)
    }

    @Test func mergedActiveSessionsRequiresAllPullRequestsMergedWhenMultiplePRsExist() {
        let prMerged1 = makePR(10, status: .merged)
        let prMerged2 = makePR(11, status: .merged)
        let prOpen = makePR(12, status: .open)
        let prClosed = makePR(13, status: .closed)

        let sAllMerged = ACPSessionSummary(sessionId: "s-all-merged", cwd: "/tmp/all-merged", title: "All Merged", updatedAt: nil)
        let sPartialOpen = ACPSessionSummary(sessionId: "s-partial-open", cwd: "/tmp/partial-open", title: "Partial Open", updatedAt: nil)
        let sPartialClosed = ACPSessionSummary(sessionId: "s-partial-closed", cwd: "/tmp/partial-closed", title: "Partial Closed", updatedAt: nil)
        let sTimelineOnlyMerged = ACPSessionSummary(sessionId: "s-timeline-merged", cwd: "/tmp/timeline-merged", title: "Timeline Merged", updatedAt: nil)

        let loadedSessions: [String: SessionState] = [
            "s-all-merged": SessionState(
                sessionId: "s-all-merged",
                cwd: "/tmp/all-merged",
                timeline: [
                    makeExecuteToolCall(id: "t1", outputText: prMerged1.url.absoluteString),
                    makeExecuteToolCall(id: "t2", outputText: prMerged2.url.absoluteString)
                ]
            ),
            "s-partial-open": SessionState(
                sessionId: "s-partial-open",
                cwd: "/tmp/partial-open",
                timeline: [
                    makeExecuteToolCall(id: "t1", outputText: prMerged1.url.absoluteString),
                    makeExecuteToolCall(id: "t2", outputText: prOpen.url.absoluteString)
                ]
            ),
            "s-partial-closed": SessionState(
                sessionId: "s-partial-closed",
                cwd: "/tmp/partial-closed",
                timeline: [
                    makeExecuteToolCall(id: "t1", outputText: prMerged1.url.absoluteString),
                    makeExecuteToolCall(id: "t2", outputText: prClosed.url.absoluteString)
                ]
            ),
            "s-timeline-merged": SessionState(
                sessionId: "s-timeline-merged",
                cwd: "/tmp/timeline-merged",
                timeline: [
                    makeExecuteToolCall(id: "t1", outputText: prMerged1.url.absoluteString),
                    makeExecuteToolCall(id: "t2", outputText: prMerged2.url.absoluteString)
                ]
            )
        ]

        let pullRequestsByCwd: [String: GitHubPullRequest] = [
            "/tmp/all-merged": prMerged1,
            "/tmp/partial-open": prMerged1,
            "/tmp/partial-closed": prMerged1
        ]
        let pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest] = [
            prMerged1.ref!: prMerged1,
            prMerged2.ref!: prMerged2,
            prOpen.ref!: prOpen,
            prClosed.ref!: prClosed
        ]

        let result = mergedActiveSessions(
            from: [sAllMerged, sPartialOpen, sPartialClosed, sTimelineOnlyMerged],
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            loadedSessions: loadedSessions
        )
        #expect(result.map(\.sessionId) == ["s-all-merged", "s-timeline-merged"])
    }

    @Test func mergedActiveSessionsIgnoresUnrelatedRepositoryPullRequests() {
        let projectMerged = makePR(50, status: .merged)
        let unrelatedOpen = GitHubPullRequest(
            number: 4592,
            title: "Unrelated open PR",
            url: URL(string: "https://github.com/microsoft/typescript-go/pull/4592")!,
            status: .open,
            headRefName: "tsc-build"
        )
        let summary = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/house-books", title: "TS7", updatedAt: nil)
        let loaded = SessionState(
            sessionId: "s1",
            cwd: "/tmp/house-books",
            timeline: [makeExecuteToolCall(id: "t1", outputText: unrelatedOpen.url.absoluteString)]
        )

        let result = mergedActiveSessions(
            from: [summary],
            pullRequestsByCwd: ["/tmp/house-books": projectMerged],
            pullRequestsByRef: [unrelatedOpen.ref!: unrelatedOpen],
            loadedSessions: ["s1": loaded],
            repositoriesByCwd: [
                "/tmp/house-books": [GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "house-books")]
            ]
        )
        #expect(result.map(\.sessionId) == ["s1"])
    }

    @Test @MainActor func storeMergedActiveSessionsExcludesArchivedSessions() async {
        let suiteName = "HypergravityTests.MergedArchive.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let sMerged1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/merged-1", title: "Merged 1", updatedAt: nil)
        let sMerged2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/merged-2", title: "Merged 2", updatedAt: nil)
        let sOpen = ACPSessionSummary(sessionId: "s3", cwd: "/tmp/open", title: "Open", updatedAt: nil)
        store.sessions = [sMerged1, sMerged2, sOpen]
        store.pullRequestsByCwd = [
            "/tmp/merged-1": makePR(1, status: .merged),
            "/tmp/merged-2": makePR(2, status: .merged),
            "/tmp/open": makePR(3, status: .open)
        ]

        #expect(store.hasMergedActiveSessions)
        #expect(store.mergedActiveSessions.map(\.sessionId) == ["s1", "s2"])

        await store.archiveSession(sMerged1)

        #expect(store.hasMergedActiveSessions)
        #expect(store.mergedActiveSessions.map(\.sessionId) == ["s2"])

        await store.archiveSession(sMerged2)

        #expect(!store.hasMergedActiveSessions)
        #expect(store.mergedActiveSessions.isEmpty)
    }

    @Test @MainActor func storeArchiveAndUnarchivePersistsAndClearsActiveSession() async {
        let suiteName = "HypergravityTests.Archive.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/b", title: "Second", updatedAt: nil)
        store.sessions = [s1, s2]
        store.loadedSessions["s1"] = SessionState(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        store.activeSessionId = "s1"

        await store.archiveSession(s1)

        #expect(store.archivedSessionIds == ["s1"])
        #expect(store.activeSessions.map(\.sessionId) == ["s2"])
        #expect(store.archivedSessions.map(\.sessionId) == ["s1"])
        #expect(store.loadedSessions["s1"] == nil)
        #expect(store.activeSessionId == nil)

        let restoredStore = HypergravityStore(userDefaults: defaults)
        #expect(restoredStore.archivedSessionIds == ["s1"])

        store.unarchiveSession(s1)

        #expect(store.archivedSessionIds.isEmpty)
        #expect(store.activeSessions.map(\.sessionId) == ["s1", "s2"])
        #expect(store.archivedSessions.isEmpty)
        #expect(store.activeSessionId == nil)
        #expect(defaults.stringArray(forKey: "Hypergravity.archivedSessionIds") == nil)
    }

    @Test func groupSessionsByProjectSortsAlphabeticallyAndMergesWorktrees() {
        let baseDir = "/Users/dev/.hypergravity/worktrees"
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/Users/dev/hypergravity/", title: "Main HG", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/Users/dev/wanderland", title: "WL 1", updatedAt: nil)
        let s3 = ACPSessionSummary(
            sessionId: "s3",
            cwd: "\(baseDir)/hypergravity/keen-fjord-fbf3",
            title: "Linked WT",
            updatedAt: nil
        )
        let s4 = ACPSessionSummary(
            sessionId: "s4",
            cwd: "\(baseDir)/hypergravity/deleted-wt-1234",
            title: "Orphaned WT",
            updatedAt: nil
        )
        let s5 = ACPSessionSummary(sessionId: "s5", cwd: "/Users/dev/wanderland", title: "WL 2", updatedAt: nil)
        let s6 = ACPSessionSummary(sessionId: "s6", cwd: "   ", title: "No Cwd", updatedAt: nil)

        let resolvedRoots = [
            "\(baseDir)/hypergravity/keen-fjord-fbf3": "/Users/dev/hypergravity"
        ]

        // フォルダ未設定やアルファベット順で後ろのフォルダが先頭に来ても、グループ順はアルファベット順（未設定は末尾）に固定される
        let groups = groupSessionsByProject(
            [s6, s2, s1, s3, s5, s4],
            resolvedRoots: resolvedRoots,
            worktreesBaseDirectory: baseDir
        )

        #expect(groups.count == 3)
        #expect(groups[0].id == "/Users/dev/hypergravity")
        #expect(groups[0].displayName == "hypergravity")
        #expect(groups[0].workspacePath == "/Users/dev/hypergravity")
        #expect(groups[0].sessions.map(\.sessionId) == ["s1", "s3", "s4"])

        #expect(groups[1].id == "/Users/dev/wanderland")
        #expect(groups[1].displayName == "wanderland")
        #expect(groups[1].workspacePath == "/Users/dev/wanderland")
        #expect(groups[1].sessions.map(\.sessionId) == ["s2", "s5"])

        #expect(groups[2].id == "")
        #expect(groups[2].displayName == "")
        #expect(groups[2].workspacePath == nil)
        #expect(groups[2].sessions.map(\.sessionId) == ["s6"])
    }

    @Test func groupSessionsByProjectOrderIsStableAcrossSessionReordering() {
        let sZeta = ACPSessionSummary(sessionId: "z1", cwd: "/Users/dev/zeta", title: "Z", updatedAt: nil)
        let sAlpha = ACPSessionSummary(sessionId: "a1", cwd: "/Users/dev/Alpha", title: "A", updatedAt: nil)
        let sBeta = ACPSessionSummary(sessionId: "b1", cwd: "/Users/dev/beta", title: "B", updatedAt: nil)
        let sOther = ACPSessionSummary(sessionId: "o1", cwd: "", title: "O", updatedAt: nil)

        let first = groupSessionsByProject([sZeta, sOther, sBeta, sAlpha])
        let second = groupSessionsByProject([sBeta, sAlpha, sZeta, sOther])

        #expect(first.map(\.displayName) == ["Alpha", "beta", "zeta", ""])
        #expect(second.map(\.displayName) == ["Alpha", "beta", "zeta", ""])
    }

    @Test func groupSessionsByProjectKeepsDistinctPathsWithSameNameSeparate() {
        let baseDir = "/Users/dev/.hypergravity/worktrees"
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/Users/dev/work/app", title: "Work App", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/Users/dev/personal/app", title: "Personal App", updatedAt: nil)
        let s3 = ACPSessionSummary(
            sessionId: "s3",
            cwd: "\(baseDir)/app/orphan-1",
            title: "Orphan 1",
            updatedAt: nil
        )
        let s4 = ACPSessionSummary(
            sessionId: "s4",
            cwd: "\(baseDir)/app/orphan-2",
            title: "Orphan 2",
            updatedAt: nil
        )

        let groups = groupSessionsByProject([s1, s2, s3, s4], resolvedRoots: [:], worktreesBaseDirectory: baseDir)

        #expect(groups.count == 3)
        #expect(groups[0].id == "/Users/dev/personal/app")
        #expect(groups[0].sessions.map(\.sessionId) == ["s2"])
        #expect(groups[1].id == "/Users/dev/work/app")
        #expect(groups[1].sessions.map(\.sessionId) == ["s1"])
        #expect(groups[2].id == "worktree:app")
        #expect(groups[2].displayName == "app")
        #expect(groups[2].workspacePath == nil)
        #expect(groups[2].sessions.map(\.sessionId) == ["s3", "s4"])
        #expect(groupSessionsByProject([], resolvedRoots: [:], worktreesBaseDirectory: baseDir).isEmpty)
    }

    @Test @MainActor func storeGroupedActiveSessionsExcludesArchivedSessions() {
        let suiteName = "HypergravityTests.GroupByProject.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        store.sessions = [
            ACPSessionSummary(sessionId: "s1", cwd: "/tmp/proj-a", title: "A1", updatedAt: nil),
            ACPSessionSummary(sessionId: "s2", cwd: "/tmp/proj-b", title: "B1", updatedAt: nil),
            ACPSessionSummary(sessionId: "s3", cwd: "/tmp/proj-a", title: "A2", updatedAt: nil)
        ]
        store.archivedSessionIds = ["s3"]

        #expect(store.groupedActiveSessions.map(\.displayName) == ["proj-a", "proj-b"])
        #expect(store.groupedActiveSessions[0].sessions.map(\.sessionId) == ["s1"])
        #expect(store.groupedActiveSessions[1].sessions.map(\.sessionId) == ["s2"])
    }

    @Test func preferredNewSessionWorkspacePathPrefersActiveSessionAndResolvesWorktreeRoot() {
        let resolvedRoots = [
            "/Users/me/.hypergravity/worktrees/proj-b/swift-fox": "/Users/me/proj-b"
        ]

        // 選択中セッションがあれば保存済みワークスペースより優先し、worktree はメインリポジトリへ解決する
        #expect(
            preferredNewSessionWorkspacePath(
                activeSessionCwd: "/Users/me/.hypergravity/worktrees/proj-b/swift-fox/",
                fallbackLatestCwd: "/Users/me/proj-a",
                hasSavedWorkspacePath: true,
                resolvedRoots: resolvedRoots
            ) == "/Users/me/proj-b"
        )

        // 選択中セッションがないとき、保存済みがあれば nil（現在の選択を維持）
        #expect(
            preferredNewSessionWorkspacePath(
                activeSessionCwd: nil,
                fallbackLatestCwd: "/Users/me/proj-a",
                hasSavedWorkspacePath: true,
                resolvedRoots: resolvedRoots
            ) == nil
        )

        // 選択中セッションがなく保存済みもないときは最新セッションのワークスペースを使う
        #expect(
            preferredNewSessionWorkspacePath(
                activeSessionCwd: nil,
                fallbackLatestCwd: "/Users/me/proj-a/",
                hasSavedWorkspacePath: false,
                resolvedRoots: resolvedRoots
            ) == "/Users/me/proj-a"
        )
    }

    @Test @MainActor func startNewSessionDraftInheritsActiveSessionWorkspace() {
        let suiteName = "HypergravityTests.StartNewSessionDraft.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        store.selectWorkspaceDirectory("/tmp/proj-a")
        store.sessions = [
            ACPSessionSummary(sessionId: "s1", cwd: "/tmp/proj-a", title: "A1", updatedAt: nil),
            ACPSessionSummary(sessionId: "s2", cwd: "/tmp/proj-b", title: "B1", updatedAt: nil)
        ]
        store.loadedSessions["s2"] = SessionState(sessionId: "s2", cwd: "/tmp/proj-b", title: "B1")
        store.activeSessionId = "s2"

        store.startNewSessionDraft()

        #expect(store.activeSessionId == nil)
        #expect(store.selectedWorkspacePath == "/tmp/proj-b")
        #expect(defaults.string(forKey: "Hypergravity.selectedWorkspacePath") == "/tmp/proj-b")

        // inheritActiveSessionWorkspace: false のときは現在のワークスペース選択を上書きしない
        store.loadedSessions["s1"] = SessionState(sessionId: "s1", cwd: "/tmp/proj-a", title: "A1")
        store.activeSessionId = "s1"
        store.selectWorkspaceDirectory("/tmp/proj-c")
        store.startNewSessionDraft(inheritActiveSessionWorkspace: false)

        #expect(store.activeSessionId == nil)
        #expect(store.selectedWorkspacePath == "/tmp/proj-c")
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func connectStaysOnNewSessionDraftWhenNoPreviousSession() async {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        #expect(store.activeSessionId == nil)
        #expect(store.activeSession == nil)
    }

    @Test func visibleSidebarSessionsRespectsCollapsedGroupsAndArchiveExpansion() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "A1", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/a", title: "A2", updatedAt: nil)
        let s3 = ACPSessionSummary(sessionId: "s3", cwd: "/tmp/b", title: "B1", updatedAt: nil)
        let archived1 = ACPSessionSummary(sessionId: "arch-1", cwd: "/tmp/a", title: "Archived 1", updatedAt: nil)
        let groups = [
            SessionProjectGroup(id: "/tmp/a", displayName: "a", workspacePath: "/tmp/a", sessions: [s1, s2]),
            SessionProjectGroup(id: "/tmp/b", displayName: "b", workspacePath: "/tmp/b", sessions: [s3])
        ]

        let allExpandedNoArchive = visibleSidebarSessions(
            groupedActiveSessions: groups,
            collapsedProjectGroupIds: [],
            archivedSessions: [archived1],
            isArchivedExpanded: false
        )
        #expect(allExpandedNoArchive.map(\.sessionId) == ["s1", "s2", "s3"])

        let collapsedAWithArchive = visibleSidebarSessions(
            groupedActiveSessions: groups,
            collapsedProjectGroupIds: ["/tmp/a"],
            archivedSessions: [archived1],
            isArchivedExpanded: true
        )
        #expect(collapsedAWithArchive.map(\.sessionId) == ["s3", "arch-1"])
    }

    @Test func adjacentSessionNavigatesUpDownAndStopsAtBoundaries() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/a", title: "Second", updatedAt: nil)
        let s3 = ACPSessionSummary(sessionId: "s3", cwd: "/tmp/b", title: "Third", updatedAt: nil)
        let sessions = [s1, s2, s3]

        #expect(adjacentSession(in: sessions, currentSessionId: "s2", direction: .previous)?.sessionId == "s1")
        #expect(adjacentSession(in: sessions, currentSessionId: "s2", direction: .next)?.sessionId == "s3")
        #expect(adjacentSession(in: sessions, currentSessionId: "s1", direction: .previous) == nil)
        #expect(adjacentSession(in: sessions, currentSessionId: "s3", direction: .next) == nil)

        #expect(adjacentSession(in: sessions, currentSessionId: nil, direction: .next)?.sessionId == "s1")
        #expect(adjacentSession(in: sessions, currentSessionId: nil, direction: .previous)?.sessionId == "s3")
        #expect(adjacentSession(in: sessions, currentSessionId: "hidden", direction: .next)?.sessionId == "s1")
        #expect(adjacentSession(in: sessions, currentSessionId: "hidden", direction: .previous)?.sessionId == "s3")

        #expect(adjacentSession(in: [], currentSessionId: nil, direction: .next) == nil)
        #expect(adjacentSession(in: [], currentSessionId: "s1", direction: .previous) == nil)
    }

    @Test func shouldMarkSessionUnreadOnlyWhenResponseCompletesForNonDisplayedSession() {
        #expect(shouldMarkSessionUnread(sessionId: "s1", displayedSessionId: "s2", didCompleteResponse: true))
        #expect(shouldMarkSessionUnread(sessionId: "s1", displayedSessionId: nil, didCompleteResponse: true))
        #expect(!shouldMarkSessionUnread(sessionId: "s1", displayedSessionId: "s1", didCompleteResponse: true))
        #expect(!shouldMarkSessionUnread(sessionId: "s1", displayedSessionId: "s2", didCompleteResponse: false))
        #expect(!shouldMarkSessionUnread(sessionId: "s1", displayedSessionId: nil, didCompleteResponse: false))
    }

    @Test func prunedUnreadSessionIdsRemovesMissingAndArchivedSessions() {
        let validSessions = [
            ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "One", updatedAt: nil),
            ACPSessionSummary(sessionId: "s2", cwd: "/tmp/b", title: "Two", updatedAt: nil),
            ACPSessionSummary(sessionId: "s3", cwd: "/tmp/c", title: "Three", updatedAt: nil)
        ]

        let pruned = prunedUnreadSessionIds(
            ["s1", "s2", "deleted"],
            validSessions: validSessions,
            archivedIds: ["s2"]
        )
        #expect(pruned == ["s1"])
        #expect(prunedUnreadSessionIds([], validSessions: validSessions, archivedIds: []).isEmpty)
    }

    @Test @MainActor func storeTracksAndClearsUnreadSessionsAcrossViewsAndLifecycle() async {
        let suiteName = "HypergravityTests.Unread.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/b", title: "Second", updatedAt: nil)
        store.sessions = [s1, s2]
        store.activeSessionId = "s1"

        // 表示中セッションの完了は未読にならない
        store.recordPromptCompletion(for: "s1", didCompleteResponse: true)
        #expect(store.unreadSessionIds.isEmpty)

        // 別セッションの完了は未読になる
        store.recordPromptCompletion(for: "s2", didCompleteResponse: true)
        #expect(store.unreadSessionIds == ["s2"])

        // キャンセルやエラー終了は未読にならない
        store.recordPromptCompletion(for: "s3", didCompleteResponse: false)
        #expect(store.unreadSessionIds == ["s2"])

        // ユーティリティ画面など別画面を見ているときはアクティブセッションの完了も未読になる
        store.isSessionDetailObscured = true
        store.recordPromptCompletion(for: "s1", didCompleteResponse: true)
        #expect(store.unreadSessionIds == ["s1", "s2"])

        // 別画面から s2 に切り替えたとき、s2 だけ既読になり s1 は未読のまま残る
        store.activeSessionId = "s2"
        store.isSessionDetailObscured = false
        #expect(store.unreadSessionIds == ["s1"])

        // 別画面を閉じて元のアクティブセッションに戻ると自動で既読になる
        store.isSessionDetailObscured = true
        store.recordPromptCompletion(for: "s2", didCompleteResponse: true)
        #expect(store.unreadSessionIds == ["s1", "s2"])
        store.isSessionDetailObscured = false
        #expect(store.unreadSessionIds == ["s1"])

        // s1 に切り替えると既読になる
        store.activeSessionId = "s1"
        #expect(store.unreadSessionIds.isEmpty)

        // アーカイブ・切断で未読がクリアされる
        store.recordPromptCompletion(for: "s2", didCompleteResponse: true)
        #expect(store.unreadSessionIds == ["s2"])
        await store.archiveSession(s2)
        #expect(store.unreadSessionIds.isEmpty)

        store.recordPromptCompletion(for: "s2", didCompleteResponse: true)
        #expect(store.unreadSessionIds == ["s2"])
        store.disconnect()
        #expect(store.unreadSessionIds.isEmpty)
    }
}
