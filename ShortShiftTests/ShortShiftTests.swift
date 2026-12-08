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
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_005)
        let t3 = Date(timeIntervalSince1970: 1_700_000_010)
        let t4 = Date(timeIntervalSince1970: 1_700_000_015)

        state = applySessionUpdate(.agentThoughtChunk("Step 1"), to: state, receivedAt: t1)
        state = applySessionUpdate(.agentThoughtChunk(" -> Step 2"), to: state, receivedAt: t2)
        state = applySessionUpdate(.agentMessageChunk("Hello "), to: state, receivedAt: t2)
        state = applySessionUpdate(.agentMessageChunk("world!"), to: state, receivedAt: t3)

        #expect(state.timeline.count == 2)
        if case .agentThought(_, let text, let timestamp) = state.timeline[0] {
            #expect(text == "Step 1 -> Step 2")
            #expect(timestamp == t1)
        } else {
            Issue.record("Expected merged agentThought")
        }
        if case .agentMessage(_, let text, let timestamp) = state.timeline[1] {
            #expect(text == "Hello world!")
            #expect(timestamp == t2)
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
        state = applySessionUpdate(.toolCall(initialTool), to: state, receivedAt: t3)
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
        state = applySessionUpdate(.toolCallUpdate(updatedTool), to: state, receivedAt: t4)
        #expect(state.timeline.count == 3)

        if case .toolCall(let merged, let timestamp) = state.timeline[2] {
            #expect(merged.status == .completed)
            #expect(merged.inputText == "ls -la")
            #expect(merged.outputText == "file.txt")
            #expect(timestamp == t3)
        } else {
            Issue.record("Expected merged toolCall")
        }
    }

    @Test func applySessionUpdateLeavesTimestampNilDuringReplay() {
        var state = SessionState(sessionId: "s-replay", cwd: "/tmp")
        state = applySessionUpdate(.userMessageChunk("hi"), to: state, receivedAt: nil)
        state = applySessionUpdate(.agentThoughtChunk("thinking"), to: state, receivedAt: nil)
        state = applySessionUpdate(.agentMessageChunk("hello"), to: state, receivedAt: nil)
        state = applySessionUpdate(
            .toolCall(ToolCallState(toolCallId: "t-1", name: "read_file", title: "README", kind: "read", status: .completed, inputText: nil, outputText: nil)),
            to: state,
            receivedAt: nil
        )
        state = applySessionUpdate(
            .plan([PlanEntry(id: "p-1", content: "Step 1", status: "completed")]),
            to: state,
            receivedAt: nil
        )

        #expect(state.timeline.count == 5)
        for item in state.timeline {
            #expect(item.timestamp == nil)
        }
    }

    @Test func formatTimelineTimestampUses24HourClockWithLeadingZeros() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let midnight = Date(timeIntervalSince1970: 0)
        #expect(formatTimelineTimestamp(midnight, calendar: calendar) == "00:00:00")

        let morning = Date(timeIntervalSince1970: 9 * 3600 + 5 * 60 + 3)
        #expect(formatTimelineTimestamp(morning, calendar: calendar) == "09:05:03")

        let lateNight = Date(timeIntervalSince1970: 23 * 3600 + 59 * 60 + 59)
        #expect(formatTimelineTimestamp(lateNight, calendar: calendar) == "23:59:59")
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

        let collectorTask = Task<(String, Bool), Never> {
            var collected = ""
            var sawTimestamp = false
            for await event in client.events {
                if case .sessionUpdate(let sid, let update, let receivedAt) = event,
                   sid == created.sessionId,
                   case .agentMessageChunk(let chunk) = update {
                    collected += chunk
                    if receivedAt != nil {
                        sawTimestamp = true
                    }
                }
            }
            return (collected, sawTimestamp)
        }

        try await client.sendPrompt(sessionId: created.sessionId, text: "Reply with just the single word: pong")
        await client.stop()
        let (collectedText, sawTimestamp) = await collectorTask.value

        #expect(collectedText.lowercased().contains("pong"))
        #expect(sawTimestamp == true)

        try await client.deleteConversation(sessionId: created.sessionId)
    }
}
