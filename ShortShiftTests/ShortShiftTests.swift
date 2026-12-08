import Foundation
import Testing
@testable import ShortShift

struct ShortShiftTests {
    @Test func parseResponseWithIntID() throws {
        let json = """
        {"jsonrpc":"2.0","id":1,"result":{"sessionId":"abc-123"}}
        """
        let message = parseACPMessage(from: Data(json.utf8))
        guard case .response(let id, let result, let error) = message else {
            Issue.record("Expected response message")
            return
        }
        #expect(id == .int(1))
        #expect(error == nil)
        #expect(result?.objectValue?["sessionId"]?.stringValue == "abc-123")
    }

    @Test func parsePermissionRequestWithStringID() throws {
        let json = """
        {
          "jsonrpc": "2.0",
          "id": "1",
          "method": "session/request_permission",
          "params": {
            "sessionId": "s-1",
            "toolCall": {
              "toolCallId": "call_42",
              "name": "run_command",
              "title": "echo hi",
              "args": {"CommandLine": "echo hi"}
            },
            "options": [
              {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
              {"optionId": "deny", "name": "Deny", "kind": "reject_once"}
            ]
          }
        }
        """
        let message = parseACPMessage(from: Data(json.utf8))
        guard case .permissionRequest(let req) = message else {
            Issue.record("Expected permissionRequest")
            return
        }
        #expect(req.requestID == .string("1"))
        #expect(req.sessionId == "s-1")
        #expect(req.toolCallId == "call_42")
        #expect(req.toolName == "run_command")
        #expect(req.argsText == "echo hi")
        #expect(req.options.count == 2)
        #expect(req.options[0].isAllow == true)
        #expect(req.options[1].isAllow == false)
    }

    @Test func applyStreamedChunksAndToolCallUpdates() {
        var state = SessionState(sessionId: "s-1", cwd: "/tmp")

        state = applySessionUpdate(.agentThoughtChunk("Step 1"), to: state)
        state = applySessionUpdate(.agentThoughtChunk(" -> Step 2"), to: state)
        state = applySessionUpdate(.agentMessageChunk("Hello "), to: state)
        state = applySessionUpdate(.agentMessageChunk("world!"), to: state)

        #expect(state.timeline.count == 2)
        if case .agentThought(_, let text) = state.timeline[0] {
            #expect(text == "Step 1 -> Step 2")
        } else {
            Issue.record("Expected merged agentThought")
        }
        if case .agentMessage(_, let text) = state.timeline[1] {
            #expect(text == "Hello world!")
        } else {
            Issue.record("Expected merged agentMessage")
        }

        let initialTool = ToolCallState(
            toolCallId: "t-1",
            name: "run_command",
            title: "ls",
            kind: "execute",
            status: .inProgress,
            inputText: "ls -la",
            outputText: nil
        )
        state = applySessionUpdate(.toolCall(initialTool), to: state)
        #expect(state.timeline.count == 3)

        let updatedTool = ToolCallState(
            toolCallId: "t-1",
            name: "run_command",
            title: "ls",
            kind: "execute",
            status: .completed,
            inputText: nil,
            outputText: "file.txt"
        )
        state = applySessionUpdate(.toolCallUpdate(updatedTool), to: state)
        #expect(state.timeline.count == 3)

        if case .toolCall(let merged) = state.timeline[2] {
            #expect(merged.status == .completed)
            #expect(merged.inputText == "ls -la")
            #expect(merged.outputText == "file.txt")
        } else {
            Issue.record("Expected merged toolCall")
        }
    }

    @Test func resolveAgyExecutablePathPrecedence() {
        let customPath = resolveAgyExecutablePath(
            environment: ["AGY_PATH": "/custom/agy", "PATH": "/usr/bin"],
            homeDirectory: "/Users/test",
            isExecutable: { $0 == "/custom/agy" || $0 == "/Users/test/.local/bin/agy" }
        )
        #expect(customPath == "/custom/agy")

        let homeLocalPath = resolveAgyExecutablePath(
            environment: ["PATH": "/usr/bin"],
            homeDirectory: "/Users/test",
            isExecutable: { $0 == "/Users/test/.local/bin/agy" }
        )
        #expect(homeLocalPath == "/Users/test/.local/bin/agy")

        let missing = resolveAgyExecutablePath(
            environment: ["PATH": "/usr/bin"],
            homeDirectory: "/Users/test",
            isExecutable: { _ in false }
        )
        #expect(missing == nil)
    }

    @Test func filterSlashCommandsByPrefix() {
        let commands = [
            ACPSlashCommand(name: "plan", description: "Plan carefully"),
            ACPSlashCommand(name: "compact", description: "Compact context"),
            ACPSlashCommand(name: "goal", description: "Run until finished")
        ]

        #expect(filterSlashCommands(commands, for: "hello").isEmpty)
        #expect(filterSlashCommands(commands, for: "/").count == 3)
        #expect(filterSlashCommands(commands, for: "/pl").map(\.name) == ["plan"])
        #expect(filterSlashCommands(commands, for: "/plan do something").isEmpty)
    }

    @Test func formatTokenUsageCompact() {
        #expect(formatTokenUsage(ACPUsage(used: 9_677, size: 1_048_576)) == "9.7k / 1.0M (1%)")
        #expect(formatTokenUsage(ACPUsage(used: 0, size: 0)) == "")
    }

    @Test func splitMarkdownBlocksSeparatesHeadingsAndCodeFences() {
        let md = """
        ### Result
        Here is output:
        ```swift
        let x = 1
        ```
        Done.
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .heading(level: 3, text: "Result"),
            .prose("Here is output:"),
            .code(language: "swift", content: "let x = 1"),
            .prose("Done.")
        ])
    }

    @Test func recentWorkspaceDirectoriesDeduplicatesAndPreservesOrder() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/wanderland", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/gravity", title: "B", updatedAt: nil),
            ACPSessionSummary(sessionId: "3", cwd: "/Users/me/wanderland", title: "C", updatedAt: nil),
            ACPSessionSummary(sessionId: "4", cwd: "", title: "D", updatedAt: nil)
        ]

        #expect(
            recentWorkspaceDirectories(from: sessions, selectedPath: "/Users/me/gravity")
                == ["/Users/me/wanderland", "/Users/me/gravity"]
        )
        #expect(
            recentWorkspaceDirectories(from: sessions, selectedPath: "/Users/me/new-repo")
                == ["/Users/me/new-repo", "/Users/me/wanderland", "/Users/me/gravity"]
        )
    }

    @Test func applyConfigOverridesReplacesOnlyMatchingOption() {
        let options = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: []),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: [])
        ]
        let updated = applyConfigOverrides(options, overrides: ["mode": "auto"])
        #expect(updated[0].currentValue == "m1")
        #expect(updated[1].currentValue == "auto")
    }

    @Test func acpProcessClientEndToEndRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            return
        }

        let client = ACPProcessClient(executablePath: agyPath)
        try await client.start()

        let initResult = try await client.initialize()
        #expect(!initResult.serverName.isEmpty)

        let created = try await client.newSession(cwd: "/tmp")
        #expect(!created.sessionId.isEmpty)
        #expect(!created.configOptions.isEmpty)

        let collectorTask = Task<String, Never> {
            var collected = ""
            for await event in client.events {
                if case .sessionUpdate(let sid, let update) = event,
                   sid == created.sessionId,
                   case .agentMessageChunk(let chunk) = update {
                    collected += chunk
                }
            }
            return collected
        }

        try await client.sendPrompt(sessionId: created.sessionId, text: "Reply with just the single word: pong")
        await client.stop()
        let collectedText = await collectorTask.value

        #expect(collectedText.lowercased().contains("pong"))

        try await client.deleteConversation(sessionId: created.sessionId)
    }
}
