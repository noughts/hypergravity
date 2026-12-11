import Foundation
import Testing
@testable import HypergravityKit

@Suite("BackgroundTasks")
struct BackgroundTasksTests {
    @Test("tracks running commands, daemons, and ignores still-running timeout notices")
    func tracksRunningCommandsAndDaemons() {
        let transcript = """
        {"step_index":10,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:30:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"swift test\\"","toolSummary":"\\"Unit test execution\\"","IsDaemon":"false"}},{"name":"run_command","args":{"CommandLine":"\\"npm run dev\\"","toolSummary":"\\"Dev server startup\\"","IsDaemon":"true"}}]}
        {"step_index":11,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:30:01Z","content":"Created At: 2026-12-11T16:30:01+09:00\\nTool is running as a background task with task id: sess-1/task-11\\nTask Description: swift test\\nTask logs are available at: file:///tmp/brain/sess-1/.system_generated/tasks/task-11.log"}
        {"step_index":12,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:30:02Z","content":"Created At: 2026-12-11T16:30:02+09:00\\nTool is running as a background task with task id: sess-1/task-12\\nTask Description: npm run dev\\nTask logs are available at: file:///tmp/brain/sess-1/.system_generated/tasks/task-12.log"}
        {"step_index":13,"type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-11T07:30:31Z","content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\\n\\n<SYSTEM_MESSAGE>\\n[Message] timestamp=2026-12-11T07:30:31Z sender=sess-1/task-11 priority=MESSAGE_PRIORITY_HIGH content=Background command is still running after 30s: swift test\\n</SYSTEM_MESSAGE>"}
        """

        let tasks = parseRunningBackgroundTasks(fromTranscript: transcript)
        #expect(tasks.count == 2)

        #expect(tasks[0].taskId == "sess-1/task-11")
        #expect(tasks[0].shortId == "task-11")
        #expect(tasks[0].kind == .command)
        #expect(tasks[0].title == "Unit test execution")
        #expect(tasks[0].detail == "swift test")
        #expect(tasks[0].logFileURL?.path == "/tmp/brain/sess-1/.system_generated/tasks/task-11.log")

        #expect(tasks[1].taskId == "sess-1/task-12")
        #expect(tasks[1].shortId == "task-12")
        #expect(tasks[1].kind == .daemon)
        #expect(tasks[1].title == "Dev server startup")
        #expect(tasks[1].detail == "npm run dev")
    }

    @Test("removes tasks on completion notice, manage_task kill, and server stop notice")
    func removesTasksOnStopEvents() {
        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:00:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"cmd-1\\""}},{"name":"run_command","args":{"CommandLine":"\\"cmd-2\\""}},{"name":"run_command","args":{"CommandLine":"\\"cmd-3\\""}}]}
        {"step_index":2,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:01Z","content":"Tool is running as a background task with task id: sess-1/task-2\\nTask Description: cmd-1"}
        {"step_index":3,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:02Z","content":"Tool is running as a background task with task id: sess-1/task-3\\nTask Description: cmd-2"}
        {"step_index":4,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:03Z","content":"Tool is running as a background task with task id: sess-1/task-4\\nTask Description: cmd-3"}
        {"step_index":5,"type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-11T07:00:10Z","content":"The following is a <SYSTEM_MESSAGE>\\n\\n<SYSTEM_MESSAGE>\\n[Message] timestamp=2026-12-11T07:00:10Z sender=sess-1/task-2 priority=MESSAGE_PRIORITY_HIGH content=Task id \\"sess-1/task-2\\" finished with result:\\nCommand exited with code 0.\\n</SYSTEM_MESSAGE>"}
        {"step_index":6,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:00:11Z","tool_calls":[{"name":"manage_task","args":{"Action":"\\"kill\\"","TaskId":"\\"task-3\\""}}]}
        {"step_index":7,"type":"GENERIC","status":"DONE","created_at":"2026-12-11T07:00:12Z","content":"Task \\"sess-1/task-3\\" cancelled."}
        {"step_index":8,"type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-11T07:00:20Z","content":"The following is a <SYSTEM_MESSAGE>\\n\\n<SYSTEM_MESSAGE>\\n[Message] timestamp=2026-12-11T07:00:20Z sender=system priority=MESSAGE_PRIORITY_LOW content=[Notice] All your subagents and background tasks have been stopped due to user force cancellation.\\n</SYSTEM_MESSAGE>"}
        {"step_index":9,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:01:00Z","tool_calls":[{"name":"run_workflow","args":{"Description":"\\"Review changed files\\""}}]}
        {"step_index":10,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:01:01Z","content":"Tool is running as a background task with task id: sess-1/task-10\\nTask Description: Review changed files"}
        """

        let tasks = parseRunningBackgroundTasks(fromTranscript: transcript)
        #expect(tasks.count == 1)
        #expect(tasks[0].taskId == "sess-1/task-10")
        #expect(tasks[0].kind == .workflow)
        #expect(tasks[0].title == "Review changed files")
    }

    @Test("distinguishes one-shot schedule timer firing from recurring cron firing")
    func tracksScheduleTimerAndCron() {
        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:00:00Z","tool_calls":[{"name":"schedule","args":{"CronExpression":"\\"\\"","DurationSeconds":"10","Prompt":"\\"Wake after 10s\\""}},{"name":"schedule","args":{"CronExpression":"\\"*/5 * * * *\\"","Prompt":"\\"Check CI status\\""}}]}
        {"step_index":2,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:01Z","content":"Tool is running as a background task with task id: sess-1/task-2\\nTask Description: Timer: 10s, Prompt: Wake after 10s"}
        {"step_index":3,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:02Z","content":"Tool is running as a background task with task id: sess-1/task-3\\nTask Description: Cron: */5 * * * *, Prompt: Check CI status"}
        {"step_index":4,"type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-11T07:00:11Z","content":"The following is a <SYSTEM_MESSAGE>\\n\\n<SYSTEM_MESSAGE>\\n[Message] timestamp=2026-12-11T07:00:11Z sender=sess-1/task-2 priority=MESSAGE_PRIORITY_HIGH content=Wake after 10s\\n</SYSTEM_MESSAGE>"}
        {"step_index":5,"type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-11T07:05:00Z","content":"The following is a <SYSTEM_MESSAGE>\\n\\n<SYSTEM_MESSAGE>\\n[Message] timestamp=2026-12-11T07:05:00Z sender=sess-1/task-3 priority=MESSAGE_PRIORITY_HIGH content=Check CI status\\n</SYSTEM_MESSAGE>"}
        """

        let tasks = parseRunningBackgroundTasks(fromTranscript: transcript)
        #expect(tasks.count == 1)
        #expect(tasks[0].taskId == "sess-1/task-3")
        #expect(tasks[0].kind == .cron)
        #expect(tasks[0].title == "Check CI status")
    }

    @Test("loadRunningBackgroundTasks drops tasks cancelled in undelivered messages")
    func loadsAndAppliesUndeliveredStopMessages() throws {
        let fm = FileManager.default
        let tempBrain = fm.temporaryDirectory.appendingPathComponent(
            "hg-bg-test-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempBrain) }

        let sessionId = "sess-disk-1"
        let logsDir = tempBrain
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(".system_generated/logs", isDirectory: true)
        let messagesDir = tempBrain
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(".system_generated/messages", isDirectory: true)
        let undeliveredDir = messagesDir.appendingPathComponent("undelivered", isDirectory: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: undeliveredDir, withIntermediateDirectories: true)

        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:00:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"sleep 60\\"","toolSummary":"\\"Long build\\""}},{"name":"run_command","args":{"CommandLine":"\\"sleep 120\\"","toolSummary":"\\"Still running\\""}}]}
        {"step_index":2,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:01Z","content":"Tool is running as a background task with task id: sess-disk-1/task-2"}
        {"step_index":3,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:02Z","content":"Tool is running as a background task with task id: sess-disk-1/task-3"}
        """
        try transcript.write(
            to: logsDir.appendingPathComponent("transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let msgId = "msg-cancel-2"
        let msgJSON = """
        {"id":"\(msgId)","sender":"sess-disk-1/task-2","content":"Task id \\"sess-disk-1/task-2\\" was canceled with result:\\nTool execution was canceled"}
        """
        try msgJSON.write(
            to: messagesDir.appendingPathComponent("\(msgId).json"),
            atomically: true,
            encoding: .utf8
        )
        try Data().write(to: undeliveredDir.appendingPathComponent(msgId))

        let tasks = loadRunningBackgroundTasks(sessionId: sessionId, brainDirectoryURL: tempBrain)
        #expect(tasks.count == 1)
        #expect(tasks[0].taskId == "sess-disk-1/task-3")
        #expect(tasks[0].title == "Still running")
    }

    @Test("loadBackgroundTaskLogSnapshotIfChanged reads tail and skips unchanged files")
    func readsLogTailAndRespectsStamp() throws {
        let fm = FileManager.default
        let logURL = fm.temporaryDirectory.appendingPathComponent("hg-bg-log-\(UUID().uuidString).log")
        defer { try? fm.removeItem(at: logURL) }

        let initialContent = "line-1\r\nline-2\r\nline-3\r\n"
        try initialContent.write(to: logURL, atomically: true, encoding: .utf8)

        let first = loadBackgroundTaskLogSnapshotIfChanged(at: logURL, previousStamp: nil, maxBytes: 1024)
        #expect(first != nil)
        #expect(first?.snapshot.text == "line-1\nline-2\nline-3\n")
        #expect(first?.snapshot.isTruncated == false)

        let unchanged = loadBackgroundTaskLogSnapshotIfChanged(
            at: logURL,
            previousStamp: first?.stamp,
            maxBytes: 1024
        )
        #expect(unchanged == nil)

        let largeContent = (1...50).map { "log line number \($0)" }.joined(separator: "\n") + "\n"
        try largeContent.write(to: logURL, atomically: true, encoding: .utf8)

        let truncated = loadBackgroundTaskLogSnapshotIfChanged(
            at: logURL,
            previousStamp: first?.stamp,
            maxBytes: 80
        )
        #expect(truncated != nil)
        #expect(truncated?.snapshot.isTruncated == true)
        #expect(truncated?.snapshot.text.contains("log line number 50") == true)
        #expect(truncated?.snapshot.text.contains("log line number 1\n") == false)
    }

    @Test("loadRunningBackgroundTasksIfChanged skips re-reading when stamp is unchanged")
    func skipsRereadingWhenTranscriptAndUndeliveredUnchanged() throws {
        let fm = FileManager.default
        let tempBrain = fm.temporaryDirectory.appendingPathComponent(
            "hg-bg-stamp-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempBrain) }

        let sessionId = "sess-stamp-1"
        let logsDir = tempBrain
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(".system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-11T07:00:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"sleep 60\\"","toolSummary":"\\"Build\\""}}]}
        {"step_index":2,"type":"GENERIC","status":"RUNNING","created_at":"2026-12-11T07:00:01Z","content":"Tool is running as a background task with task id: sess-stamp-1/task-2"}
        """
        try transcript.write(
            to: logsDir.appendingPathComponent("transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let first = loadRunningBackgroundTasksIfChanged(
            sessionId: sessionId,
            previousStamp: nil,
            brainDirectoryURL: tempBrain
        )
        #expect(first?.tasks.count == 1)

        let unchanged = loadRunningBackgroundTasksIfChanged(
            sessionId: sessionId,
            previousStamp: first?.stamp,
            brainDirectoryURL: tempBrain
        )
        #expect(unchanged == nil)
    }
}
