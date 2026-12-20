import Foundation
import Testing
@testable import HypergravityKit

struct SessionContextBreakdownTests {
    @Test func returnsNilForEmptyOrMalformedTranscript() {
        #expect(parseSessionContextBreakdown(from: "", reportedUsage: nil) == nil)
        #expect(parseSessionContextBreakdown(from: "not json\n{}\n", reportedUsage: nil) == nil)
    }

    @Test func attributesBaselineAndAllocatesConversationCategoriesToMatchReportedUsage() {
        let longToolOutput = String(repeating: "line of file content\n", count: 400)
        let lines = [
            #"{"step_index":0,"type":"USER_INPUT","content":"Inspect the repository files."}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":14000,"cache_read_tokens":0,"output_tokens":300,"thinking":"Planning to read files.","tool_calls":[{"name":"read_file","args":{"Path":"/tmp/a.swift"}}]}"#,
            #"{"step_index":2,"type":"GENERIC","content":"\#(longToolOutput.replacingOccurrences(of: "\n", with: "\\n"))"}"#,
            #"{"step_index":3,"type":"PLANNER_RESPONSE","input_tokens":5000,"cache_read_tokens":14000,"output_tokens":450,"thinking":"Summarizing findings.","content":"Here is the summary of the repository."}"#,
        ].joined(separator: "\n")

        let usage = ACPUsage(used: 20_000, size: 1_000_000)
        let breakdown = parseSessionContextBreakdown(from: lines, reportedUsage: usage)

        #expect(breakdown != nil)
        guard let breakdown else { return }

        #expect(breakdown.totalUsedTokens == 20_000)
        #expect(breakdown.contextWindowSize == 1_000_000)
        #expect(breakdown.freeTokens == 980_000)
        #expect(breakdown.compactionCount == 0)

        let segmentSum = breakdown.segments.reduce(0) { $0 + $1.tokens }
        #expect(segmentSum == 20_000)

        let systemTokens = breakdown.tokens(for: .systemAndTools)
        let toolTokens = breakdown.tokens(for: .toolCalls)
        let agentTokens = breakdown.tokens(for: .agentResponses)
        let userTokens = breakdown.tokens(for: .userMessages)

        #expect(systemTokens > 13_000)
        #expect(toolTokens > agentTokens)
        #expect(toolTokens > userTokens)
        #expect(userTokens > 0)
        #expect(agentTokens > 0)
    }

    @Test func fallsBackToLastObservedPlannerTokensWhenReportedUsageIsNil() {
        let lines = [
            #"{"step_index":0,"type":"USER_INPUT","content":"Hello"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":12000,"cache_read_tokens":0,"output_tokens":200,"content":"Hi there!"}"#,
        ].joined(separator: "\n")

        let breakdown = parseSessionContextBreakdown(from: lines, reportedUsage: nil)
        #expect(breakdown != nil)
        #expect(breakdown?.totalUsedTokens == 12_200)
        #expect(breakdown?.contextWindowSize == 0)
        #expect(breakdown?.segments.reduce(0) { $0 + $1.tokens } == 12_200)
        #expect(breakdown?.lastTurnUsage == ACPPromptUsage(
            inputTokens: 12_000,
            outputTokens: 200,
            cachedReadTokens: 0,
            cachedWriteTokens: nil,
            totalTokens: 12_200
        ))
    }

    @Test func aggregatesLastTurnCacheUsageFromTranscriptAndPreservesCompletedTurnOnPendingUserInput() {
        let twoTurnLines = [
            #"{"step_index":0,"type":"USER_INPUT","content":"Turn 1"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":15409,"cache_read_tokens":0,"output_tokens":75,"content":"Step 1"}"#,
            #"{"step_index":2,"type":"GENERIC","content":"tool output"}"#,
            #"{"step_index":3,"type":"PLANNER_RESPONSE","input_tokens":2313,"cache_read_tokens":13205,"output_tokens":7,"content":"Done 1"}"#,
            #"{"step_index":4,"type":"USER_INPUT","content":"Turn 2"}"#,
            #"{"step_index":5,"type":"PLANNER_RESPONSE","input_tokens":2130,"cache_read_tokens":13469,"output_tokens":16,"content":"Done 2"}"#,
            #"{"step_index":6,"type":"USER_INPUT","content":"Turn 3 pending"}"#,
        ].joined(separator: "\n")

        let breakdown = parseSessionContextBreakdown(from: twoTurnLines, reportedUsage: nil)
        #expect(breakdown?.lastTurnUsage == ACPPromptUsage(
            inputTokens: 2_130,
            outputTokens: 16,
            cachedReadTokens: 13_469,
            cachedWriteTokens: nil,
            totalTokens: 15_615
        ))
        #expect(breakdown?.lastTurnUsage.flatMap(promptCacheHitPercent) == 86)

        // 複数ステップの 1 ターンではステップ合計が agy acp の turnUsage と一致する
        let singleMultiStepTurn = [
            #"{"step_index":0,"type":"USER_INPUT","content":"Run tool"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":15409,"cache_read_tokens":0,"output_tokens":75}"#,
            #"{"step_index":2,"type":"PLANNER_RESPONSE","input_tokens":2313,"cache_read_tokens":13205,"output_tokens":7}"#,
        ].joined(separator: "\n")
        let multiStepBreakdown = parseSessionContextBreakdown(from: singleMultiStepTurn, reportedUsage: nil)
        #expect(multiStepBreakdown?.lastTurnUsage == ACPPromptUsage(
            inputTokens: 17_722,
            outputTokens: 82,
            cachedReadTokens: 13_205,
            cachedWriteTokens: nil,
            totalTokens: 31_009
        ))
        #expect(multiStepBreakdown?.lastTurnUsage.flatMap(promptCacheHitPercent) == 43)

        // cache_read_tokens が記録されていない場合は cachedReadTokens を nil のままにする
        let withoutCacheField = [
            #"{"step_index":0,"type":"USER_INPUT","content":"No cache field"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":5000,"output_tokens":100}"#,
        ].joined(separator: "\n")
        let noCacheBreakdown = parseSessionContextBreakdown(from: withoutCacheField, reportedUsage: nil)
        #expect(noCacheBreakdown?.lastTurnUsage?.cachedReadTokens == nil)
        #expect(noCacheBreakdown?.lastTurnUsage.flatMap(promptCacheHitPercent) == nil)
    }

    @Test func detectsCompactionAndCountsOnlyPostCompactionConversationWeight() {
        let hugeOldToolOutput = String(repeating: "old output ", count: 2000)
        let lines = [
            #"{"step_index":0,"type":"USER_INPUT","content":"Initial task"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":14000,"cache_read_tokens":0,"output_tokens":100,"content":"Working"}"#,
            #"{"step_index":2,"type":"GENERIC","content":"\#(hugeOldToolOutput)"}"#,
            #"{"step_index":3,"type":"PLANNER_RESPONSE","input_tokens":50000,"cache_read_tokens":14000,"output_tokens":200,"content":"Before compaction"}"#,
            // Compaction drops totalInput from 64,000 -> 20,000
            #"{"step_index":4,"type":"PLANNER_RESPONSE","input_tokens":20000,"cache_read_tokens":0,"output_tokens":300,"content":"After compaction summary response with plenty of text."}"#,
            #"{"step_index":5,"type":"USER_INPUT","content":"Continue with the next step please."}"#,
        ].joined(separator: "\n")

        let usage = ACPUsage(used: 20_300, size: 1_000_000)
        let breakdown = parseSessionContextBreakdown(from: lines, reportedUsage: usage)

        #expect(breakdown != nil)
        guard let breakdown else { return }

        #expect(breakdown.compactionCount == 1)
        #expect(breakdown.tokens(for: .toolCalls) == 0)
        #expect(breakdown.tokens(for: .agentResponses) > 0)
        #expect(breakdown.tokens(for: .userMessages) > 0)
        #expect(breakdown.segments.reduce(0) { $0 + $1.tokens } == 20_300)
    }

    @Test func loadsFullTranscriptAndFallsBackToCompactTranscript() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionContextBreakdownTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionId = "session-123"
        let logsDir = tempRoot
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let compactLine = #"{"step_index":0,"type":"USER_INPUT","content":"Compact only"}"# + "\n"
            + #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":10000,"cache_read_tokens":0,"output_tokens":100,"content":"Reply"}"#
        try compactLine.write(
            to: logsDir.appendingPathComponent("transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let fallbackResult = loadSessionContextBreakdown(
            sessionId: sessionId,
            reportedUsage: ACPUsage(used: 10_100, size: 1_000_000),
            brainDirectoryURL: tempRoot
        )
        #expect(fallbackResult != nil)
        #expect(fallbackResult?.totalUsedTokens == 10_100)

        let fullLine = #"{"step_index":0,"type":"USER_INPUT","content":"Full transcript"}"# + "\n"
            + #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":15000,"cache_read_tokens":0,"output_tokens":500,"content":"Full reply"}"#
        try fullLine.write(
            to: logsDir.appendingPathComponent("transcript_full.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let fullResult = loadSessionContextBreakdown(
            sessionId: sessionId,
            reportedUsage: nil,
            brainDirectoryURL: tempRoot
        )
        #expect(fullResult?.totalUsedTokens == 15_500)
    }

    @Test func loadSessionContextBreakdownIfChangedSkipsWhenStampUnchangedAndReloadsOnChange() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-context-stamp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionId = "stamp-session"
        let logsDir = tempRoot
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let transcriptURL = logsDir.appendingPathComponent("transcript_full.jsonl")
        let initial = #"{"step_index":0,"type":"USER_INPUT","content":"Hello"}"# + "\n"
            + #"{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":10000,"cache_read_tokens":0,"output_tokens":200,"content":"Reply"}"#
        try initial.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let usage1 = ACPUsage(used: 10_200, size: 1_000_000)
        let first = loadSessionContextBreakdownIfChanged(
            sessionId: sessionId,
            reportedUsage: usage1,
            previousStamp: nil,
            brainDirectoryURL: tempRoot
        )
        #expect(first?.breakdown?.totalUsedTokens == 10_200)

        let unchanged = loadSessionContextBreakdownIfChanged(
            sessionId: sessionId,
            reportedUsage: usage1,
            previousStamp: first?.stamp,
            brainDirectoryURL: tempRoot
        )
        #expect(unchanged == nil)

        let usage2 = ACPUsage(used: 12_000, size: 1_000_000)
        let usageChanged = loadSessionContextBreakdownIfChanged(
            sessionId: sessionId,
            reportedUsage: usage2,
            previousStamp: first?.stamp,
            brainDirectoryURL: tempRoot
        )
        #expect(usageChanged?.breakdown?.totalUsedTokens == 12_000)

        let grown = initial + "\n"
            + #"{"step_index":2,"type":"USER_INPUT","content":"Follow up"}"# + "\n"
            + #"{"step_index":3,"type":"PLANNER_RESPONSE","input_tokens":18000,"cache_read_tokens":0,"output_tokens":300,"content":"Second reply"}"#
        try grown.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let fileChanged = loadSessionContextBreakdownIfChanged(
            sessionId: sessionId,
            reportedUsage: nil,
            previousStamp: usageChanged?.stamp,
            brainDirectoryURL: tempRoot
        )
        #expect(fileChanged?.breakdown?.totalUsedTokens == 18_300)
    }
}
