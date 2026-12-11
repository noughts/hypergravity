import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct ElicitationTests {
    @Test func shouldLoadSessionSkipsAlreadyLoadedOrLoadingSessions() {
        let loaded = [
            "s-loaded": SessionState(sessionId: "s-loaded", cwd: "/tmp", isRunning: true)
        ]
        let loading: Set<String> = ["s-loading"]

        #expect(shouldLoadSession(sessionId: "s-new", loadedSessions: loaded, loadingSessionIds: loading) == true)
        #expect(shouldLoadSession(sessionId: "s-loaded", loadedSessions: loaded, loadingSessionIds: loading) == false)
        #expect(shouldLoadSession(sessionId: "s-loading", loadedSessions: loaded, loadingSessionIds: loading) == false)
    }

    @Test func permissionRequestQueueAppendsDeduplicatesAndRemovesById() {
        let req1 = ACPPermissionRequest(
            requestID: .int(1),
            sessionId: "s-1",
            toolCallId: "t-1",
            toolName: "run_command",
            title: "ls",
            argsText: "ls",
            options: []
        )
        let req2 = ACPPermissionRequest(
            requestID: .int(2),
            sessionId: "s-1",
            toolCallId: "t-2",
            toolName: "run_command",
            title: "pwd",
            argsText: "pwd",
            options: []
        )

        var state = SessionState(sessionId: "s-1", cwd: "/tmp", isRunning: true)
        state = appendPermissionRequest(req1, to: state)
        state = appendPermissionRequest(req1, to: state)
        state = appendPermissionRequest(req2, to: state)
        #expect(state.pendingPermissions.map(\.id) == ["int-1", "int-2"])
        #expect(state.isRunning == true)

        state = removePermissionRequest(id: "int-1", from: state)
        #expect(state.pendingPermissions.map(\.id) == ["int-2"])
    }

    @Test func parseElicitationCreateFormRequestIntoFields() throws {
        let json = """
        {
          "jsonrpc": "2.0",
          "id": "e-1",
          "method": "elicitation/create",
          "params": {
            "sessionId": "s-1",
            "toolCallId": "t-1",
            "mode": "form",
            "message": "Which strategy?",
            "requestedSchema": {
              "type": "object",
              "properties": {
                "strategy": { "type": "string", "enum": ["conservative", "balanced", "aggressive"] },
                "color": { "type": "string", "title": "Color", "oneOf": [
                  { "const": "r", "title": "Red" }, { "const": "g", "title": "Green" }
                ], "default": "g" },
                "tags": { "type": "array", "items": { "anyOf": [
                  { "const": "a", "title": "Alpha" }, { "const": "b", "title": "Beta" }
                ] }, "default": ["b"] },
                "count": { "type": "integer", "default": 3 },
                "ratio": { "type": "number" },
                "confirm": { "type": "boolean", "default": true },
                "note": { "type": "string", "description": "Optional note" },
                "custom": { "type": "_vendor" }
              },
              "required": ["strategy", "count"]
            }
          }
        }
        """
        let message = try #require(parseACPMessage(from: Data(json.utf8)))
        guard case .elicitationRequest(let request) = message else {
            Issue.record("Expected elicitationRequest")
            return
        }
        #expect(request.id == .string("e-1"))
        #expect(request.sessionId == "s-1")
        #expect(request.message == "Which strategy?")
        // 未知の型はスキップし、表示順は名前順
        #expect(request.fields.map(\.name) == ["color", "confirm", "count", "note", "ratio", "strategy", "tags"])

        let byName = Dictionary(uniqueKeysWithValues: request.fields.map { ($0.name, $0) })
        #expect(byName["strategy"]?.kind == .singleSelect([
            ElicitationOption(value: "conservative", title: "conservative"),
            ElicitationOption(value: "balanced", title: "balanced"),
            ElicitationOption(value: "aggressive", title: "aggressive")
        ]))
        #expect(byName["strategy"]?.isRequired == true)
        #expect(byName["color"]?.kind == .singleSelect([
            ElicitationOption(value: "r", title: "Red"),
            ElicitationOption(value: "g", title: "Green")
        ]))
        #expect(byName["color"]?.label == "Color")
        #expect(byName["tags"]?.kind == .multiSelect([
            ElicitationOption(value: "a", title: "Alpha"),
            ElicitationOption(value: "b", title: "Beta")
        ]))
        #expect(byName["count"]?.kind == .number(isInteger: true))
        #expect(byName["ratio"]?.kind == .number(isInteger: false))
        #expect(byName["confirm"]?.kind == .boolean)
        #expect(byName["note"]?.kind == .text)
        #expect(byName["note"]?.description == "Optional note")

        let inputs = initialElicitationInputs(for: request.fields)
        #expect(inputs == [
            "color": .string("g"),
            "tags": .array([.string("b")]),
            "count": .string("3"),
            "confirm": .bool(true)
        ])
    }

    @Test func parseElicitationCreateIgnoresUrlMode() {
        let json = """
        {"jsonrpc":"2.0","id":7,"method":"elicitation/create","params":{"sessionId":"s-1","mode":"url","message":"Sign in","url":"https://example.com","elicitationId":"x"}}
        """
        #expect(parseACPMessage(from: Data(json.utf8)) == .unknown)
    }

    @Test func elicitationContentValidatesRequiredAndNumbersAndOmitsEmptyOptionals() {
        let fields = [
            ElicitationField(name: "strategy", title: nil, description: nil, isRequired: true,
                             kind: .singleSelect([ElicitationOption(value: "a", title: "A")]), defaultValue: nil),
            ElicitationField(name: "count", title: nil, description: nil, isRequired: false,
                             kind: .number(isInteger: true), defaultValue: nil),
            ElicitationField(name: "ratio", title: nil, description: nil, isRequired: false,
                             kind: .number(isInteger: false), defaultValue: nil),
            ElicitationField(name: "tags", title: nil, description: nil, isRequired: false,
                             kind: .multiSelect([ElicitationOption(value: "x", title: "X"), ElicitationOption(value: "y", title: "Y")]),
                             defaultValue: nil),
            ElicitationField(name: "note", title: nil, description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "ok", title: nil, description: nil, isRequired: false, kind: .boolean, defaultValue: nil)
        ]
        let initial = initialElicitationInputs(for: fields)

        // 必須の選択が未入力なら送信できない
        #expect(elicitationContent(fields: fields, inputs: initial) == nil)

        var inputs = initial
        inputs["strategy"] = .string("a")
        #expect(elicitationContent(fields: fields, inputs: inputs) == ["strategy": .string("a"), "ok": .bool(false)])

        inputs["count"] = .string("1.5")
        #expect(elicitationContent(fields: fields, inputs: inputs) == nil)

        inputs["count"] = .string(" 42 ")
        inputs["ratio"] = .string("0.25")
        inputs["tags"] = .array([.string("y"), .string("x")])
        inputs["note"] = .string("hi")
        inputs["ok"] = .bool(true)
        #expect(elicitationContent(fields: fields, inputs: inputs) == [
            "strategy": .string("a"),
            "count": .number(42),
            "ratio": .number(0.25),
            "tags": .array([.string("x"), .string("y")]),
            "note": .string("hi"),
            "ok": .bool(true)
        ])
    }

    @Test func groupElicitationFieldsPairsOtherFieldsWithBaseQuestion() {
        let fields = [
            ElicitationField(name: "q1", title: "Q1", description: nil, isRequired: false, kind: .singleSelect([ElicitationOption(value: "a", title: "A")]), defaultValue: nil),
            ElicitationField(name: "q1_other", title: "Other", description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "q2", title: "Q2", description: nil, isRequired: false, kind: .singleSelect([ElicitationOption(value: "b", title: "B")]), defaultValue: nil),
            ElicitationField(name: "q2_other", title: "Other", description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "q10", title: "Q10", description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "q10_other", title: "Other", description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "orphan_other", title: "Other", description: nil, isRequired: false, kind: .text, defaultValue: nil),
            ElicitationField(name: "note", title: "Note", description: nil, isRequired: false, kind: .text, defaultValue: nil),
        ]

        let pages = groupElicitationFields(fields)
        #expect(pages.map { $0.fields.map(\.name) } == [
            ["q1", "q1_other"],
            ["q2", "q2_other"],
            ["q10", "q10_other"],
            ["orphan_other"],
            ["note"],
        ])
        #expect(groupElicitationFields([]).isEmpty)
    }

    @Test func initialElicitationInputsSelectsRecommendedOptionsByDefault() {
        let fields = [
            ElicitationField(
                name: "q1",
                title: "Q1",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "a", title: "(Recommended) Option A"),
                    ElicitationOption(value: "b", title: "Option B"),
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
                title: "Q2",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "x", title: "(Recommended) X"),
                    ElicitationOption(value: "y", title: "Y"),
                ]),
                defaultValue: .string("y")
            ),
            ElicitationField(
                name: "q3",
                title: "Q3",
                description: nil,
                isRequired: false,
                kind: .multiSelect([
                    ElicitationOption(value: "m1", title: "M1 (recommended)"),
                    ElicitationOption(value: "m2", title: "M2"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q4",
                title: "Q4",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "p", title: "(Recommended) P"),
                    ElicitationOption(value: "q", title: "Q"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q4_other",
                title: "Other",
                description: nil,
                isRequired: false,
                kind: .text,
                defaultValue: .string("custom")
            ),
        ]

        let inputs = initialElicitationInputs(for: fields)
        #expect(inputs == [
            "q1": .string("a"),
            "q2": .string("y"),
            "q3": .array([.string("m1")]),
            "q4_other": .string("custom"),
        ])
        #expect(initialElicitationOtherSelections(for: fields, inputs: inputs) == ["q4"])
    }

    @Test func singleSelectWithOtherPairsFieldsAndSuppressesOtherWhenOptionSelected() {
        let q1 = ElicitationField(
            name: "q1",
            title: "Q1",
            description: nil,
            isRequired: false,
            kind: .singleSelect([
                ElicitationOption(value: "a", title: "(Recommended) A"),
                ElicitationOption(value: "b", title: "B"),
            ]),
            defaultValue: nil
        )
        let q1Other = ElicitationField(
            name: "q1_other",
            title: "Other",
            description: nil,
            isRequired: false,
            kind: .text,
            defaultValue: nil
        )
        let requiredSelect = ElicitationField(
            name: "req",
            title: "Required",
            description: nil,
            isRequired: true,
            kind: .singleSelect([ElicitationOption(value: "r", title: "R")]),
            defaultValue: nil
        )
        let requiredOther = ElicitationField(
            name: "req_other",
            title: "Other",
            description: nil,
            isRequired: false,
            kind: .text,
            defaultValue: nil
        )
        let multi = ElicitationField(
            name: "m",
            title: "Multi",
            description: nil,
            isRequired: false,
            kind: .multiSelect([ElicitationOption(value: "x", title: "X")]),
            defaultValue: nil
        )
        let multiOther = ElicitationField(
            name: "m_other",
            title: "Other",
            description: nil,
            isRequired: false,
            kind: .text,
            defaultValue: nil
        )

        let pages = groupElicitationFields([q1, q1Other, requiredSelect, requiredOther, multi, multiOther])
        #expect(pages[0].items == [
            .singleSelectWithOther(
                select: q1,
                options: [
                    ElicitationOption(value: "a", title: "(Recommended) A"),
                    ElicitationOption(value: "b", title: "B"),
                ],
                other: q1Other
            )
        ])
        #expect(pages[1].items == [.field(requiredSelect), .field(requiredOther)])
        #expect(pages[2].items == [.field(multi), .field(multiOther)])

        // 通常選択肢が選ばれているときは、Other の下書きが残っていても送信しない
        var inputs = initialElicitationInputs(for: [q1, q1Other])
        inputs["q1_other"] = .string("draft")
        #expect(singleSelectChoice(for: "q1", inputs: inputs, otherSelectedFields: []) == .option("a"))
        #expect(elicitationContent(fields: [q1, q1Other], inputs: inputs) == ["q1": .string("a")])

        // Other を選ぶと select が外れ、Other の値だけが送信される
        inputs.removeValue(forKey: "q1")
        #expect(singleSelectChoice(for: "q1", inputs: inputs, otherSelectedFields: ["q1"]) == .other)
        #expect(elicitationContent(fields: [q1, q1Other], inputs: inputs) == ["q1_other": .string("draft")])
    }

    @Test func encodeElicitationResultMatchesACPResponseShape() {
        #expect(encodeElicitationResult(.accept(["a": .string("b")])) == .object([
            "action": .string("accept"),
            "content": .object(["a": .string("b")])
        ]))
        #expect(encodeElicitationResult(.decline) == .object(["action": .string("decline")]))
        #expect(encodeElicitationResult(.cancel) == .object(["action": .string("cancel")]))
    }

    @Test func elicitationQueueAppendsDeduplicatesRemovesAndSurvivesSessionUpdates() {
        let req1 = ACPElicitationRequest(requestID: .int(1), sessionId: "s-1", message: "Q1", fields: [])
        let req2 = ACPElicitationRequest(requestID: .string("2"), sessionId: "s-1", message: "Q2", fields: [])

        var state = SessionState(sessionId: "s-1", cwd: "/tmp", isRunning: true)
        state = appendElicitationRequest(req1, to: state)
        state = appendElicitationRequest(req1, to: state)
        state = appendElicitationRequest(req2, to: state)
        #expect(state.pendingElicitations.map(\.id) == [.int(1), .string("2")])

        state = applySessionUpdate(.agentMessageChunk("hello"), to: state)
        #expect(state.pendingElicitations.map(\.id) == [.int(1), .string("2")])

        state = removeElicitationRequest(id: .int(1), from: state)
        #expect(state.pendingElicitations.map(\.id) == [.string("2")])
    }

    @Test(.timeLimit(.minutes(1)))
    func acpProcessClientAdvertisesElicitationAndSendsResponseOverStdio() async throws {
        // 実際の stdio 越しに、initialize の capability 宣言と elicitation/create への応答を検証する。
        // Agent 役のシェルスクリプトは受け取った行をファイルに書き出す
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hg-elicit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("agent.sh")
        let initLog = dir.appendingPathComponent("init.json")
        let responseLog = dir.appendingPathComponent("response.json")
        try """
        #!/bin/sh
        IFS= read -r line; printf '%s\\n' "$line" > "\(initLog.path)"
        printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentInfo":{"name":"fake","version":"0"}}}'
        printf '%s\\n' '{"jsonrpc":"2.0","id":"q-1","method":"elicitation/create","params":{"sessionId":"s-1","mode":"form","message":"Pick","requestedSchema":{"type":"object","properties":{"choice":{"type":"string","enum":["a","b","c"]}},"required":["choice"]}}}'
        IFS= read -r line; printf '%s\\n' "$line" > "\(responseLog.path)"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let client = ACPProcessClient(executablePath: script.path, arguments: [])
        try await client.start()
        _ = try await client.initialize()

        var received: ACPElicitationRequest?
        for await envelope in client.events {
            if case .elicitationRequest(let request) = envelope.event {
                received = request
                break
            }
        }
        let request = try #require(received)
        #expect(request.fields.map(\.name) == ["choice"])

        var inputs = initialElicitationInputs(for: request.fields)
        inputs["choice"] = .string("b")
        let content = try #require(elicitationContent(fields: request.fields, inputs: inputs))
        try await client.respondToElicitation(requestID: request.requestID, response: .accept(content))

        var waited = 0
        while !FileManager.default.fileExists(atPath: responseLog.path), waited < 500 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        await client.stop()

        let initLine = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: initLog))
        #expect(initLine.objectValue?["params"]?.objectValue?["clientCapabilities"]
            == .object(["elicitation": .object(["form": .object([:])])]))

        let responseLine = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: responseLog))
        #expect(responseLine == .object([
            "jsonrpc": .string("2.0"),
            "id": .string("q-1"),
            "result": .object([
                "action": .string("accept"),
                "content": .object(["choice": .string("b")])
            ])
        ]))
    }
}
