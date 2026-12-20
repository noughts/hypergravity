import AppKit
import Foundation
import Observation
import os
import Testing
import UniformTypeIdentifiers
@testable import HypergravityKit

/// 本物の `agy` プロセス・LLM API を使うライブ E2E テストは `HYPERGRAVITY_LIVE_TESTS=1 swift test` で実行する。
let liveAgyTestsEnabled = ProcessInfo.processInfo.environment["HYPERGRAVITY_LIVE_TESTS"] == "1"

@Suite
struct HypergravityKitTests {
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

    @Test func toolCallStatusTreatsNonZeroExitCodeAsFailed() {
        #expect(ToolCallStatus(raw: "completed", exitCode: 127) == .failed)
        #expect(ToolCallStatus(raw: "completed", exitCode: 0) == .completed)
        #expect(ToolCallStatus(raw: "completed", exitCode: nil) == .completed)
        #expect(ToolCallStatus(raw: "in_progress", exitCode: 1) == .inProgress)
    }

    @Test func parseCompletedToolCallUpdateWithNonZeroExitCodeAsFailed() {
        // Captured from `agy acp`: status is "completed" even though the command failed.
        let json = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","name":"run_command","status":"completed","kind":"execute","title":"nonexistent_cmd_xyz","rawOutput":{"output":"Command exited with code 127.\\n","exit_code":127},"content":[{"type":"content","content":{"type":"text","text":"Command exited with code 127.\\n"}}]}}}
        """
        guard case .sessionUpdate(_, .toolCallUpdate(let tool)) = parseACPMessage(from: Data(json.utf8)) else {
            Issue.record("Expected toolCallUpdate")
            return
        }
        #expect(tool.status == .failed)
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

        state = applySessionUpdate(.agentThoughtChunk("**Step 1**\n\n"), to: state, receivedAt: t1)
        state = applySessionUpdate(.agentThoughtChunk("**Step 2**\n\n"), to: state, receivedAt: t2)
        state = applySessionUpdate(.agentMessageChunk("Hello "), to: state, receivedAt: t2)
        state = applySessionUpdate(.agentMessageChunk("world!"), to: state, receivedAt: t3)

        #expect(state.timeline.count == 3)
        #expect(state.timeline[0] == .agentThought(id: "thought-0", text: "**Step 1**\n\n", timestamp: t1))
        #expect(state.timeline[1] == .agentThought(id: "thought-1", text: "**Step 2**\n\n", timestamp: t2))
        if case .agentMessage(_, let text, let timestamp) = state.timeline[2] {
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
            rawInput: .object(["CommandLine": .string("ls -la")]),
            outputText: nil
        )
        state = applySessionUpdate(.toolCall(initialTool), to: state, receivedAt: t3)
        #expect(state.timeline.count == 4)

        let updatedTool = ToolCallState(
            toolCallId: "t-1",
            name: "run_command",
            title: "ls",
            kind: "execute",
            status: .completed,
            outputText: "file.txt"
        )
        state = applySessionUpdate(.toolCallUpdate(updatedTool), to: state, receivedAt: t4)
        #expect(state.timeline.count == 4)

        if case .toolCall(let merged, let timestamp) = state.timeline[3] {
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
        state = applySessionUpdate(.userMessageChunk(.text("hi")), to: state, receivedAt: nil)
        state = applySessionUpdate(.agentThoughtChunk("thinking"), to: state, receivedAt: nil)
        state = applySessionUpdate(.agentMessageChunk("hello"), to: state, receivedAt: nil)
        state = applySessionUpdate(
            .toolCall(ToolCallState(toolCallId: "t-1", name: "read_file", title: "README", kind: "read", status: .completed, outputText: nil)),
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

    @Test func agyACPArgumentsIncludesProcessPerSessionAndOptionalSkipPermissionsFlag() {
        #expect(agyACPArguments(skipPermissions: false) == ["acp", "--process-per-session"])
        #expect(agyACPArguments(skipPermissions: true) == ["acp", "--process-per-session", "--dangerously-skip-permissions"])
    }

    @Test func visibleConfigOptionsHidesModeWhenSkipPermissionPromptsEnabled() {
        let modelOption = ACPConfigOption(
            id: "model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "pro",
            options: []
        )
        let modeByCategory = ACPConfigOption(
            id: "session_mode",
            name: "Mode",
            category: "mode",
            type: "select",
            currentValue: "default",
            options: []
        )
        let modeById = ACPConfigOption(
            id: "mode",
            name: "Mode",
            category: nil,
            type: "select",
            currentValue: "default",
            options: []
        )
        let thoughtOption = ACPConfigOption(
            id: "thought_level",
            name: "Thinking",
            category: "thought_level",
            type: "select",
            currentValue: "medium",
            options: []
        )
        let all = [modelOption, modeByCategory, modeById, thoughtOption]

        #expect(visibleConfigOptions(all, skipPermissionPrompts: false) == all)
        #expect(visibleConfigOptions(all, skipPermissionPrompts: true) == [modelOption, thoughtOption])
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

    @Test func filterSlashCommandsReturnsAllMatchingCommands() {
        let commands = (1...12).map { index in
            ACPSlashCommand(name: "cmd-\(index)", description: "Command \(index)")
        }

        #expect(filterSlashCommands(commands, for: "/").count == 12)
        #expect(filterSlashCommands(commands, for: "/cmd-").count == 12)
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

    @Test func configValuesMapsIdToCurrentValue() {
        let values = configValues(of: [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", type: "select", currentValue: "medium", options: [])
        ])
        #expect(values == ["model": "m1", "thought_level": "medium"])
    }

    @Test func parsePromptCapabilitiesDefaultsAndValues() {
        #expect(parsePromptCapabilities(from: nil) == ACPPromptCapabilities())

        let caps = parsePromptCapabilities(from: .object([
            "image": .bool(true),
            "audio": .bool(false),
            "embeddedContext": .bool(true)
        ]))
        #expect(caps.image == true)
        #expect(caps.audio == false)
        #expect(caps.embeddedContext == true)
    }

    @Test func parseSessionCapabilitiesDetectsCloseSupport() {
        #expect(parseSessionCapabilities(from: nil) == ACPSessionCapabilities(close: false))
        #expect(parseSessionCapabilities(from: .object([:])) == ACPSessionCapabilities(close: false))
        #expect(parseSessionCapabilities(from: .object(["close": .null])) == ACPSessionCapabilities(close: false))
        #expect(parseSessionCapabilities(from: .object(["close": .object([:])])) == ACPSessionCapabilities(close: true))
    }

    @Test func isIgnorableCloseSessionErrorTreatsNotFoundAsSuccess() {
        let notFound = ACPClientError.rpcError(ACPRPCError(code: -32002, message: "Session not found"))
        let otherRPC = ACPClientError.rpcError(ACPRPCError(code: -32603, message: "Internal error"))
        let processError = ACPClientError.processNotRunning

        #expect(isIgnorableCloseSessionError(notFound) == true)
        #expect(isIgnorableCloseSessionError(otherRPC) == false)
        #expect(isIgnorableCloseSessionError(processError) == false)
    }

    @Test func isIgnorableDeleteConversationErrorTreatsConversationNotFoundAsSuccess() {
        let notFound = ACPClientError.processTerminated(
            code: 1,
            stderr: "Error: conversation \"d4d58fc3-31f3-4e6b-9ded-960629e2a153\" not found\n"
        )
        let permissionDenied = ACPClientError.processTerminated(code: 1, stderr: "Error: permission denied\n")
        let otherNotFound = ACPClientError.processTerminated(code: 1, stderr: "Error: file not found\n")
        let processError = ACPClientError.processNotRunning

        #expect(isIgnorableDeleteConversationError(notFound) == true)
        #expect(isIgnorableDeleteConversationError(permissionDenied) == false)
        #expect(isIgnorableDeleteConversationError(otherNotFound) == false)
        #expect(isIgnorableDeleteConversationError(processError) == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    func deleteConversationSucceedsWhenConversationAlreadyDeleted() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            return
        }

        let client = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
        try await client.deleteConversation(sessionId: "00000000-0000-0000-0000-000000000000")
    }

    @Test @MainActor func setSessionErrorForUnloadedSessionPreservesReadyConnection() async {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HypergravityStore(userDefaults: defaults)
        let readyState = ConnectionState.ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.26",
            promptCapabilities: ACPPromptCapabilities(),
            sessionCapabilities: ACPSessionCapabilities(close: true)
        )
        store.connectionState = readyState
        #expect(store.supportsCloseSession == true)

        // When on draft (no active session), error surfaces transiently without disconnecting
        store.setSessionError("Delete failed", for: "unloaded-session")
        #expect(store.connectionState == readyState)
        #expect(store.activeErrorMessage == "Delete failed")

        // When viewing another active session, error surfaces transiently without mutating the active session's state
        store.transientErrorMessage = nil
        store.loadedSessions["active-session"] = SessionState(sessionId: "active-session", cwd: "/tmp")
        store.activeSessionId = "active-session"
        store.setSessionError("Delete failed again", for: "unloaded-session")
        #expect(store.connectionState == readyState)
        #expect(store.activeErrorMessage == "Delete failed again")
        #expect(store.loadedSessions["active-session"]?.errorMessage == nil)

        // Switching sessions clears the transient error instead of keeping it stuck on the session
        await store.selectSession(ACPSessionSummary(sessionId: "active-session", cwd: "/tmp", title: "Active", updatedAt: nil))
        #expect(store.activeErrorMessage == nil)
        #expect(store.loadedSessions["active-session"]?.errorMessage == nil)
    }

    @Test @MainActor func setSessionErrorForInactiveLoadedSessionDoesNotLeakToActiveSession() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HypergravityStore(userDefaults: defaults)
        store.loadedSessions["session-a"] = SessionState(sessionId: "session-a", cwd: "/tmp")
        store.loadedSessions["session-b"] = SessionState(sessionId: "session-b", cwd: "/tmp")
        store.activeSessionId = "session-a"

        store.setSessionError("Session not found: session-b", for: "session-b")

        #expect(store.loadedSessions["session-b"]?.errorMessage == "Session not found: session-b")
        #expect(store.loadedSessions["session-a"]?.errorMessage == nil)
        #expect(store.activeErrorMessage == nil)
    }

    @Test func buildAndEncodePromptContentBlocksWithImages() {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let image = ACPImageContent(
            id: "img-1",
            data: pngBytes,
            mimeType: "image/png",
            uri: "file:///tmp/sample.png",
            filename: "sample.png"
        )

        let combined = buildPromptContentBlocks(text: "  Describe this  ", images: [image])
        #expect(combined == [.image(image), .text("Describe this")])

        let encoded = combined.map(encodeContentBlock)
        #expect(encoded[0] == .object([
            "type": .string("image"),
            "data": .string(pngBytes.base64EncodedString()),
            "mimeType": .string("image/png"),
            "uri": .string("file:///tmp/sample.png")
        ]))
        #expect(encoded[1] == .object([
            "type": .string("text"),
            "text": .string("Describe this")
        ]))

        let imageOnly = buildPromptContentBlocks(text: "   \n  ", images: [image])
        #expect(imageOnly == [.image(image)])
    }

    @Test func parseUserMessageImageChunkAndApplyToTimeline() {
        let rawBytes = Data([1, 2, 3, 4])
        let json = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "user_message_chunk",
              "content": {
                "type": "image",
                "data": "\(rawBytes.base64EncodedString())",
                "mimeType": "image/png",
                "uri": "file:///tmp/photo.png"
              }
            }
          }
        }
        """

        let message = parseACPMessage(from: Data(json.utf8))
        guard case .sessionUpdate(let sid, let update) = message else {
            Issue.record("Expected sessionUpdate")
            return
        }
        #expect(sid == "s-1")

        var state = SessionState(sessionId: "s-1", cwd: "/tmp")
        state = applySessionUpdate(update, to: state)
        state = applySessionUpdate(.userMessageChunk(.text("Check this")), to: state)

        #expect(state.timeline.count == 1)
        if case .userMessage(_, let text, let images, _) = state.timeline[0] {
            #expect(text == "Check this")
            #expect(images.count == 1)
            #expect(images[0].data == rawBytes)
            #expect(images[0].mimeType == "image/png")
            #expect(images[0].uri == "file:///tmp/photo.png")
            #expect(images[0].filename == "photo.png")
        } else {
            Issue.record("Expected merged userMessage with image and text")
        }
    }

    @Test func normalizeImagePayloadPreservesPNGAndConvertsTIFF() throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 8,
            pixelsHigh: 8,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
        let tiffData = try #require(bitmap.representation(using: .tiff, properties: [:]))

        let normalizedPNG = normalizeImagePayload(pngData, contentType: .png, filename: "a.png")
        #expect(normalizedPNG?.mimeType == "image/png")
        #expect(normalizedPNG?.data == pngData)
        #expect(normalizedPNG?.filename == "a.png")

        let normalizedTIFF = normalizeImagePayload(tiffData, contentType: .tiff, filename: "clip.png")
        #expect(normalizedTIFF?.mimeType == "image/png")
        #expect(normalizedTIFF?.data.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)

        #expect(normalizeImagePayload(Data("not an image".utf8), contentType: .png) == nil)
        #expect(normalizeImagePayload(Data(), contentType: .png) == nil)
    }

    @Test func quickLookPreviewFileAndDirectoryNamesSanitizeAndAddExtension() {
        let withExt = ACPImageContent(id: "img-1", data: Data([1]), mimeType: "image/png", filename: "shot.png")
        #expect(quickLookPreviewFileName(for: withExt) == "shot.png")
        #expect(quickLookPreviewDirectoryName(for: withExt) == "img-1")

        let withoutExt = ACPImageContent(id: "a/b:c", data: Data([1]), mimeType: "image/jpeg", filename: "nested/dir/photo")
        #expect(quickLookPreviewFileName(for: withoutExt) == "photo.jpeg")
        #expect(quickLookPreviewDirectoryName(for: withoutExt) == "a_b_c")

        let unnamed = ACPImageContent(id: "///", data: Data([1]), mimeType: "image/png", filename: "..")
        #expect(quickLookPreviewFileName(for: unnamed) == "image.png")
        #expect(quickLookPreviewDirectoryName(for: unnamed) == "image")
    }

    @Test func quickLookPreviewURLPrefersReadableLocalFileAndWritesInlineFallback() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-ql-image-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. 読み取り可能なローカルファイル URI があればそのまま返す
        let originalFile = tempRoot.appending(path: "my screenshot.png")
        let originalBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        try originalBytes.write(to: originalFile)

        let fileBacked = ACPImageContent(
            id: "file-1",
            data: originalBytes,
            mimeType: "image/png",
            uri: originalFile.absoluteString,
            filename: "my screenshot.png"
        )
        let resolvedOriginal = quickLookPreviewURL(for: fileBacked, temporaryDirectory: tempRoot)
        #expect(resolvedOriginal == URL(filePath: originalFile.path(percentEncoded: false)))

        // 2. インライン画像や削除済み URI は一時ファイルへ書き出し、同名でも ID ごとに衝突しない
        let missingFile = tempRoot.appending(path: "deleted.png")
        let inlineA = ACPImageContent(
            id: "inline-a",
            data: Data([1, 2, 3]),
            mimeType: "image/png",
            uri: missingFile.absoluteString,
            filename: "Pasted Image.png"
        )
        let inlineB = ACPImageContent(
            id: "inline-b",
            data: Data([4, 5, 6, 7]),
            mimeType: "image/png",
            filename: "Pasted Image.png"
        )

        let urlA = try #require(quickLookPreviewURL(for: inlineA, temporaryDirectory: tempRoot))
        let urlB = try #require(quickLookPreviewURL(for: inlineB, temporaryDirectory: tempRoot))
        #expect(urlA != urlB)
        #expect(urlA.lastPathComponent == "Pasted Image.png")
        #expect(urlB.lastPathComponent == "Pasted Image.png")
        #expect(try Data(contentsOf: urlA) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: urlB) == Data([4, 5, 6, 7]))

        // 3. データが空で元ファイルもない場合は nil
        let empty = ACPImageContent(id: "empty", data: Data(), mimeType: "image/png")
        #expect(quickLookPreviewURL(for: empty, temporaryDirectory: tempRoot) == nil)
    }

    @Test func quickLookPreviewURLsResolvesBatchAndSelectedItem() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-ql-batch-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let first = ACPImageContent(id: "img-1", data: Data([1, 2]), mimeType: "image/png", filename: "first.png")
        let empty = ACPImageContent(id: "img-empty", data: Data(), mimeType: "image/png", filename: "empty.png")
        let second = ACPImageContent(id: "img-2", data: Data([3, 4]), mimeType: "image/png", filename: "second.png")

        let resolved = quickLookPreviewURLs(
            for: [first, empty, second],
            selecting: "img-2",
            temporaryDirectory: tempRoot
        )
        #expect(resolved.urls.count == 2)
        #expect(resolved.urls.map(\.lastPathComponent) == ["first.png", "second.png"])
        #expect(resolved.selectedURL == resolved.urls[1])

        let missingSelection = quickLookPreviewURLs(
            for: [first, empty, second],
            selecting: "img-empty",
            temporaryDirectory: tempRoot
        )
        #expect(missingSelection.urls.count == 2)
        #expect(missingSelection.selectedURL == nil)
    }

    @Test func quickLookPreviewURLsForThumbnailsFallsBackToInlineAndSkipsMissingFiles() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-ql-thumb-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let existingFile = tempRoot.appending(path: "existing.png")
        try Data([9, 8, 7]).write(to: existingFile)

        let deletedFile = tempRoot.appending(path: "deleted.png")
        let deletedInlinePath = tempRoot.appending(path: "deleted-inline.png")
        let inlineWithDeletedURI = ACPImageContent(
            id: "inline-deleted",
            data: Data([1, 2, 3]),
            mimeType: "image/png",
            uri: deletedInlinePath.absoluteString,
            filename: "deleted-inline.png"
        )

        let thumbnails: [ToolCallThumbnail] = [
            .file(existingFile),
            .file(deletedFile),
            .inline(inlineWithDeletedURI),
        ]

        let resolvedInline = quickLookPreviewURLs(
            for: thumbnails,
            selecting: ToolCallThumbnail.inline(inlineWithDeletedURI).id,
            temporaryDirectory: tempRoot
        )
        #expect(resolvedInline.urls.count == 2)
        #expect(resolvedInline.urls[0] == existingFile)
        #expect(resolvedInline.urls[1].lastPathComponent == "deleted-inline.png")
        #expect(resolvedInline.selectedURL == resolvedInline.urls[1])
        #expect((try? Data(contentsOf: resolvedInline.urls[1])) == Data([1, 2, 3]))

        let resolvedMissing = quickLookPreviewURLs(
            for: thumbnails,
            selecting: ToolCallThumbnail.file(deletedFile).id,
            temporaryDirectory: tempRoot
        )
        #expect(resolvedMissing.urls.count == 2)
        #expect(resolvedMissing.selectedURL == nil)
    }

    @Test func resolveQuickLookSelectionMatchesItemOrFallsBackToSingleURL() {
        let urlA = URL(filePath: "/tmp/a.png")
        let urlB = URL(filePath: "/tmp/b.png")
        let urlC = URL(filePath: "/tmp/c.png")

        let emptyList = resolveQuickLookSelection(url: urlA, in: [])
        #expect(emptyList.urls == [urlA])
        #expect(emptyList.selectedIndex == 0)

        let matched = resolveQuickLookSelection(url: urlB, in: [urlA, urlB])
        #expect(matched.urls == [urlA, urlB])
        #expect(matched.selectedIndex == 1)

        let unmatched = resolveQuickLookSelection(url: urlC, in: [urlA, urlB])
        #expect(unmatched.urls == [urlC])
        #expect(unmatched.selectedIndex == 0)
    }

    @Test func canSendPromptAllowsImageOnlyWhenReady() {
        let image = ACPImageContent(data: Data([1, 2, 3]), mimeType: "image/png")
        #expect(canSendPrompt(isReady: false, text: "hi", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "   ", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "", images: [image]) == true)
        #expect(canSendPrompt(isReady: true, text: "hello", images: []) == true)
    }

    @Test func nextConfigUpdateUsesLatestAgentChoicesAndOnlyExplicitValues() {
        let current = [
            ACPConfigOption(
                id: "model",
                name: "Model",
                category: "model",
                type: "select",
                currentValue: "gemini-4-carbon",
                options: [
                    ACPConfigChoice(value: "gemini-4-carbon", name: "Gemini 4 Carbon", description: nil),
                    ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)
                ]
            ),
            ACPConfigOption(
                id: "thought_level",
                name: "Thinking Level",
                category: "thought_level",
                type: "select",
                currentValue: "medium",
                options: [
                    ACPConfigChoice(value: "low", name: "Low", description: nil),
                    ACPConfigChoice(value: "medium", name: "Medium", description: nil),
                    ACPConfigChoice(value: "high", name: "High", description: nil)
                ]
            )
        ]

        let desired = ["model": "gemini-4-neon", "thought_level": "high"]
        #expect(nextConfigUpdate(desired: desired, current: Array(current.reversed()))?.configId == "model")
        #expect(nextConfigUpdate(desired: desired, current: [current[1]])?.value == "high")
        #expect(nextConfigUpdate(desired: ["model": "gemini-4-carbon"], current: current) == nil)
        #expect(nextConfigUpdate(desired: ["thought_level": "xhigh", "unknown": "x"], current: current) == nil)
        #expect(nextConfigUpdate(desired: ["thought_level": "high"], current: [current[0]]) == nil)
    }

    @Test @MainActor func sessionLoadBuffersReplayUpdatesUntilCommit() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let loadingSummary = ACPSessionSummary(sessionId: "s-loading", cwd: "/tmp/repo", title: "Loading Session", updatedAt: nil)
        store.loadedSessions["s-ready"] = SessionState(sessionId: "s-ready", cwd: "/tmp/other")
        store.activeSessionId = loadingSummary.sessionId
        store.beginSessionLoadState(for: loadingSummary, targetCwd: "/tmp/repo")

        #expect(store.isLoadingSession == true)
        #expect(store.activeSession?.title == "Loading Session")

        let observedLoadingChanges = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.loadedSessions[loadingSummary.sessionId]
        } onChange: {
            observedLoadingChanges.withLock { $0 += 1 }
        }

        func makeChecklist(id: String, fixStatus: String) -> ToolCallState {
            ToolCallState(
                toolCallId: id,
                name: "update_steps",
                title: "update_steps",
                kind: "other",
                status: .completed,
                rawInput: .object([
                    "steps": .array([
                        .object(["title": .string("Inspect"), "status": .string("done")]),
                        .object(["title": .string("Fix"), "status": .string(fixStatus)])
                    ])
                ]),
                outputText: nil
            )
        }

        store.handleEvents([
            ACPEventEnvelope(sequence: 1, event: .sessionUpdate(sessionId: "s-loading", update: .userMessageChunk(.text("Please fix this")), receivedAt: nil)),
            ACPEventEnvelope(sequence: 2, event: .sessionUpdate(sessionId: "s-loading", update: .toolCall(makeChecklist(id: "steps-1", fixStatus: "in_progress")), receivedAt: nil)),
            ACPEventEnvelope(sequence: 3, event: .sessionUpdate(sessionId: "s-loading", update: .agentMessageChunk("Working on it. Should I continue?"), receivedAt: nil)),
        ])

        // リプレイ途中の中間状態は公開中の loadedSessions に露出せず、Observation も発火しない
        #expect(observedLoadingChanges.withLock { $0 } == 0)
        #expect(store.loadedSessions["s-loading"]?.timeline.isEmpty == true)
        if let loadingSession = store.loadedSessions["s-loading"] {
            #expect(pinnedChecklist(in: loadingSession.timeline, isRunning: loadingSession.isActivelyRunning) == nil)
            #expect(replySuggestionSource(in: loadingSession.timeline, isRunning: loadingSession.isActivelyRunning) == nil)
        }

        // 既にロード済みの別セッションへのイベントは通常どおり即時反映される
        store.handleEvents([
            ACPEventEnvelope(sequence: 4, event: .sessionUpdate(sessionId: "s-ready", update: .agentMessageChunk("Live update"), receivedAt: Date()))
        ])
        #expect(store.loadedSessions["s-ready"]?.timeline.count == 1)

        store.handleEvents([
            ACPEventEnvelope(sequence: 5, event: .sessionUpdate(sessionId: "s-loading", update: .toolCall(makeChecklist(id: "steps-2", fixStatus: "done")), receivedAt: nil)),
            ACPEventEnvelope(sequence: 6, event: .sessionUpdate(sessionId: "s-loading", update: .agentMessageChunk("All done."), receivedAt: nil)),
        ])
        #expect(store.loadedSessions["s-loading"]?.timeline.isEmpty == true)

        // ロード完了時に最終状態が一括反映される
        store.commitLoadedSession(
            summarySessionId: "s-loading",
            resolvedSessionId: "s-loading",
            gitInfo: GitWorkspaceInspection(
                isGitRepository: true,
                repositoryRoot: "/tmp/repo",
                mainRepositoryRoot: "/tmp/repo",
                currentBranch: "main",
                isLinkedWorktree: false
            )
        )

        #expect(store.isLoadingSession == false)
        let committed = store.loadedSessions["s-loading"]
        #expect(committed?.gitBranch == "main")
        #expect(committed?.timeline.isEmpty == false)
        if let committed {
            #expect(pinnedChecklist(in: committed.timeline, isRunning: committed.isActivelyRunning) == nil)
            #expect(replySuggestionSource(in: committed.timeline, isRunning: committed.isActivelyRunning)?.agentMessage.contains("All done.") == true)
        }
    }

    @Test @MainActor func archivingLoadingSessionDropsBufferedStateOnCommit() async {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let summary = ACPSessionSummary(sessionId: "s-archive-loading", cwd: "/tmp/repo", title: "Archive Me", updatedAt: nil)
        store.activeSessionId = summary.sessionId
        store.beginSessionLoadState(for: summary, targetCwd: "/tmp/repo")
        store.handleEvents([
            ACPEventEnvelope(sequence: 1, event: .sessionUpdate(sessionId: summary.sessionId, update: .userMessageChunk(.text("Hello")), receivedAt: nil))
        ])

        await store.archiveSession(summary)
        store.commitLoadedSession(summarySessionId: summary.sessionId, resolvedSessionId: summary.sessionId)

        #expect(store.isLoadingSession == false)
        #expect(store.loadedSessions[summary.sessionId] == nil)
    }

    @Test func parseSessionCapabilitiesParsesForkAndClose() {
        let both = parseSessionCapabilities(from: .object(["close": .object([:]), "fork": .object([:])]))
        #expect(both == ACPSessionCapabilities(close: true, fork: true))

        let forkOnly = parseSessionCapabilities(from: .object(["fork": .object([:])]))
        #expect(forkOnly == ACPSessionCapabilities(close: false, fork: true))

        let nullFork = parseSessionCapabilities(from: .object(["close": .object([:]), "fork": .null]))
        #expect(nullFork == ACPSessionCapabilities(close: true, fork: false))

        let empty = parseSessionCapabilities(from: nil)
        #expect(empty == ACPSessionCapabilities(close: false, fork: false))
    }

    @Test @MainActor func supportsForkSessionReflectsSessionCapabilities() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        #expect(store.supportsForkSession == false)

        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.31",
            promptCapabilities: ACPPromptCapabilities(),
            sessionCapabilities: ACPSessionCapabilities(close: true, fork: true)
        )
        #expect(store.supportsForkSession == true)

        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.31",
            promptCapabilities: ACPPromptCapabilities(),
            sessionCapabilities: ACPSessionCapabilities(close: true, fork: false)
        )
        #expect(store.supportsForkSession == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    func forkSessionIntegrationWithAgyACP() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            return
        }

        let client = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
        try await client.start()
        defer {
            Task { await client.stop() }
        }

        let initResult = try await client.initialize()
        guard initResult.sessionCapabilities.fork else {
            return
        }

        let cwd = FileManager.default.currentDirectoryPath
        let original = try await client.newSession(cwd: cwd)
        let forked = try await client.forkSession(sessionId: original.sessionId, cwd: cwd)

        #expect(!forked.sessionId.isEmpty)
        #expect(forked.sessionId != original.sessionId)

        if initResult.sessionCapabilities.close {
            try? await client.closeSession(sessionId: forked.sessionId)
            try? await client.closeSession(sessionId: original.sessionId)
        }
        try? await client.deleteConversation(sessionId: forked.sessionId)
        try? await client.deleteConversation(sessionId: original.sessionId)
    }
}
