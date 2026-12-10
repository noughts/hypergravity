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

    @Test func invokeSubagentParsesAgyPayloadAndDetailLabel() throws {
        let call = try #require(toolCall(fromUpdate: """
        {"sessionUpdate":"tool_call","toolCallId":"call_sub_1","name":"invoke_subagent","status":"completed","kind":"other","title":"Run invoke_subagent","rawInput":{"TypeName":"research","Role":"Package Researcher","Prompt":"Check Package.swift","Model":"inherit","Workspace":"branch"}}
        """))
        let invocation = try #require(agySubagentInvocation(of: call))
        #expect(invocation.id == "call_sub_1")
        #expect(invocation.displayName == "Package Researcher")
        #expect(invocation.detailLabel == "research · branch")
        #expect(invocation.prompt == "Check Package.swift")
        #expect(invocation.status == .completed)

        let typeOnly = ToolCallState(
            toolCallId: "call_sub_2",
            name: "invoke_subagent",
            title: "Run invoke_subagent",
            kind: "other",
            status: .completed,
            rawInput: .object([
                "TypeName": .string("self"),
                "Model": .string("flash"),
                "Workspace": .string("inherit")
            ]),
            outputText: nil
        )
        let fallback = try #require(agySubagentInvocation(of: typeOnly))
        #expect(fallback.displayName == "self")
        #expect(fallback.detailLabel == "self · flash")

        let other = ToolCallState(
            toolCallId: "call_other",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            rawInput: .object(["TypeName": .string("research"), "Role": .string("Ignored")]),
            outputText: nil
        )
        #expect(agySubagentInvocation(of: other) == nil)
    }

    @Test func manageSubagentsParsesActions() {
        func action(_ input: [String: JSONValue]) -> AgySubagentManagementAction? {
            guard case .toolCall(let state, _) = toolCallItem("m", name: "manage_subagents", rawInput: .object(input)) else {
                return nil
            }
            return agySubagentManagementAction(of: state)
        }
        #expect(action(["Action": .string("list")]) == .list)
        #expect(action(["Action": .string("kill"), "ConversationIds": .array([.string("c1"), .string("c2")])]) == .kill(count: 2))
        #expect(action(["Action": .string("kill_all")]) == .killAll)
        #expect(action(["Action": .string("unknown")]) == nil)
    }

    @Test func activeTurnSubagentsTracksCurrentTurnWhileRunning() {
        func invokeItem(_ id: String, role: String, status: ToolCallStatus = .completed) -> TimelineItem {
            .toolCall(ToolCallState(
                toolCallId: id,
                name: "invoke_subagent",
                title: "Run invoke_subagent",
                kind: "other",
                status: status,
                rawInput: .object([
                    "TypeName": .string("research"),
                    "Role": .string(role),
                    "Prompt": .string("Task for \(role)")
                ]),
                outputText: nil
            ))
        }

        let priorSubagent = invokeItem("old", role: "Old Researcher")
        let user = TimelineItem.userMessage(id: "u1", text: "Go")
        let first = invokeItem("s1", role: "Codebase Researcher")
        let failed = invokeItem("s-fail", role: "Failed Worker", status: .failed)
        let killAll = toolCallItem("k-all", name: "manage_subagents", rawInput: .object(["Action": .string("kill_all")]))
        let second = invokeItem("s2", role: "Test Runner")

        // ターン完了後は空になる
        #expect(activeTurnSubagents(in: [user, first], isRunning: false).isEmpty)

        // 前のターンの起動や失敗した起動は含めない
        let duringTurn = activeTurnSubagents(in: [priorSubagent, user, first, failed], isRunning: true)
        #expect(duringTurn.map(\.id) == ["s1"])

        // kill_all 完了より前の起動はクリアされ、その後の起動だけ残る
        let afterKillAll = activeTurnSubagents(in: [user, first, killAll, second], isRunning: true)
        #expect(afterKillAll.map(\.id) == ["s2"])
    }

    @Test func subagentToolsUseSubagentSummaryCategory() {
        let invoke = ToolCallState(
            toolCallId: "s1",
            name: "invoke_subagent",
            title: "Run invoke_subagent",
            kind: "other",
            status: .completed,
            rawInput: .object(["TypeName": .string("research"), "Role": .string("Codebase Researcher")]),
            outputText: nil
        )
        let manage = ToolCallState(
            toolCallId: "s2",
            name: "manage_subagents",
            title: "Run manage_subagents",
            kind: "other",
            status: .completed,
            rawInput: .object(["Action": .string("list")]),
            outputText: nil
        )
        let define = ToolCallState(
            toolCallId: "s3",
            name: "define_subagent",
            title: "Run define_subagent",
            kind: "other",
            status: .completed,
            rawInput: .object(["Name": .string("custom")]),
            outputText: nil
        )

        #expect(toolCallSummaryCategory(for: invoke) == .subagent)
        #expect(toolCallSummaryCategory(for: manage) == .subagent)
        #expect(toolCallSummaryCategory(for: define) == .subagent)

        let segments = summarizeToolCallGroup([invoke])
        #expect(segments.map(\.category) == [.subagent])
    }
}
