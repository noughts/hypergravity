import Foundation
import Testing
@testable import HypergravityKit

/// agy 1.5.27 が `agy acp` で実際に送ってきた通知をもとにしたテスト。
struct AgyToolsTests {
    private func toolCall(fromUpdate json: String) -> ToolCallState? {
        let message = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":\(json)}}
        """
        guard case .sessionUpdate(_, let update) = parseACPMessage(from: Data(message.utf8)) else { return nil }
        switch update {
        case .toolCall(let state), .toolCallUpdate(let state): return state
        default: return nil
        }
    }

    private func toolCallItem(_ id: String, name: String, rawInput: JSONValue? = nil) -> TimelineItem {
        .toolCall(ToolCallState(
            toolCallId: id,
            name: name,
            title: "Run \(name)",
            kind: "other",
            status: .completed,
            rawInput: rawInput,
            outputText: nil
        ))
    }

    private func stepsInput(_ steps: [(String, String)]) -> JSONValue {
        .object(["steps": .array(steps.map { title, status in
            .object(["title": .string(title), "status": .string(status)])
        })])
    }

    @Test func updateStepsChecklistSurvivesStatusOnlyUpdate() throws {
        let call = try #require(toolCall(fromUpdate: """
        {"sessionUpdate":"tool_call","toolCallId":"call_1","name":"update_steps","status":"in_progress","kind":"other","title":"Run update_steps","rawInput":{"steps":[{"status":"done","title":"Commit and push branch changes"},{"status":"in_progress","title":"Create pull request on GitHub"},{"status":"pending","title":"Merge pull request into main"},{"status":"skipped","title":"Notify reviewers"},{"status":"failed","title":"Deploy preview"}]}}
        """))
        let finish = try #require(toolCall(fromUpdate: """
        {"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"completed"}
        """))

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(.toolCall(call), to: state)
        state = applySessionUpdate(.toolCallUpdate(finish), to: state)

        guard case .toolCall(let merged, _) = state.timeline.first else {
            Issue.record("Expected a tool call")
            return
        }
        let steps = try #require(agySteps(of: merged))
        #expect(steps == [
            ChecklistStep(title: "Commit and push branch changes", status: .done),
            ChecklistStep(title: "Create pull request on GitHub", status: .inProgress),
            ChecklistStep(title: "Merge pull request into main", status: .pending),
            ChecklistStep(title: "Notify reviewers", status: .skipped),
            ChecklistStep(title: "Deploy preview", status: .failed)
        ])
        #expect(currentChecklistStep(in: steps)?.title == "Create pull request on GitHub")
    }

    @Test func currentStepFallsBackToNextPendingThenNil() {
        #expect(currentChecklistStep(in: [
            ChecklistStep(title: "A", status: .done),
            ChecklistStep(title: "B", status: .pending)
        ])?.title == "B")
        #expect(currentChecklistStep(in: [
            ChecklistStep(title: "A", status: .done),
            ChecklistStep(title: "B", status: .skipped)
        ]) == nil)
    }

    @Test func otherToolsAreNotReadAsAgyTools() throws {
        let call = try #require(toolCall(fromUpdate: """
        {"sessionUpdate":"tool_call","toolCallId":"call_2","name":"run_command","status":"completed","kind":"execute","title":"ls","rawInput":{"CommandLine":"ls","steps":[]}}
        """))
        #expect(agySteps(of: call) == nil)
        #expect(agyTaskAction(of: call) == nil)
        #expect(call.inputText == "ls")
    }

    @Test func manageTaskActionsUseShortTaskId() throws {
        let status = try #require(toolCall(fromUpdate: """
        {"sessionUpdate":"tool_call","toolCallId":"call_3","name":"manage_task","status":"completed","kind":"other","title":"Run manage_task","rawInput":{"Action":"status","TaskId":"43137c6f-ae4b-4536-b760-50e8532445c1/task-4"}}
        """))
        #expect(agyTaskAction(of: status) == .status(taskId: "task-4"))

        func action(_ input: [String: JSONValue]) -> AgyTaskAction? {
            guard case .toolCall(let state, _) = toolCallItem("t", name: "manage_task", rawInput: .object(input)) else {
                return nil
            }
            return agyTaskAction(of: state)
        }
        #expect(action(["Action": .string("kill"), "TaskId": .string("s/task-11")]) == .kill(taskId: "task-11"))
        #expect(action(["Action": .string("list")]) == .list)
        #expect(action(["Action": .string("send_input"), "TaskId": .string("s/task-2"), "Input": .string("y\n")])
            == .sendInput(taskId: "task-2", input: "y\n"))
        #expect(action(["Action": .string("unknown")]) == nil)
    }

    @Test func checklistItemsAreExcludedFromTimelineEntries() {
        let items: [TimelineItem] = [
            toolCallItem("a", name: "run_command"),
            toolCallItem("s", name: "update_steps", rawInput: stepsInput([("A", "in_progress")])),
            .plan(id: "p", entries: [PlanEntry(id: "1", content: "A", status: "in_progress")]),
            toolCallItem("b", name: "read_file"),
            toolCallItem("c", name: "manage_task")
        ]

        let grouped = groupTimelineItems(items, groupToolCalls: true)
        #expect(grouped.map(\.id) == ["tool-group-a"])
        if case .toolCallGroup(_, let calls) = grouped.first {
            #expect(calls.map(\.toolCallId) == ["a", "b", "c"])
        }

        let ungrouped = groupTimelineItems(items, groupToolCalls: false)
        #expect(ungrouped.map(\.id) == ["tool-a", "tool-b", "tool-c"])
    }

    @Test func manageTaskCallsAreSummarizedAsBackgroundTasks() {
        let calls = [
            toolCallItem("k", name: "manage_task", rawInput: .object(["Action": .string("kill"), "TaskId": .string("s/task-1")])),
            toolCallItem("o", name: "mystery_tool")
        ].compactMap { item -> ToolCallState? in
            if case .toolCall(let state, _) = item { return state }
            return nil
        }
        #expect(summarizeToolCallGroup(calls).map(\.text) == ["Managed 1 background tasks", "1 tools"])
    }

    @Test func pinnedChecklistFollowsTheCurrentRequest() {
        let unfinished = toolCallItem("s1", name: "update_steps", rawInput: stepsInput([("A", "done"), ("B", "in_progress")]))
        let finished = toolCallItem("s2", name: "update_steps", rawInput: stepsInput([("A", "done"), ("B", "done")]))
        let user = TimelineItem.userMessage(id: "u", text: "next")

        #expect(pinnedChecklist(in: [user, unfinished], isRunning: false)?.count == 2)
        #expect(pinnedChecklist(in: [user, unfinished, finished], isRunning: true)?.allSatisfy { $0.status == .done } == true)
        #expect(pinnedChecklist(in: [user, unfinished, finished], isRunning: false) == nil)
        #expect(pinnedChecklist(in: [unfinished, user], isRunning: true) == nil)

        let plan = TimelineItem.plan(id: "p", entries: [
            PlanEntry(id: "1", content: "A", status: "completed"),
            PlanEntry(id: "2", content: "B", status: "in_progress")
        ])
        #expect(pinnedChecklist(in: [user, unfinished, plan], isRunning: false) == [
            ChecklistStep(title: "A", status: .done),
            ChecklistStep(title: "B", status: .inProgress)
        ])
    }
}
