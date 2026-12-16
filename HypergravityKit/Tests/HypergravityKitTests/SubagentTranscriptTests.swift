import Foundation
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite("SubagentTranscript")
struct SubagentTranscriptTests {
    private let brainDir = URL(fileURLWithPath: "/tmp/test-brain", isDirectory: true)

    @Test("resolveSubagentTranscriptURL pairs parallel subagent invocations from current turn only")
    func resolveParallelInvocationsFromParentTranscript() {
        let first = AgySubagentInvocation(
            id: "call-1",
            role: "Reuse Reviewer",
            typeName: "research",
            prompt: "Check reuse",
            model: "inherit",
            workspace: nil,
            status: .completed
        )
        let second = AgySubagentInvocation(
            id: "call-2",
            role: "Efficiency Reviewer",
            typeName: "research",
            prompt: "Check efficiency",
            model: "inherit",
            workspace: nil,
            status: .completed
        )

        let parentTranscript = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-10T10:00:00Z","content":"Old turn"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:01Z","tool_calls":[{"name":"invoke_subagent","args":{"Role":"\\"Reuse Reviewer\\"","TypeName":"\\"research\\""}}]}
        {"step_index":2,"type":"GENERIC","created_at":"2026-12-10T10:00:02Z","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"00000000-0000-0000-0000-000000000001\\"\\n}"}
        {"step_index":3,"type":"USER_INPUT","created_at":"2026-12-10T10:10:00Z","content":"New turn"}
        {"step_index":4,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:10:01Z","tool_calls":[{"name":"invoke_subagent","args":{"Role":"\\"Reuse Reviewer\\"","TypeName":"\\"research\\""}},{"name":"invoke_subagent","args":{"Role":"\\"Efficiency Reviewer\\"","TypeName":"\\"research\\""}}]}
        {"step_index":5,"type":"GENERIC","created_at":"2026-12-10T10:10:02Z","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"aaaa0000-0000-0000-0000-000000000001\\"\\n}"}
        {"step_index":6,"type":"GENERIC","created_at":"2026-12-10T10:10:03Z","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"bbbb0000-0000-0000-0000-000000000002\\"\\n}"}
        """

        let firstURL = resolveSubagentTranscriptURL(
            for: first,
            among: [first, second],
            parentTranscriptText: parentTranscript,
            brainDirectoryURL: brainDir
        )
        let secondURL = resolveSubagentTranscriptURL(
            for: second,
            among: [first, second],
            parentTranscriptText: parentTranscript,
            brainDirectoryURL: brainDir
        )

        #expect(
            firstURL?.path
                == "/tmp/test-brain/aaaa0000-0000-0000-0000-000000000001/.system_generated/logs/transcript.jsonl"
        )
        #expect(
            secondURL?.path
                == "/tmp/test-brain/bbbb0000-0000-0000-0000-000000000002/.system_generated/logs/transcript.jsonl"
        )
    }

    @Test("resolveSubagentTranscriptURL prefers direct outputText on invocation")
    func resolvePrefersDirectOutputText() {
        let invocation = AgySubagentInvocation(
            id: "call-direct",
            role: "Helper",
            typeName: "research",
            prompt: "Do work",
            model: nil,
            workspace: nil,
            status: .completed,
            outputText: """
            Created the following subagent:
            { "conversationId": "cccccccc-0000-0000-0000-000000000003" }
            """
        )

        let url = resolveSubagentTranscriptURL(
            for: invocation,
            among: [invocation],
            parentTranscriptText: nil,
            brainDirectoryURL: brainDir
        )

        #expect(
            url?.path
                == "/tmp/test-brain/cccccccc-0000-0000-0000-000000000003/.system_generated/logs/transcript.jsonl"
        )
    }

    @Test("parseSubagentTranscript extracts steps, tool summaries, model, and latest timestamp")
    func parseTranscriptEntries() {
        let transcript = """
        {"step_index":0,"type":"SYSTEM_MESSAGE","created_at":"2026-12-10T10:33:40Z","content":"Initial task"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:33:41Z","model":"gemini-4-neon-medium","thinking":"**Inspecting files**\\n\\nChecking SessionRailView.swift","tool_calls":[{"name":"read_file","args":{"Path":"\\"/repo/Sources/SessionRailView.swift\\""}},{"name":"run_command","args":{"toolSummary":"\\"Run unit tests\\"","CommandLine":"\\"swift test\\""}}]}
        {"step_index":2,"type":"GENERIC","created_at":"2026-12-10T10:33:50Z","content":"Showing lines 1-100"}
        {"step_index":3,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:33:52Z","model":"gemini-4-neon-medium","content":"Done checking files."}
        not-valid-json
        """

        let snapshot = parseSubagentTranscript(
            from: transcript,
            fileModificationDate: parseISO8601Date("2026-12-10T10:33:55Z")
        )

        #expect(snapshot.totalStepCount == 4)
        #expect(snapshot.model == "gemini-4-neon-medium")
        #expect(snapshot.lastUpdatedAt == parseISO8601Date("2026-12-10T10:33:55Z"))
        #expect(snapshot.steps.count == 2)

        let first = snapshot.steps[0]
        #expect(first.stepIndex == 1)
        #expect(first.thinkingTitle == "Inspecting files")
        #expect(first.thinkingBody == "Checking SessionRailView.swift")
        #expect(first.toolCalls.count == 2)
        #expect(first.toolCalls[0].name == "read_file")
        #expect(first.toolCalls[0].detail == "SessionRailView.swift")
        #expect(first.toolCalls[1].name == "run_command")
        #expect(first.toolCalls[1].detail == "Run unit tests")
        #expect(first.message == nil)

        let second = snapshot.steps[1]
        #expect(second.stepIndex == 3)
        #expect(second.message == "Done checking files.")
    }

    @Test("subagentLastUpdatedRelativeText formats elapsed buckets")
    func relativeTimeFormatting() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let en = Locale(identifier: "en_US")
        #expect(subagentLastUpdatedRelativeText(since: base, now: base.addingTimeInterval(2), locale: en) == "Just now")
        #expect(subagentLastUpdatedRelativeText(since: base, now: base.addingTimeInterval(15), locale: en) == "15s ago")
        #expect(subagentLastUpdatedRelativeText(since: base, now: base.addingTimeInterval(180), locale: en) == "3m ago")
        #expect(subagentLastUpdatedRelativeText(since: base, now: base.addingTimeInterval(7200), locale: en) == "2h ago")
    }

    @Test("subagentActivityFreshness classifies nil, active, and stale timestamps at 60s boundary")
    func activityFreshnessClassification() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(subagentActivityFreshness(lastUpdatedAt: nil, now: base) == .unknown)
        #expect(subagentActivityFreshness(lastUpdatedAt: base, now: base.addingTimeInterval(0)) == .active)
        #expect(subagentActivityFreshness(lastUpdatedAt: base, now: base.addingTimeInterval(59.9)) == .active)
        #expect(subagentActivityFreshness(lastUpdatedAt: base, now: base.addingTimeInterval(60)) == .stale)
        #expect(subagentActivityFreshness(lastUpdatedAt: base, now: base.addingTimeInterval(180)) == .stale)
    }

    @Test("SubagentActivityTimelineSchedule starts with startDate and transitions at staleAt only when in the future")
    func activityTimelineScheduleEntries() {
        let lastUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let staleAt = lastUpdatedAt.addingTimeInterval(subagentActivityStaleThreshold)
        let schedule = SubagentActivityTimelineSchedule(staleAt: staleAt)

        let activeNow = lastUpdatedAt.addingTimeInterval(12)
        let activeEntries = schedule.entries(from: activeNow, mode: .normal)
        #expect(activeEntries == [activeNow, staleAt])
        #expect(subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: activeEntries[0]) == .active)
        #expect(subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: activeEntries[1]) == .stale)

        let boundaryEntries = schedule.entries(from: staleAt, mode: .normal)
        #expect(boundaryEntries == [staleAt])
        #expect(subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: boundaryEntries[0]) == .stale)

        let staleNow = lastUpdatedAt.addingTimeInterval(125)
        let staleEntries = schedule.entries(from: staleNow, mode: .normal)
        #expect(staleEntries == [staleNow])
        #expect(subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: staleEntries[0]) == .stale)
    }

    @Test("resolveSubagentTranscriptURLs resolves mixed direct and parent-paired invocations in one pass")
    func resolveBatchInvocations() {
        let direct = AgySubagentInvocation(
            id: "call-direct",
            role: "Direct",
            typeName: "research",
            prompt: "Direct prompt",
            model: nil,
            workspace: nil,
            status: .completed,
            outputText: #"Created the following subagent: { "conversationId": "dddd0000-0000-0000-0000-000000000001" }"#
        )
        let paired = AgySubagentInvocation(
            id: "call-paired",
            role: "Paired",
            typeName: "research",
            prompt: "Paired prompt",
            model: nil,
            workspace: nil,
            status: .completed
        )

        let parentTranscript = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-10T10:00:00Z","content":"Run"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:01Z","tool_calls":[{"name":"invoke_subagent","args":{"Role":"\\"Direct\\"","TypeName":"\\"research\\""}},{"name":"invoke_subagent","args":{"Role":"\\"Paired\\"","TypeName":"\\"research\\""}}]}
        {"step_index":2,"type":"GENERIC","created_at":"2026-12-10T10:00:02Z","content":"Created the following subagent: {\\"conversationId\\": \\"dddd0000-0000-0000-0000-000000000001\\"}"}
        {"step_index":3,"type":"GENERIC","created_at":"2026-12-10T10:00:03Z","content":"Created the following subagent: {\\"conversationId\\": \\"eeee0000-0000-0000-0000-000000000002\\"}"}
        """

        let urls = resolveSubagentTranscriptURLs(
            for: [direct, paired],
            parentTranscriptText: parentTranscript,
            brainDirectoryURL: brainDir
        )

        #expect(
            urls["call-direct"]?.path
                == "/tmp/test-brain/dddd0000-0000-0000-0000-000000000001/.system_generated/logs/transcript.jsonl"
        )
        #expect(
            urls["call-paired"]?.path
                == "/tmp/test-brain/eeee0000-0000-0000-0000-000000000002/.system_generated/logs/transcript.jsonl"
        )
    }

    @Test("loadSubagentLastUpdatedDatesFromDisk resolves URLs and reads modification dates from disk")
    func loadLastUpdatedDatesFromDisk() throws {
        let tempBrain = FileManager.default.temporaryDirectory
            .appendingPathComponent("subagent-transcript-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBrain) }

        let parentId = "parent-0000-0000-0000-000000000001"
        let childId = "11111111-1111-1111-1111-111111111111"

        let parentURL = agyTranscriptFileURL(sessionId: parentId, brainDirectoryURL: tempBrain)
        let childURL = agyTranscriptFileURL(sessionId: childId, brainDirectoryURL: tempBrain)
        try FileManager.default.createDirectory(at: parentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: childURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let parentTranscript = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-10T10:00:00Z","content":"Start"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:01Z","tool_calls":[{"name":"invoke_subagent","args":{"Role":"\\"Reviewer\\"","TypeName":"\\"research\\""}}]}
        {"step_index":2,"type":"GENERIC","created_at":"2026-12-10T10:00:02Z","content":"Created the following subagent: {\\"conversationId\\": \\"\(childId)\\"}"}
        """
        try parentTranscript.write(to: parentURL, atomically: true, encoding: .utf8)
        try "{}\n".write(to: childURL, atomically: true, encoding: .utf8)

        let expectedDate = Date(timeIntervalSince1970: 1_700_000_500)
        try FileManager.default.setAttributes([.modificationDate: expectedDate], ofItemAtPath: childURL.path)

        let invocation = AgySubagentInvocation(
            id: "call-1",
            role: "Reviewer",
            typeName: "research",
            prompt: "Review",
            model: nil,
            workspace: nil,
            status: .completed
        )

        let firstPoll = loadSubagentLastUpdatedDatesFromDisk(
            for: [invocation],
            parentSessionId: parentId,
            knownURLs: [:],
            brainDirectoryURL: tempBrain
        )
        #expect(firstPoll.urls["call-1"] == childURL)
        #expect(firstPoll.lastUpdatedAt["call-1"] == expectedDate)

        // 2回目は親ファイルを消しても knownURLs から直接 stat できることを確認
        try FileManager.default.removeItem(at: parentURL)
        let updatedDate = Date(timeIntervalSince1970: 1_700_000_900)
        try FileManager.default.setAttributes([.modificationDate: updatedDate], ofItemAtPath: childURL.path)

        let secondPoll = loadSubagentLastUpdatedDatesFromDisk(
            for: [invocation],
            parentSessionId: parentId,
            knownURLs: firstPoll.urls,
            brainDirectoryURL: tempBrain
        )
        #expect(secondPoll.lastUpdatedAt["call-1"] == updatedDate)
    }
}
