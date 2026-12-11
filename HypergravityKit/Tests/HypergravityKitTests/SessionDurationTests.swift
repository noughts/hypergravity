import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct SessionDurationTests {
    @Test func parseSessionDurationExtractsFirstAndLastMessageTimestamps() throws {
        let transcript = """
        {"step_index":0,"type":"SYSTEM_MESSAGE","created_at":"2026-12-11T05:00:00Z","content":"boot"}
        {"step_index":1,"type":"USER_INPUT","created_at":"2026-12-11T05:19:21Z","content":"hello"}
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-12-11T05:19:25.500Z","content":"thinking"}
        {"step_index":3,"type":"GENERIC","created_at":"2026-12-11T05:25:00Z","content":"tool output"}
        {"step_index":4,"type":"PLANNER_RESPONSE","created_at":"2026-12-11T05:36:36Z","content":"done"}
        {"step_index":5,"type":"GENERIC","created_at":"2026-12-11T05:40:00Z","content":"trailing non-message"}
        """

        let summary = try #require(parseSessionDuration(from: transcript))
        #expect(summary.firstMessageAt == parseISO8601Date("2026-12-11T05:19:21Z"))
        #expect(summary.lastMessageAt == parseISO8601Date("2026-12-11T05:36:36Z"))
        #expect(summary.duration == 1_035)
    }

    @Test func parseSessionDurationHandlesSingleMessageAndRunningState() throws {
        let transcript = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-11T06:10:00Z","content":"start"}
        """

        let summary = try #require(parseSessionDuration(from: transcript))
        #expect(summary.duration == 0)

        let later = try #require(parseISO8601Date("2026-12-11T06:12:30Z"))
        #expect(summary.duration(isRunning: false, now: later) == 0)
        #expect(summary.duration(isRunning: true, now: later) == 150)

        // now が lastMessageAt より前でも負にならない
        let earlier = try #require(parseISO8601Date("2026-12-11T06:09:00Z"))
        #expect(summary.duration(isRunning: true, now: earlier) == 0)
    }

    @Test func parseSessionDurationReturnsNilForEmptyOrNonMessageTranscripts() {
        #expect(parseSessionDuration(from: "") == nil)
        #expect(parseSessionDuration(from: "not json\n") == nil)

        let nonMessages = """
        {"step_index":0,"type":"SYSTEM_MESSAGE","created_at":"2026-12-11T05:00:00Z"}
        {"step_index":1,"type":"GENERIC","created_at":"2026-12-11T05:05:00Z"}
        {"step_index":2,"type":"USER_INPUT","content":"missing created_at"}
        """
        #expect(parseSessionDuration(from: nonMessages) == nil)
    }

    @Test func parseSessionDurationFindsMinAndMaxRegardlessOfLineOrder() throws {
        let transcript = """
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-12-11T05:30:00Z"}
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-11T05:10:00Z"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-11T05:20:00Z"}
        """

        let summary = try #require(parseSessionDuration(from: transcript))
        #expect(summary.duration == 1_200)
    }

    @Test func formatSessionDurationFormatsBoundaryValues() {
        #expect(formatSessionDuration(-5) == "0s")
        #expect(formatSessionDuration(0) == "0s")
        #expect(formatSessionDuration(42) == "42s")
        #expect(formatSessionDuration(59.4) == "59s")
        #expect(formatSessionDuration(59.6) == "1m")
        #expect(formatSessionDuration(60) == "1m")
        #expect(formatSessionDuration(154) == "2m 34s")
        #expect(formatSessionDuration(1_035) == "17m 15s")
        #expect(formatSessionDuration(3_599) == "59m 59s")
        #expect(formatSessionDuration(3_600) == "1h")
        #expect(formatSessionDuration(4_500) == "1h 15m")
        #expect(formatSessionDuration(86_400) == "1d")
        #expect(formatSessionDuration(90_000) == "1d 1h")
    }

    @Test func formatSessionDurationRangeHandlesSameDayCrossDayAndRunning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 9 * 3_600))
        let locale = Locale(identifier: "en_US_POSIX")

        let start = try #require(parseISO8601Date("2026-12-11T05:19:00Z")) // 14:19 JST
        let sameDayEnd = try #require(parseISO8601Date("2026-12-11T05:36:00Z")) // 14:36 JST
        let nextDayEnd = try #require(parseISO8601Date("2026-12-12T05:36:00Z")) // Dec 12 14:36 JST

        let sameDay = formatSessionDurationRange(
            firstMessageAt: start,
            lastMessageAt: sameDayEnd,
            isRunning: false,
            calendar: calendar,
            locale: locale
        )
        #expect(sameDay.contains("–"))
        #expect(sameDay.components(separatedBy: "Dec").count == 2)

        let crossDay = formatSessionDurationRange(
            firstMessageAt: start,
            lastMessageAt: nextDayEnd,
            isRunning: false,
            calendar: calendar,
            locale: locale
        )
        #expect(crossDay.components(separatedBy: "Dec").count == 3)

        let running = formatSessionDurationRange(
            firstMessageAt: start,
            lastMessageAt: sameDayEnd,
            isRunning: true,
            calendar: calendar,
            locale: locale
        )
        #expect(running.hasSuffix("– …"))
    }

    @Test func loadSessionDurationReadsTranscriptFromBrainDirectory() throws {
        let tempBrain = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravitySessionDurationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBrain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBrain) }

        #expect(loadSessionDuration(sessionId: "", brainDirectoryURL: tempBrain) == nil)
        #expect(loadSessionDuration(sessionId: "missing", brainDirectoryURL: tempBrain) == nil)

        let transcriptURL = agyTranscriptFileURL(sessionId: "sess-1", brainDirectoryURL: tempBrain)
        try FileManager.default.createDirectory(
            at: transcriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let content = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-11T05:00:00Z"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-11T05:08:20Z"}
        """
        try content.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let summary = try #require(loadSessionDuration(sessionId: "sess-1", brainDirectoryURL: tempBrain))
        #expect(summary.duration == 500)
    }
}
