import Foundation
import Testing
@testable import HypergravityKit

struct SessionCostTests {
    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        return components.date!
    }

    private func isClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    // MARK: - Pricing & Step Cost

    @Test func normalizesModelNamesAndResolvesPricing() {
        let dec2026 = utcDate(year: 2026, month: 12, day: 10)
        let jan2027 = utcDate(year: 2027, month: 1, day: 2)

        #expect(normalizedGeminiModelID("gemini/gemini-3.6-flash") == "gemini-3.6-flash")
        #expect(normalizedGeminiModelID("models/Gemini-4-Neon-Medium") == "gemini-4-neon-medium")

        let neon = geminiModelPricing(for: "gemini-4-neon-medium", at: dec2026)
        #expect(neon?.inputPerMillion == 3.00)
        #expect(neon?.cacheReadPerMillion == 0.15)
        #expect(neon?.outputPerMillion == 15.00)

        let carbon = geminiModelPricing(for: "gemini-4-carbon-high", at: dec2026)
        let argon = geminiModelPricing(for: "gemini-4-argon-low", at: dec2026)
        #expect(carbon == argon)
        #expect(carbon?.inputPerMillion == 4.00)

        let hydrogen = geminiModelPricing(for: "gemini-4-hydrogen-medium", at: dec2026)
        let helium = geminiModelPricing(for: "gemini-helium-high", at: dec2026)
        #expect(helium == hydrogen)
        #expect(helium?.inputPerMillion == 1.50)

        let flashPromo = geminiModelPricing(for: "gemini/gemini-3.8-flash", at: dec2026)
        #expect(flashPromo?.inputPerMillion == 0.75)
        #expect(flashPromo?.outputPerMillion == 3.75)

        let flashRegular = geminiModelPricing(for: "gemini-3.8-flash-medium", at: jan2027)
        #expect(flashRegular?.inputPerMillion == 1.50)
        #expect(flashRegular?.outputPerMillion == 7.50)

        let flashLite = geminiModelPricing(for: "gemini-3.1-flash-lite-preview", at: dec2026)
        #expect(flashLite?.inputPerMillion == 0.25)
        #expect(flashLite?.cacheReadPerMillion == 0.025)
        #expect(flashLite?.outputPerMillion == 1.50)

        #expect(geminiModelPricing(for: "unknown-model-xyz", at: dec2026) == nil)
    }

    @Test func computesStepCostIncludingCacheAndLongContextTier() {
        let dec2026 = utcDate(year: 2026, month: 12, day: 10)

        // Gemini 4 Neon: input $3/M, cache $0.15/M, output $15/M
        let neonCost = stepCostUSD(
            model: "gemini-4-neon-medium",
            inputTokens: 100_000,
            cacheReadTokens: 200_000,
            outputTokens: 10_000,
            at: dec2026
        )
        // 0.30 + 0.03 + 0.15 = 0.48
        #expect(neonCost.map { isClose($0, 0.48) } == true)

        // Gemini 3.1 Pro <= 200k prompt (input + cacheRead = 200_000): $2 / $0.20 / $12
        let proShort = stepCostUSD(
            model: "gemini-3.1-pro-low",
            inputTokens: 50_000,
            cacheReadTokens: 150_000,
            outputTokens: 10_000,
            at: dec2026
        )
        // 0.10 + 0.03 + 0.12 = 0.25
        #expect(proShort.map { isClose($0, 0.25) } == true)

        // Gemini 3.1 Pro > 200k prompt (input + cacheRead = 250_000): $4 / $0.40 / $18
        let proLong = stepCostUSD(
            model: "gemini-3.1-pro-low",
            inputTokens: 100_000,
            cacheReadTokens: 150_000,
            outputTokens: 10_000,
            at: dec2026
        )
        // 0.40 + 0.06 + 0.18 = 0.64
        #expect(proLong.map { isClose($0, 0.64) } == true)
    }

    // MARK: - Transcript Parsing

    @Test func extractsChildTranscriptURLsOnlyFromSubagentCreationOutput() {
        let brainDir = URL(fileURLWithPath: "/tmp/test-brain", isDirectory: true)

        let subagentContent = """
        Created At: 2026-12-10T19:02:27+09:00
        Completed At: 2026-12-10T19:02:27+09:00
        Created the following subagent:
        {
          "conversationId":  "ace9f0f0-3a67-4274-8637-c552c5939aa1",
          "logAbsoluteUri":  "file:///tmp/test-brain/ace9f0f0-3a67-4274-8637-c552c5939aa1/.system_generated/logs/transcript.jsonl"
        }
        """
        let extracted = extractChildTranscriptURLs(from: subagentContent, brainDirectoryURL: brainDir)
        #expect(extracted == [
            URL(fileURLWithPath: "/tmp/test-brain/ace9f0f0-3a67-4274-8637-c552c5939aa1/.system_generated/logs/transcript.jsonl")
        ])

        // Regular tool output mentioning conversationId should not be treated as a subagent.
        let unrelatedContent = """
        {"conversationId": "11111111-1111-1111-1111-111111111111"}
        """
        #expect(extractChildTranscriptURLs(from: unrelatedContent, brainDirectoryURL: brainDir).isEmpty)

        // Fallback to conversationId when logAbsoluteUri is absent.
        let idOnlyContent = """
        Created the following subagent:
        {
          "conversationId": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        }
        """
        let fallbackURLs = extractChildTranscriptURLs(from: idOnlyContent, brainDirectoryURL: brainDir)
        #expect(fallbackURLs == [
            agyTranscriptFileURL(sessionId: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", brainDirectoryURL: brainDir)
        ])
    }

    @Test func ignoresPartialTrailingLineAndTracksUnpricedModels() {
        let brainDir = URL(fileURLWithPath: "/tmp/test-brain", isDirectory: true)
        let text = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:00Z","model":"gemini-4-neon-medium","input_tokens":100000,"cache_read_tokens":0,"output_tokens":0}
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:01:00Z","model":"mystery-model","input_tokens":50000,"cache_read_tokens":0,"output_tokens":1000}
        {"step_index":3,"type":"PLANNER_RESPONSE","model":"truncated-line
        """

        let contribution = parseTranscriptCostContribution(
            from: text,
            brainDirectoryURL: brainDir,
            fallbackDate: utcDate(year: 2026, month: 12, day: 10)
        )
        #expect(contribution.stepCount == 2)
        #expect(contribution.hasPricedSteps == true)
        #expect(contribution.hasUnpricedModels == true)
        #expect(isClose(contribution.costUSD, 0.30))
    }

    @Test func marksSummaryAsUnpricedOnlyWhenNoStepsMatchPricing() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-cost-unpriced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionID = "unpriced-only"
        let transcriptURL = agyTranscriptFileURL(sessionId: sessionID, brainDirectoryURL: tempRoot)
        try FileManager.default.createDirectory(
            at: transcriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let jsonl = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-19T08:00:00Z","model":"unknown-future-model","input_tokens":50000,"cache_read_tokens":0,"output_tokens":1000}
        """
        try jsonl.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let summary = aggregateSessionCost(
            sessionId: sessionID,
            brainDirectoryURL: tempRoot,
            fallbackDate: utcDate(year: 2026, month: 12, day: 19)
        )
        #expect(summary?.hasPricedSteps == false)
        #expect(summary?.hasUnpricedModels == true)
        #expect(summary?.totalCost == nil)
    }

    // MARK: - Recursive Aggregation Integration Tests

    @Test func aggregatesParentChildAndGrandchildTranscriptsWithoutDoubleCounting() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-cost-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let parentID = "11111111-1111-1111-1111-111111111111"
        let childID = "22222222-2222-2222-2222-222222222222"
        let grandchildID = "33333333-3333-3333-3333-333333333333"

        let parentURL = agyTranscriptFileURL(sessionId: parentID, brainDirectoryURL: tempRoot)
        let childURL = agyTranscriptFileURL(sessionId: childID, brainDirectoryURL: tempRoot)
        let grandchildURL = agyTranscriptFileURL(sessionId: grandchildID, brainDirectoryURL: tempRoot)

        for url in [parentURL, childURL, grandchildURL] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }

        // Parent: Gemini 4 Neon, 100k input = $0.30, spawns child
        let parentJSONL = """
        {"step_index":0,"type":"USER_INPUT","content":"Start"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:00Z","model":"gemini-4-neon-medium","input_tokens":100000,"cache_read_tokens":0,"output_tokens":0}
        {"step_index":2,"type":"GENERIC","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"\(childID)\\",\\n  \\"logAbsoluteUri\\": \\"\(childURL.absoluteString)\\"\\n}"}
        """

        // Child: Gemini 3.1 Flash-Lite, 200k input ($0.05) + 10k output ($0.015) = $0.065, spawns grandchild + cycle back to parent
        let childJSONL = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:05Z","model":"gemini-3.1-flash-lite-preview","input_tokens":200000,"cache_read_tokens":0,"output_tokens":10000}
        {"step_index":2,"type":"GENERIC","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"\(grandchildID)\\",\\n  \\"logAbsoluteUri\\": \\"\(grandchildURL.absoluteString)\\"\\n}"}
        {"step_index":3,"type":"GENERIC","content":"Created the following subagent:\\n{\\n  \\"conversationId\\": \\"\(parentID)\\",\\n  \\"logAbsoluteUri\\": \\"\(parentURL.absoluteString)\\"\\n}"}
        """

        // Grandchild: Gemini 4 Hydrogen, 100k input ($0.15) + 200k cache ($0.015) = $0.165
        let grandchildJSONL = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T10:00:10Z","model":"gemini-4-hydrogen-medium","input_tokens":100000,"cache_read_tokens":200000,"output_tokens":0}
        """

        try parentJSONL.write(to: parentURL, atomically: true, encoding: .utf8)
        try childJSONL.write(to: childURL, atomically: true, encoding: .utf8)
        try grandchildJSONL.write(to: grandchildURL, atomically: true, encoding: .utf8)

        let summary = aggregateSessionCost(
            sessionId: parentID,
            brainDirectoryURL: tempRoot,
            fallbackDate: utcDate(year: 2026, month: 12, day: 10)
        )

        #expect(summary != nil)
        #expect(summary.map { isClose($0.mainCostUSD, 0.30) } == true)
        #expect(summary.map { isClose($0.subagentsCostUSD, 0.23) } == true)
        #expect(summary.map { isClose($0.totalCostUSD, 0.53) } == true)
        #expect(summary?.subagentCount == 2)
        #expect(summary?.hasPricedSteps == true)
        #expect(summary?.hasUnpricedModels == false)
    }

    @Test func returnsNilWhenTranscriptMissingOrHasNoPlannerSteps() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-cost-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        #expect(aggregateSessionCost(sessionId: "missing-session", brainDirectoryURL: tempRoot) == nil)

        let emptyID = "empty-session"
        let emptyURL = agyTranscriptFileURL(sessionId: emptyID, brainDirectoryURL: tempRoot)
        try FileManager.default.createDirectory(at: emptyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"step_index":0,"type":"USER_INPUT","content":"hello"}"#
            .write(to: emptyURL, atomically: true, encoding: .utf8)

        #expect(aggregateSessionCost(sessionId: emptyID, brainDirectoryURL: tempRoot) == nil)
    }

    @Test func aggregateSessionCostIfChangedSkipsWhenStampUnchangedAndReloadsOnChange() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-cost-stamp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionID = "stamp-session"
        let transcriptURL = agyTranscriptFileURL(sessionId: sessionID, brainDirectoryURL: tempRoot)
        try FileManager.default.createDirectory(at: transcriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let line1 = #"{"step_index":0,"type":"PLANNER_RESPONSE","model":"gemini-4-neon-medium","input_tokens":100000,"cache_read_tokens":0,"output_tokens":10000,"created_at":"2026-12-10T00:00:00Z"}"#
        try line1.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let fallback = utcDate(year: 2026, month: 12, day: 10)
        let first = aggregateSessionCostIfChanged(
            sessionId: sessionID,
            previousStamp: nil,
            brainDirectoryURL: tempRoot,
            fallbackDate: fallback
        )
        #expect(first?.summary != nil)

        let unchanged = aggregateSessionCostIfChanged(
            sessionId: sessionID,
            previousStamp: first?.stamp,
            brainDirectoryURL: tempRoot,
            fallbackDate: fallback
        )
        #expect(unchanged == nil)

        let line2 = line1 + "\n" + #"{"step_index":1,"type":"PLANNER_RESPONSE","model":"gemini-4-neon-medium","input_tokens":100000,"cache_read_tokens":0,"output_tokens":10000,"created_at":"2026-12-10T00:01:00Z"}"#
        try line2.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let updated = aggregateSessionCostIfChanged(
            sessionId: sessionID,
            previousStamp: first?.stamp,
            brainDirectoryURL: tempRoot,
            fallbackDate: fallback
        )
        #expect(updated?.summary != nil)
        if let firstCost = first?.summary?.totalCostUSD, let updatedCost = updated?.summary?.totalCostUSD {
            #expect(updatedCost > firstCost)
        }
    }
}
