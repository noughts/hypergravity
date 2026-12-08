import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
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
        if case .userMessage(_, let text, let images) = state.timeline[0] {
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

    @Test func canSendPromptAllowsImageOnlyWhenReady() {
        let image = ACPImageContent(data: Data([1, 2, 3]), mimeType: "image/png")
        #expect(canSendPrompt(isReady: false, text: "hi", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "   ", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "", images: [image]) == true)
        #expect(canSendPrompt(isReady: true, text: "hello", images: []) == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func acpProcessClientEndToEndRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            return
        }

        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 16 * 4,
            bitsPerPixel: 32
        ))
        if let ptr = bitmap.bitmapData {
            for i in 0..<(16 * 16) {
                ptr[i * 4 + 0] = 255
                ptr[i * 4 + 1] = 0
                ptr[i * 4 + 2] = 0
                ptr[i * 4 + 3] = 255
            }
        }
        let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
        let redImage = ACPImageContent(data: pngData, mimeType: "image/png", filename: "red.png")

        let client = ACPProcessClient(executablePath: agyPath)
        try await client.start()

        let initResult = try await client.initialize()
        #expect(!initResult.serverName.isEmpty)
        #expect(initResult.promptCapabilities.image == true)

        let created = try await client.newSession(cwd: "/tmp")
        #expect(!created.sessionId.isEmpty)
        #expect(!created.configOptions.isEmpty)

        let collectorTask = Task<String, Never> {
            var collected = ""
            for await event in client.events {
                switch event {
                case .sessionUpdate(let sid, let update):
                    if sid == created.sessionId,
                       case .agentMessageChunk(let chunk) = update {
                        collected += chunk
                    }
                case .permissionRequest(let req):
                    if let option = req.options.first {
                        try? await client.respondToPermission(requestID: req.requestID, optionId: option.optionId)
                    }
                case .terminated:
                    break
                }
            }
            return collected
        }

        try await client.sendPrompt(sessionId: created.sessionId, text: "Reply with just the single word: pong")
        try await client.sendPrompt(
            sessionId: created.sessionId,
            text: "What color is this image? Reply in one English word.",
            images: [redImage]
        )
        await client.stop()
        let collectedText = await collectorTask.value

        #expect(collectedText.lowercased().contains("pong"))
        #expect(collectedText.lowercased().contains("red"))

        try await client.deleteConversation(sessionId: created.sessionId)
    }
}
