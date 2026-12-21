import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct AskQuestionTests {
    @Test func askQuestionEntriesParsesSingleAndMultiLineAnswers() {
        let toolCall = ToolCallState(
            toolCallId: "call-1",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .completed,
            rawInput: .object([
                "questions": .array([
                    .object([
                        "question": .string("削除範囲はどれにしますか？"),
                        "options": .array([.string("Option A"), .string("Option B")]),
                        "is_multi_select": .bool(false)
                    ]),
                    .object([
                        "question": .string("通知対象はどれにしますか？"),
                        "options": .array([.string("Fatal"), .string("Regressed")]),
                        "is_multi_select": .bool(true)
                    ])
                ])
            ]),
            outputText: """
            Created At: 2026-12-21T14:46:41+09:00
            Completed At: 2026-12-21T14:47:57+09:00
            Duration: 1m16s
            A1: 1行目の回答
            2行目の補足
            A2: Fatal, Regressed
            """
        )

        let entries = askQuestionEntries(for: toolCall)
        #expect(entries == [
            AskQuestionEntry(index: 1, question: "削除範囲はどれにしますか？", answer: "1行目の回答\n2行目の補足"),
            AskQuestionEntry(index: 2, question: "通知対象はどれにしますか？", answer: "Fatal, Regressed")
        ])
    }

    @Test func formatElicitationResponseAsAskQuestionOutputHandlesSelectOtherAndMultiSelect() {
        let request = ACPElicitationRequest(
            requestID: .int(1),
            sessionId: "s-1",
            message: "Please answer",
            fields: [
                ElicitationField(
                    name: "q1",
                    title: "Question 1",
                    description: nil,
                    isRequired: false,
                    kind: .singleSelect([
                        ElicitationOption(value: "a", title: "(Recommended) Option A"),
                        ElicitationOption(value: "b", title: "Option B")
                    ]),
                    defaultValue: nil
                ),
                ElicitationField(
                    name: "q1_other",
                    title: "Other",
                    description: nil,
                    isRequired: false,
                    kind: .text,
                    defaultValue: nil
                ),
                ElicitationField(
                    name: "q2",
                    title: "Question 2",
                    description: nil,
                    isRequired: false,
                    kind: .singleSelect([
                        ElicitationOption(value: "x", title: "Option X")
                    ]),
                    defaultValue: nil
                ),
                ElicitationField(
                    name: "q2_other",
                    title: "Other",
                    description: nil,
                    isRequired: false,
                    kind: .text,
                    defaultValue: nil
                ),
                ElicitationField(
                    name: "q3",
                    title: "Question 3",
                    description: nil,
                    isRequired: false,
                    kind: .multiSelect([
                        ElicitationOption(value: "m1", title: "Alpha"),
                        ElicitationOption(value: "m2", title: "Beta")
                    ]),
                    defaultValue: nil
                )
            ]
        )

        let accepted = formatElicitationResponseAsAskQuestionOutput(
            request: request,
            response: .accept([
                "q1": .string("a"),
                "q2_other": .string("カスタム回答"),
                "q3": .array([.string("m1"), .string("m2")])
            ])
        )
        #expect(accepted == "A1: (Recommended) Option A\nA2: カスタム回答\nA3: Alpha, Beta")

        #expect(formatElicitationResponseAsAskQuestionOutput(request: request, response: .decline) == nil)
        #expect(formatElicitationResponseAsAskQuestionOutput(request: request, response: .cancel) == nil)
    }

    @Test func recordAskQuestionAnswerPersistsAcrossSubsequentToolCallUpdateWithoutOutput() {
        let rawInput: JSONValue = .object([
            "questions": .array([
                .object(["question": .string("どちらにしますか？")])
            ])
        ])
        let initialCall = ToolCallState(
            toolCallId: "call-ask",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .inProgress,
            rawInput: rawInput,
            outputText: nil
        )
        var state = SessionState(
            sessionId: "s-1",
            cwd: "/tmp",
            timeline: [.toolCall(initialCall, timestamp: nil)]
        )

        state = recordAskQuestionAnswer("A1: 案1で進める", in: state)

        let completedUpdate = ToolCallState(
            toolCallId: "call-ask",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .completed,
            rawInput: rawInput,
            outputText: nil
        )
        state = applySessionUpdate(.toolCallUpdate(completedUpdate), to: state, receivedAt: Date())

        guard case .toolCall(let finalCall, _) = state.timeline.first else {
            Issue.record("Expected toolCall in timeline")
            return
        }
        #expect(finalCall.status == .completed)
        #expect(finalCall.outputText == "A1: 案1で進める")
    }

    @Test func parseAskQuestionTranscriptRecordsHandlesStringEncodedArgsAndParallelToolCalls() {
        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"update_steps","args":{}},{"name":"ask_question","args":{"questions":"[{\\"question\\":\\"最初の質問は？\\",\\"options\\":[\\"A\\",\\"B\\"],\\"is_multi_select\\":false}]"}}]}
        {"step_index":2,"type":"GENERIC","status":"DONE","content":"Created At: 2026-12-21T10:00:00+09:00\\nCompleted At: 2026-12-21T10:00:01+09:00\\nOK"}
        {"step_index":3,"type":"SYSTEM_MESSAGE","status":"DONE","content":"background notice"}
        {"step_index":4,"type":"GENERIC","status":"DONE","content":"Created At: 2026-12-21T10:00:01+09:00\\nCompleted At: 2026-12-21T10:01:00+09:00\\nDuration: 59s\\nA1: 自由入力の回答です"}
        {"step_index":5,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"2つ目の質問は？","options":["X","Y"],"is_multi_select":false}]}}]}
        {"step_index":6,"type":"USER_INPUT","status":"DONE","content":"割り込み入力"}
        {"step_index":7,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"2つ目の質問は？","options":["X","Y"],"is_multi_select":false}]}}]}
        {"step_index":8,"type":"GENERIC","status":"DONE","content":"Created At: 2026-12-21T10:02:00+09:00\\nCompleted At: 2026-12-21T10:02:10+09:00\\nA1: X"}
        """

        let records = parseAskQuestionTranscriptRecords(from: transcript)
        #expect(records == [
            AskQuestionTranscriptRecord(questions: ["最初の質問は？"], outputText: "A1: 自由入力の回答です"),
            AskQuestionTranscriptRecord(questions: ["2つ目の質問は？"], outputText: "A1: X")
        ])
    }

    @Test func applyingAskQuestionTranscriptRecordsHydratesOnlyMissingOutputs() {
        let q1 = ToolCallState(
            toolCallId: "t-1",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .completed,
            rawInput: .object(["questions": .array([.object(["question": .string("Q1?")])])]),
            outputText: nil
        )
        let q2 = ToolCallState(
            toolCallId: "t-2",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .completed,
            rawInput: .object(["questions": .array([.object(["question": .string("Q2?")])])]),
            outputText: "A1: 既存の回答"
        )
        let state = SessionState(
            sessionId: "s-1",
            cwd: "/tmp",
            timeline: [
                .toolCall(q1, timestamp: nil),
                .toolCall(q2, timestamp: nil)
            ]
        )

        #expect(sessionNeedsAskQuestionTranscriptAnswers(state) == true)

        let hydrated = applyingAskQuestionTranscriptRecords([
            AskQuestionTranscriptRecord(questions: ["Q1?"], outputText: "A1: トランスクリプトの回答"),
            AskQuestionTranscriptRecord(questions: ["Q2?"], outputText: "A1: 上書きされない")
        ], to: state)

        #expect(sessionNeedsAskQuestionTranscriptAnswers(hydrated) == false)
        if case .toolCall(let updated1, _) = hydrated.timeline[0],
           case .toolCall(let updated2, _) = hydrated.timeline[1] {
            #expect(updated1.outputText == "A1: トランスクリプトの回答")
            #expect(updated2.outputText == "A1: 既存の回答")
        } else {
            Issue.record("Expected two tool calls")
        }
    }

    @Test func groupTimelineItemsKeepsAskQuestionOutsideToolCallGroups() {
        let readCall = ToolCallState(
            toolCallId: "t-read",
            name: "read_file",
            title: "read_file",
            kind: "read",
            status: .completed,
            outputText: nil
        )
        let askCall = ToolCallState(
            toolCallId: "t-ask",
            name: "ask_question",
            title: "Run ask_question",
            kind: "other",
            status: .completed,
            outputText: "A1: Yes"
        )
        let runCall = ToolCallState(
            toolCallId: "t-run",
            name: "run_command",
            title: "run_command",
            kind: "execute",
            status: .completed,
            outputText: nil
        )

        let entries = groupTimelineItems([
            .toolCall(readCall, timestamp: nil),
            .toolCall(askCall, timestamp: nil),
            .toolCall(runCall, timestamp: nil)
        ])

        #expect(entries.count == 3)
        if case .toolCallGroup(_, let firstGroup) = entries[0] {
            #expect(firstGroup.map(\.toolCallId) == ["t-read"])
        } else {
            Issue.record("Expected first entry to be toolCallGroup")
        }
        if case .item(.toolCall(let standalone, _)) = entries[1] {
            #expect(standalone.toolCallId == "t-ask")
        } else {
            Issue.record("Expected second entry to be standalone ask_question item")
        }
        if case .toolCallGroup(_, let thirdGroup) = entries[2] {
            #expect(thirdGroup.map(\.toolCallId) == ["t-run"])
        } else {
            Issue.record("Expected third entry to be toolCallGroup")
        }
    }
}
