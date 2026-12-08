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

    @Test func recentWorkspaceDirectoriesNormalizesWorktreesToMainRepository() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/.short-shift/worktrees/wanderland/amber-brook-0001", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/wanderland", title: "B", updatedAt: nil)
        ]
        let roots = [
            "/Users/me/.short-shift/worktrees/wanderland/amber-brook-0001": "/Users/me/wanderland"
        ]

        #expect(
            recentWorkspaceDirectories(
                from: sessions,
                selectedPath: "/Users/me/wanderland",
                resolvedRoots: roots
            ) == ["/Users/me/wanderland"]
        )
    }

    @Test func worktreePureHelpersFormatNamesPathsAndManagedCheck() {
        let name = makeWorktreeName(seed: 0x0012_3456)
        #expect(name == "gold-grove-1234")
        #expect(makeWorktreeBranchName(worktreeName: name) == "short-shift/gold-grove-1234")
        #expect(sanitizeWorktreeSlug("My Cool Repo!") == "My-Cool-Repo")
        #expect(sanitizeWorktreeSlug("   ") == "repo")

        let path = makeWorktreeDirectoryPath(
            baseDirectory: "/Users/me/.short-shift/worktrees",
            repositoryRoot: "/Users/me/Short Shift",
            worktreeName: name
        )
        #expect(path == "/Users/me/.short-shift/worktrees/Short-Shift/gold-grove-1234")
        #expect(isManagedWorktreePath(path, baseDirectory: "/Users/me/.short-shift/worktrees") == true)
        #expect(isManagedWorktreePath("/Users/me/.short-shift/worktrees-other/foo", baseDirectory: "/Users/me/.short-shift/worktrees") == false)
        #expect(isManagedWorktreePath("/Users/me/Short Shift", baseDirectory: "/Users/me/.short-shift/worktrees") == false)
    }

    @Test func parseGitWorkspaceInspectionDistinguishesMainCheckoutAndLinkedWorktree() {
        let mainCheckout = parseGitWorkspaceInspection(
            toplevel: "/Users/me/repo",
            gitDir: "/Users/me/repo/.git",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "main\n"
        )
        #expect(mainCheckout.isGitRepository == true)
        #expect(mainCheckout.isLinkedWorktree == false)
        #expect(mainCheckout.mainRepositoryRoot == "/Users/me/repo")
        #expect(mainCheckout.currentBranch == "main")

        let linked = parseGitWorkspaceInspection(
            toplevel: "/Users/me/.short-shift/worktrees/repo/swift-falcon-abcd",
            gitDir: "/Users/me/repo/.git/worktrees/swift-falcon-abcd",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "short-shift/swift-falcon-abcd"
        )
        #expect(linked.isGitRepository == true)
        #expect(linked.isLinkedWorktree == true)
        #expect(linked.mainRepositoryRoot == "/Users/me/repo")
        #expect(linked.currentBranch == "short-shift/swift-falcon-abcd")

        let detached = parseGitWorkspaceInspection(
            toplevel: "/Users/me/repo",
            gitDir: "/Users/me/repo/.git",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "HEAD"
        )
        #expect(detached.currentBranch == nil)
    }

    @Test func gitWorktreeEndToEndCreateInspectAndSafeCleanup() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("short-shift-worktree-test-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let nonGitDir = tempRoot.appendingPathComponent("plain-dir", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        func runGit(_ args: [String], in dir: URL) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = args
            proc.currentDirectoryURL = dir
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            #expect(proc.terminationStatus == 0)
        }

        // Non-git directory inspection and error
        let nonGitInfo = await inspectGitWorkspace(at: nonGitDir.path)
        #expect(nonGitInfo == .notGit)
        await #expect(throws: GitWorktreeError.notAGitRepository(nonGitDir.path)) {
            _ = try await createGitWorktree(for: nonGitDir.path, baseDirectory: worktreesBase.path)
        }

        // Initialize repo with one commit
        try runGit(["init"], in: repoDir)
        try runGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runGit(["config", "user.name", "Test User"], in: repoDir)
        try Data("hello\n".utf8).write(to: repoDir.appendingPathComponent("README.md"))
        try runGit(["add", "README.md"], in: repoDir)
        try runGit(["commit", "-m", "Initial commit"], in: repoDir)

        let mainInfo = await inspectGitWorkspace(at: repoDir.path)
        #expect(mainInfo.isGitRepository == true)
        #expect(mainInfo.isLinkedWorktree == false)

        // Create worktree
        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        #expect(FileManager.default.fileExists(atPath: worktree.worktreePath))
        #expect(worktree.branchName.hasPrefix("short-shift/"))

        let wtInfo = await inspectGitWorkspace(at: worktree.worktreePath)
        #expect(wtInfo.isGitRepository == true)
        #expect(wtInfo.isLinkedWorktree == true)
        #expect(wtInfo.currentBranch == worktree.branchName)
        #expect(wtInfo.mainRepositoryRoot == worktree.repositoryRoot)

        // Dirty worktree must NOT be removed
        let dirtyFile = URL(fileURLWithPath: worktree.worktreePath).appendingPathComponent("dirty.txt")
        try Data("unsaved".utf8).write(to: dirtyFile)
        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)
        #expect(FileManager.default.fileExists(atPath: worktree.worktreePath))

        // Clean worktree IS removed
        try FileManager.default.removeItem(at: dirtyFile)
        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)
        #expect(!FileManager.default.fileExists(atPath: worktree.worktreePath))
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

    @Test func parseToolCallExtractsLocationsAndPreservesOnUpdate() {
        let createJSON = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "tool_call",
              "toolCallId": "call-1",
              "name": "edit_file",
              "title": "Edit store",
              "kind": "edit",
              "status": "in_progress",
              "locations": [
                {"path": "/repo/ShortShift/ShortShiftStore.swift", "line": 12}
              ]
            }
          }
        }
        """
        guard case .sessionUpdate(_, let createUpdate) = parseACPMessage(from: Data(createJSON.utf8)) else {
            Issue.record("Expected sessionUpdate")
            return
        }

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(createUpdate, to: state)
        if case .toolCall(let created) = state.timeline.first {
            #expect(created.locations == ["/repo/ShortShift/ShortShiftStore.swift"])
        } else {
            Issue.record("Expected toolCall item")
        }

        let updateJSON = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "tool_call_update",
              "toolCallId": "call-1",
              "status": "completed"
            }
          }
        }
        """
        guard case .sessionUpdate(_, let completedUpdate) = parseACPMessage(from: Data(updateJSON.utf8)) else {
            Issue.record("Expected sessionUpdate")
            return
        }

        state = applySessionUpdate(completedUpdate, to: state)
        if case .toolCall(let merged) = state.timeline.first {
            #expect(merged.status == .completed)
            #expect(merged.locations == ["/repo/ShortShift/ShortShiftStore.swift"])
        } else {
            Issue.record("Expected merged toolCall item")
        }
    }

    @Test func groupTimelineItemsGroupsConsecutiveToolCallsWhenEnabled() {
        let tool1 = ToolCallState(toolCallId: "t1", name: "read", title: "Read A", kind: "read", status: .completed, inputText: nil, outputText: nil)
        let tool2 = ToolCallState(toolCallId: "t2", name: "exec", title: "Run test", kind: "execute", status: .completed, inputText: nil, outputText: nil)
        let tool3 = ToolCallState(toolCallId: "t3", name: "edit", title: "Edit B", kind: "edit", status: .inProgress, inputText: nil, outputText: nil)

        let items: [TimelineItem] = [
            .userMessage(id: "u1", text: "Hi"),
            .toolCall(tool1),
            .toolCall(tool2),
            .agentMessage(id: "a1", text: "Middle"),
            .toolCall(tool3)
        ]

        let grouped = groupTimelineItems(items, groupToolCalls: true)
        #expect(grouped == [
            .item(.userMessage(id: "u1", text: "Hi")),
            .toolCallGroup(id: "tool-group-t1", toolCalls: [tool1, tool2]),
            .item(.agentMessage(id: "a1", text: "Middle")),
            .toolCallGroup(id: "tool-group-t3", toolCalls: [tool3])
        ])

        let ungrouped = groupTimelineItems(items, groupToolCalls: false)
        #expect(ungrouped == items.map { .item($0) })
    }

    @Test func summarizeToolCallGroupAggregatesByKindAndPrioritizesActive() {
        let calls = [
            ToolCallState(
                toolCallId: "t1",
                name: "read_file",
                title: "Read 1",
                kind: "read",
                status: .completed,
                locations: ["/repo/A.swift"],
                inputText: nil,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t2",
                name: "search",
                title: "Search",
                kind: "search",
                status: .completed,
                locations: ["/repo/B.swift"],
                inputText: nil,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t3",
                name: "edit_file",
                title: "Edit store",
                kind: "edit",
                status: .inProgress,
                locations: ["/repo/ShortShiftStore.swift"],
                inputText: nil,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t4",
                name: "mcp_a",
                title: "MCP A",
                kind: "other",
                status: .completed,
                inputText: nil,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t5",
                name: "mcp_b",
                title: "MCP B",
                kind: "_custom",
                status: .completed,
                inputText: nil,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t6",
                name: "run_command",
                title: "xcodebuild",
                kind: "execute",
                status: .completed,
                inputText: nil,
                outputText: nil
            )
        ]

        let segments = summarizeToolCallGroup(calls)
        #expect(segments.map(\.text) == [
            "Editing ShortShiftStore.swift",
            "Explored 2 files",
            "2 tools",
            "Ran 1 command"
        ])
        #expect(segments[0].isActive == true)
        #expect(segments[1].isActive == false)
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
