import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite
struct SessionRailTests {
    @Test func parseUsageUpdateIncludesOptionalCostAndTurnUsage() {
        let withCost = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"usage_update","used":53000,"size":200000,"cost":{"amount":0.18,"currency":"USD"}}}}
        """
        guard case .sessionUpdate("s-1", .usageUpdate(let usageWithCost, let noTurnUsage)) = parseACPMessage(from: Data(withCost.utf8)) else {
            Issue.record("Expected usageUpdate with cost")
            return
        }
        #expect(usageWithCost == ACPUsage(used: 53_000, size: 200_000, cost: ACPCost(amount: 0.18, currency: "USD")))
        #expect(noTurnUsage == nil)

        let withTurnUsage = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"usage_update","used":15513,"size":1048576,"_meta":{"antigravity":{"turnUsage":{"inputTokens":2291,"outputTokens":15,"cachedReadTokens":13207,"cachedWriteTokens":0,"thoughtTokens":12,"totalTokens":15513}}}}}}
        """
        guard case .sessionUpdate("s-1", .usageUpdate(let usageWithTurn, let turnUsage)) = parseACPMessage(from: Data(withTurnUsage.utf8)) else {
            Issue.record("Expected usageUpdate with turnUsage")
            return
        }
        let expectedTurnUsage = ACPPromptUsage(
            inputTokens: 2_291,
            outputTokens: 15,
            thoughtTokens: 12,
            cachedReadTokens: 13_207,
            cachedWriteTokens: 0,
            totalTokens: 15_513
        )
        #expect(usageWithTurn == ACPUsage(used: 15_513, size: 1_048_576, cost: nil))
        #expect(turnUsage == expectedTurnUsage)

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(.usageUpdate(usageWithTurn, turnUsage: turnUsage), to: state)
        #expect(state.lastPromptUsage == expectedTurnUsage)
        #expect(promptCacheHitPercent(state.lastPromptUsage!) == 85)

        // turnUsage が無い usage_update（ターン開始時の used: 0 など）は直前の値を消さない
        state = applySessionUpdate(.usageUpdate(ACPUsage(used: 0, size: 1_048_576), turnUsage: nil), to: state)
        #expect(state.lastPromptUsage == expectedTurnUsage)

        let withoutCost = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"usage_update","used":12000,"size":1048576}}}
        """
        guard case .sessionUpdate("s-1", .usageUpdate(let usageWithoutCost, let missingTurnUsage)) = parseACPMessage(from: Data(withoutCost.utf8)) else {
            Issue.record("Expected usageUpdate without cost")
            return
        }
        #expect(usageWithoutCost == ACPUsage(used: 12_000, size: 1_048_576, cost: nil))
        #expect(missingTurnUsage == nil)
    }

    @Test func parseSessionInfoUpdateParsesTitleAndUpdatedAtAndAppliesPartially() {
        let json = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"session_info_update","title":"Refactor Auth","updatedAt":"2026-12-09T12:35:17Z"}}}
        """
        guard case .sessionUpdate("s-1", let update) = parseACPMessage(from: Data(json.utf8)) else {
            Issue.record("Expected sessionInfoUpdate")
            return
        }
        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(update, to: state)
        #expect(state.title == "Refactor Auth")
        #expect(state.updatedAt == "2026-12-09T12:35:17Z")

        let timestampOnly = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"session_info_update","updatedAt":"2026-12-09T12:40:00Z"}}}
        """
        guard case .sessionUpdate("s-1", let update2) = parseACPMessage(from: Data(timestampOnly.utf8)) else {
            Issue.record("Expected partial sessionInfoUpdate")
            return
        }
        state = applySessionUpdate(update2, to: state)
        #expect(state.title == "Refactor Auth")
        #expect(state.updatedAt == "2026-12-09T12:40:00Z")
    }

    @Test func parseToolCallDiffContentAndPreserveAcrossStatusOnlyUpdate() {
        let createJson = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"tool_call","toolCallId":"call_1","name":"edit_file","status":"in_progress","kind":"edit","title":"Edit A.swift","content":[{"type":"diff","path":"/repo/A.swift","oldText":"a\\nb\\n","newText":"a\\nb\\nc\\n"}]}}}
        """
        let finishJson = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"completed"}}}
        """

        guard case .sessionUpdate(_, let u1) = parseACPMessage(from: Data(createJson.utf8)),
              case .sessionUpdate(_, let u2) = parseACPMessage(from: Data(finishJson.utf8)) else {
            Issue.record("Expected tool_call updates")
            return
        }

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(u1, to: state)
        if case .toolCall(let call, _) = state.timeline.first {
            #expect(call.status == .inProgress)
            #expect(call.diffs == [ACPFileDiff(path: "/repo/A.swift", oldText: "a\nb\n", newText: "a\nb\nc\n")])
        } else {
            Issue.record("Expected toolCall item")
        }

        state = applySessionUpdate(u2, to: state)
        if case .toolCall(let call, _) = state.timeline.first {
            #expect(call.status == .completed)
            #expect(call.diffs == [ACPFileDiff(path: "/repo/A.swift", oldText: "a\nb\n", newText: "a\nb\nc\n")])
        } else {
            Issue.record("Expected toolCall item")
        }
    }

    @Test func parseGitStatusPorcelainZHandlesModifiedAddedRenamedUntrackedAndUnicodePaths() {
        let output = [
            " M src/A.swift",
            "A  src/NewFile.swift",
            "R  src/Renamed.swift",
            "src/Old.swift",
            "?? docs/日本語 ファイル.md",
            " D src/Removed.swift",
            ""
        ].joined(separator: "\0")

        let entries = parseGitStatusPorcelainZ(output)
        #expect(entries == [
            GitStatusEntry(path: "src/A.swift", isNewFile: false, isUntracked: false),
            GitStatusEntry(path: "src/NewFile.swift", isNewFile: true, isUntracked: false),
            GitStatusEntry(path: "src/Renamed.swift", isNewFile: false, isUntracked: false),
            GitStatusEntry(path: "docs/日本語 ファイル.md", isNewFile: true, isUntracked: true),
            GitStatusEntry(path: "src/Removed.swift", isNewFile: false, isUntracked: false),
        ])
    }

    @Test func parseGitDiffNumstatZHandlesTextBinaryAndRenamedFiles() {
        let output = [
            "12\t3\tsrc/A.swift",
            "-\t-\tassets/logo.png",
            "5\t2\t",
            "src/Old.swift",
            "src/Renamed.swift",
            ""
        ].joined(separator: "\0")

        let stats = parseGitDiffNumstatZ(output)
        #expect(stats["src/A.swift"] == GitDiffLineCount(added: 12, removed: 3))
        #expect(stats["assets/logo.png"] == GitDiffLineCount(added: 0, removed: 0))
        #expect(stats["src/Renamed.swift"] == GitDiffLineCount(added: 5, removed: 2))
    }

    @Test func countLinesInFileDataHandlesTextEmptyAndBinaryData() {
        #expect(countLinesInFileData(Data()) == 0)
        #expect(countLinesInFileData(Data("line1\nline2\n".utf8)) == 2)
        #expect(countLinesInFileData(Data("line1\nline2".utf8)) == 2)
        #expect(countLinesInFileData(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A, 0x0A])) == 0)
    }

    @Test func fetchGitChangesReadsModifiedStagedUntrackedDeletedAndNonGitDirectories() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravityGitChangesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 非 Git ディレクトリは空を返す
        let nonGit = await fetchGitChanges(at: tempDir.path)
        #expect(nonGit.isEmpty)

        // Git 初期化
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["init", "-q"], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["config", "user.email", "test@example.com"], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["config", "user.name", "Test"], workingDirectory: tempDir.path)

        let srcDir = tempDir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let trackedFile = srcDir.appendingPathComponent("Tracked.swift")
        let deletedFile = srcDir.appendingPathComponent("ToDelete.swift")
        try "line1\nline2\nline3\n".write(to: trackedFile, atomically: true, encoding: .utf8)
        try "old1\nold2\n".write(to: deletedFile, atomically: true, encoding: .utf8)

        // 初回コミット前（unborn HEAD）: staged + untracked
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["add", "src/Tracked.swift"], workingDirectory: tempDir.path)
        let unbornSummary = await fetchGitChanges(at: tempDir.path)
        #expect(unbornSummary.files.count == 2)
        #expect(unbornSummary.totalAddedLines == 5)
        #expect(unbornSummary.totalRemovedLines == 0)

        // コミット後はクリーンになる
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["add", "."], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["commit", "-q", "-m", "initial"], workingDirectory: tempDir.path)
        let cleanSummary = await fetchGitChanges(at: tempDir.path)
        #expect(cleanSummary.isEmpty)

        // 変更・削除・untracked 追加を作成し、サブディレクトリ（src/）から取得しても絶対パスが正しく解決される
        try "line1\nchanged2\nline3\nadded4\n".write(to: trackedFile, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: deletedFile)
        let untrackedFile = srcDir.appendingPathComponent("New.swift")
        try "new1\nnew2\nnew3\n".write(to: untrackedFile, atomically: true, encoding: .utf8)

        let summary = await fetchGitChanges(at: srcDir.path)
        let byName = Dictionary(uniqueKeysWithValues: summary.files.map { ($0.fileName, $0) })
        #expect(byName["Tracked.swift"]?.addedLines == 2)
        #expect(byName["Tracked.swift"]?.removedLines == 1)
        #expect(byName["Tracked.swift"]?.isNewFile == false)
        #expect(byName["ToDelete.swift"]?.addedLines == 0)
        #expect(byName["ToDelete.swift"]?.removedLines == 2)
        #expect(byName["New.swift"]?.addedLines == 3)
        #expect(byName["New.swift"]?.removedLines == 0)
        #expect(byName["New.swift"]?.isNewFile == true)
        #expect(summary.totalAddedLines == 5)
        #expect(summary.totalRemovedLines == 3)
    }

    @Test func usageFormattingCostAndRelativePathHelpers() {
        let usage = ACPUsage(used: 168_000, size: 1_048_576, cost: ACPCost(amount: 0.24, currency: "USD"))
        #expect(usagePercent(usage) == 16)
        #expect(abs(usageFraction(usage) - (168_000.0 / 1_048_576.0)) < 0.0001)
        #expect(formatTokenCountPair(usage) == "168.0k / 1.0M")

        #expect(usagePercent(ACPUsage(used: 100, size: 0)) == 0)
        #expect(usageFraction(ACPUsage(used: 100, size: 0)) == 0)

        let cachedTurn = ACPPromptUsage(
            inputTokens: 2_293,
            outputTokens: 19,
            thoughtTokens: 17,
            cachedReadTokens: 11_555,
            cachedWriteTokens: 0,
            totalTokens: 13_867
        )
        #expect(promptCacheTokenCounts(cachedTurn)?.cached == 11_555)
        #expect(promptCacheTokenCounts(cachedTurn)?.totalInput == 13_848)
        #expect(promptCacheHitPercent(cachedTurn) == 83)

        let writeAndReadTurn = ACPPromptUsage(
            inputTokens: 1_000,
            outputTokens: 50,
            cachedReadTokens: 8_000,
            cachedWriteTokens: 1_000,
            totalTokens: 10_050
        )
        #expect(promptCacheTokenCounts(writeAndReadTurn)?.totalInput == 10_000)
        #expect(promptCacheHitPercent(writeAndReadTurn) == 80)

        let coldTurn = ACPPromptUsage(
            inputTokens: 13_752,
            outputTokens: 19,
            cachedReadTokens: 0,
            cachedWriteTokens: 0,
            totalTokens: 13_771
        )
        #expect(promptCacheHitPercent(coldTurn) == 0)

        let missingCacheField = ACPPromptUsage(
            inputTokens: 5_000,
            outputTokens: 100,
            totalTokens: 5_100
        )
        #expect(promptCacheTokenCounts(missingCacheField) == nil)
        #expect(promptCacheHitRate(missingCacheField) == nil)
        #expect(promptCacheHitPercent(missingCacheField) == nil)

        let zeroInput = ACPPromptUsage(
            inputTokens: 0,
            outputTokens: 10,
            cachedReadTokens: 0,
            cachedWriteTokens: 0,
            totalTokens: 10
        )
        #expect(promptCacheHitPercent(zeroInput) == nil)

        var session = SessionState(sessionId: "s-cache", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        session = beginPromptMetrics(in: session, sentAt: t0)
        session = finishPromptMetrics(in: session, completedAt: t0.addingTimeInterval(1.0), usage: coldTurn)
        #expect(session.lastPromptUsage == coldTurn)
        session = beginPromptMetrics(in: session, sentAt: t0.addingTimeInterval(2.0))
        session = finishPromptMetrics(in: session, completedAt: t0.addingTimeInterval(3.0), usage: cachedTurn)
        #expect(session.lastPromptUsage == cachedTurn)
        session = beginPromptMetrics(in: session, sentAt: t0.addingTimeInterval(4.0))
        session = finishPromptMetrics(in: session, completedAt: t0.addingTimeInterval(5.0), usage: nil)
        #expect(session.lastPromptUsage == cachedTurn)

        let enUS = Locale(identifier: "en_US")
        #expect(formatSessionCost(ACPCost(amount: 0.24, currency: "USD"), locale: enUS) == "$0.24")
        #expect(formatSessionCost(ACPCost(amount: 0.0042, currency: "USD"), locale: enUS) == "$0.0042")
        #expect(formatSessionCost(ACPCost(amount: 12.5, currency: "credits"), locale: enUS) == "12.5 credits")

        #expect(parseISO8601Date("2026-12-09T12:35:17Z") != nil)
        #expect(parseISO8601Date("2026-12-09T12:35:17.123Z") != nil)
        #expect(parseISO8601Date("not-a-date") == nil)

        #expect(displayRelativePath("/repo/src/App.swift", relativeTo: "/repo") == "src/App.swift")
        #expect(displayRelativePath("/repo/src/App.swift", relativeTo: "/repo/") == "src/App.swift")
        #expect(displayRelativePath("/other/File.swift", relativeTo: "/repo") == "File.swift")

        let uniqueFiles = [
            FileChangeSummary(path: "/repo/src/A.swift", addedLines: 1, removedLines: 0, isNewFile: false),
            FileChangeSummary(path: "/repo/src/B.swift", addedLines: 2, removedLines: 1, isNewFile: false),
        ]
        #expect(displayFileLabel(for: uniqueFiles[0], among: uniqueFiles, cwd: "/repo") == "A.swift")

        let duplicateFiles = [
            FileChangeSummary(path: "/repo/app/View.swift", addedLines: 1, removedLines: 0, isNewFile: false),
            FileChangeSummary(path: "/repo/kit/View.swift", addedLines: 2, removedLines: 1, isNewFile: false),
        ]
        #expect(displayFileLabel(for: duplicateFiles[0], among: duplicateFiles, cwd: "/repo") == "app/View.swift")
        #expect(displayFileLabel(for: duplicateFiles[1], among: duplicateFiles, cwd: "/repo") == "kit/View.swift")
    }

    @Test @MainActor func showSessionRailDefaultsToTrueAndPersistsInUserDefaults() {
        let suiteName = "HypergravityTests.sessionRail.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        #expect(store.showSessionRail == true)

        store.showSessionRail = false
        let reloaded = HypergravityStore(userDefaults: defaults)
        #expect(reloaded.showSessionRail == false)
    }

    @Test func parseToolCallImageContentAndPreserveAcrossStatusOnlyUpdate() {
        let pngBase64 = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let createJSON = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"tool_call","toolCallId":"call_img","name":"read_file","status":"in_progress","kind":"read","title":"Read preview.png","content":[{"type":"content","content":{"type":"image","data":"\(pngBase64)","mimeType":"image/png","uri":"file:///tmp/preview.png"}}]}}}
        """
        let updateJSON = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_img","status":"completed"}}}
        """

        guard case .sessionUpdate(_, let createUpdate) = parseACPMessage(from: Data(createJSON.utf8)),
              case .sessionUpdate(_, let completedUpdate) = parseACPMessage(from: Data(updateJSON.utf8)) else {
            Issue.record("Expected tool_call updates")
            return
        }

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(createUpdate, to: state)
        state = applySessionUpdate(completedUpdate, to: state)

        guard case .toolCall(let toolCall, _) = state.timeline.first else {
            Issue.record("Expected merged toolCall item")
            return
        }
        #expect(toolCall.status == .completed)
        #expect(toolCall.images.count == 1)
        #expect(toolCall.images.first?.mimeType == "image/png")
        #expect(toolCall.images.first?.uri == "file:///tmp/preview.png")
        #expect(toolCall.images.first?.filename == "preview.png")
    }

    @Test func toolCallThumbnailsExtractsImageFilesAndDeduplicates() {
        let readWithLocation = ToolCallState(
            toolCallId: "t-loc",
            name: "read_file",
            title: "Read screenshot",
            kind: "read",
            status: .completed,
            locations: ["/tmp/screen.png", "/tmp/notes.swift"],
            rawInput: nil,
            outputText: "Showing binary file of type image/png"
        )
        #expect(toolCallThumbnails(for: readWithLocation) == [.file(URL(filePath: "/tmp/screen.png"))])

        let readWithInputPath = ToolCallState(
            toolCallId: "t-input",
            name: "read_file",
            title: "File var/folders/.../RenderPreview.png",
            kind: "read",
            status: .completed,
            locations: [],
            rawInput: .object(["Path": .string("/var/folders/tmp/RenderPreview.png")]),
            outputText: "Showing binary file of type image/png"
        )
        #expect(toolCallThumbnails(for: readWithInputPath) == [.file(URL(filePath: "/var/folders/tmp/RenderPreview.png"))])

        let readWithRelativePath = ToolCallState(
            toolCallId: "t-rel",
            name: "read_file",
            title: "Read logo.webp",
            kind: "read",
            status: .completed,
            locations: ["assets/logo.webp"],
            rawInput: nil,
            outputText: nil
        )
        #expect(
            toolCallThumbnails(for: readWithRelativePath, cwd: "/repo")
                == [.file(URL(filePath: "/repo/assets/logo.webp"))]
        )

        let editWithImageLocation = ToolCallState(
            toolCallId: "t-edit",
            name: "edit_file",
            title: "Edit image",
            kind: "edit",
            status: .completed,
            locations: ["/tmp/screen.png"],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallThumbnails(for: editWithImageLocation).isEmpty)

        let failedRead = ToolCallState(
            toolCallId: "t-fail",
            name: "read_file",
            title: "Read missing.png",
            kind: "read",
            status: .failed,
            locations: ["/tmp/missing.png"],
            rawInput: nil,
            outputText: "Not found"
        )
        #expect(toolCallThumbnails(for: failedRead).isEmpty)

        let inlineImage = ACPImageContent(
            id: "img-1",
            data: Data([1, 2, 3]),
            mimeType: "image/png",
            uri: "file:///tmp/screen.png",
            filename: "screen.png"
        )
        let readWithInlineAndSameLocation = ToolCallState(
            toolCallId: "t-both",
            name: "read_file",
            title: "Read screen.png",
            kind: "read",
            status: .completed,
            locations: ["/tmp/screen.png"],
            images: [inlineImage],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallThumbnails(for: readWithInlineAndSameLocation) == [.inline(inlineImage)])

        let grouped = toolCallGroupThumbnails(for: [readWithLocation, readWithInputPath, readWithLocation])
        #expect(grouped == [
            .file(URL(filePath: "/tmp/screen.png")),
            .file(URL(filePath: "/var/folders/tmp/RenderPreview.png")),
        ])

        #expect(thumbnailDisplaySize(for: CGSize(width: 320, height: 200)) == CGSize(width: 192, height: 120))
        #expect(thumbnailDisplaySize(for: CGSize(width: 1920, height: 1080)) == CGSize(width: 200, height: 113))
        #expect(thumbnailDisplaySize(for: CGSize(width: 64, height: 64)) == CGSize(width: 64, height: 64))
    }

    @Test func toolCallCandidateImageFileURLsAndResolvedImagePaths() {
        let readNonImageExt = ToolCallState(
            toolCallId: "t-img-ext",
            name: "read_file",
            title: "Read cover.img",
            kind: "read",
            status: .completed,
            locations: ["/tmp/cover.img", "/tmp/screen.png", "/tmp/noext"],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallCandidateImageFileURLs(for: readNonImageExt) == [
            URL(filePath: "/tmp/cover.img"),
            URL(filePath: "/tmp/noext"),
        ])

        // 事前に画像と判定されたパスを渡すと元の順序を保ってサムネイルに含まれる
        let resolved: Set<String> = [URL(filePath: "/tmp/cover.img").standardizedFileURL.path]
        #expect(toolCallThumbnails(for: readNonImageExt, resolvedImagePaths: resolved) == [
            .file(URL(filePath: "/tmp/cover.img")),
            .file(URL(filePath: "/tmp/screen.png")),
        ])

        // グループでも重複排除され、インライン画像と同一パスは除外される
        let inlineCover = ACPImageContent(
            id: "inline-cover",
            data: Data([1, 2, 3]),
            mimeType: "image/jpeg",
            uri: "file:///tmp/cover.img",
            filename: "cover.img"
        )
        let readWithInline = ToolCallState(
            toolCallId: "t-inline",
            name: "read_file",
            title: "Read inline",
            kind: "read",
            status: .completed,
            locations: ["/tmp/cover.img"],
            images: [inlineCover],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallGroupCandidateImageFileURLs(for: [readNonImageExt, readWithInline]) == [
            URL(filePath: "/tmp/noext"),
        ])

        let editImg = ToolCallState(
            toolCallId: "t-edit-img",
            name: "edit_file",
            title: "Edit cover.img",
            kind: "edit",
            status: .completed,
            locations: ["/tmp/cover.img"],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallCandidateImageFileURLs(for: editImg).isEmpty)

        let failedImg = ToolCallState(
            toolCallId: "t-failed-img",
            name: "read_file",
            title: "Read cover.img",
            kind: "read",
            status: .failed,
            locations: ["/tmp/cover.img"],
            rawInput: nil,
            outputText: nil
        )
        #expect(toolCallCandidateImageFileURLs(for: failedImg).isEmpty)
    }

    @Test func loadLocalThumbnailImageReturnsNilForMissingFileOrDirectoryAndLoadsExistingImage() throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-missing-\(UUID().uuidString).png")
        #expect(loadLocalThumbnailImage(from: missingURL) == nil)
        #expect(loadLocalThumbnailImage(from: FileManager.default.temporaryDirectory) == nil)

        let existingURL = try makeTemporaryPNG(prefix: "hypergravity-existing")
        defer { try? FileManager.default.removeItem(at: existingURL) }

        let loaded = loadLocalThumbnailImage(from: existingURL)
        #expect(loaded != nil)
        #expect(loaded?.size == NSSize(width: 1, height: 1))

        // 拡張子が .img や拡張子なしでも中身が画像ならデコードできる
        let imgExtensionURL = try makeTemporaryPNG(prefix: "hypergravity-img-ext", fileExtension: "img")
        defer { try? FileManager.default.removeItem(at: imgExtensionURL) }
        #expect(loadLocalThumbnailImage(from: imgExtensionURL)?.size == NSSize(width: 1, height: 1))

        let noExtensionURL = try makeTemporaryPNG(prefix: "hypergravity-no-ext", fileExtension: nil)
        defer { try? FileManager.default.removeItem(at: noExtensionURL) }
        #expect(loadLocalThumbnailImage(from: noExtensionURL)?.size == NSSize(width: 1, height: 1))

        // テキストや PDF は画像として扱わない
        let textURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-text-\(UUID().uuidString).txt")
        try "hello".write(to: textURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: textURL) }
        #expect(loadLocalThumbnailImage(from: textURL) == nil)

        let pdfURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-doc-\(UUID().uuidString).pdf")
        let minimalPDF = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 1/Kids[3 0 R]>>endobj\n3 0 obj<</Type/Page/MediaBox[0 0 100 100]/Parent 2 0 R>>endobj\nxref\n0 4\n0000000000 65535 f \n0000000009 00000 n \n0000000052 00000 n \n0000000101 00000 n \ntrailer<</Size 4/Root 1 0 R>>\nstartxref\n169\n%%EOF\n"
        try minimalPDF.write(to: pdfURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: pdfURL) }
        #expect(loadLocalThumbnailImage(from: pdfURL) == nil)
    }

    @Test @MainActor func toolCallCardViewProbesNonImageExtensionFileAndDisplaysThumbnail() async throws {
        let imgURL = try makeTemporaryPNG(prefix: "hypergravity-card-img", fileExtension: "img")
        defer { try? FileManager.default.removeItem(at: imgURL) }

        let textURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-card-text-\(UUID().uuidString).txt")
        try "not an image".write(to: textURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: textURL) }

        let toolCall = ToolCallState(
            toolCallId: "t-card-probe",
            name: "read_file",
            title: "Read cover.img",
            kind: "read",
            status: .completed,
            locations: [imgURL.path, textURL.path],
            rawInput: nil,
            outputText: nil
        )

        let hostingView = NSHostingView(
            rootView: ToolCallCardView(toolCall: toolCall, timestamp: nil)
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let deadline = ContinuousClock.now + .seconds(5)
        while LocalImageCache.toolCallThumbnail.cachedImage(for: imgURL) == nil
            || !LocalImageCache.toolCallThumbnail.isKnownFailure(for: textURL) {
            guard ContinuousClock.now < deadline else { break }
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(LocalImageCache.toolCallThumbnail.cachedImage(for: imgURL) != nil)
        #expect(LocalImageCache.toolCallThumbnail.cachedImage(for: textURL) == nil)
        #expect(LocalImageCache.toolCallThumbnail.isKnownFailure(for: textURL))
    }

    @Test @MainActor func toolCallThumbnailViewLoadsUncachedLocalImageFile() async throws {
        let imageURL = try makeTemporaryPNG(prefix: "hypergravity-thumb-view")
        defer { try? FileManager.default.removeItem(at: imageURL) }

        let hostingView = NSHostingView(
            rootView: ToolCallThumbnailView(thumbnail: .file(imageURL), onPreview: {})
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let deadline = ContinuousClock.now + .seconds(5)
        while hostingView.fittingSize.width == 0 || hostingView.fittingSize.height == 0 {
            guard ContinuousClock.now < deadline else { break }
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(hostingView.fittingSize.width >= 1)
        #expect(hostingView.fittingSize.height >= 1)
    }

    @Test func parseUnifiedDiffHandlesHunksAdditionsDeletionsMetadataAndTruncation() {
        let diff = """
        diff --git a/src/A.swift b/src/A.swift
        index 1111111..2222222 100644
        --- a/src/A.swift
        +++ b/src/A.swift
        @@ -10,3 +10,4 @@ func greet() {
             let a = 1
        -    let b = 2
        +    let b = 3
        +    let c = 4
        \\ No newline at end of file
        """

        let parsed = parseUnifiedDiff(diff)
        #expect(parsed == .lines([
            FileDiffLine(id: 0, kind: .hunkHeader, oldLineNumber: nil, newLineNumber: nil, text: "@@ -10,3 +10,4 @@ func greet() {"),
            FileDiffLine(id: 1, kind: .context, oldLineNumber: 10, newLineNumber: 10, text: "    let a = 1"),
            FileDiffLine(id: 2, kind: .deletion, oldLineNumber: 11, newLineNumber: nil, text: "    let b = 2"),
            FileDiffLine(id: 3, kind: .addition, oldLineNumber: nil, newLineNumber: 11, text: "    let b = 3"),
            FileDiffLine(id: 4, kind: .addition, oldLineNumber: nil, newLineNumber: 12, text: "    let c = 4"),
            FileDiffLine(id: 5, kind: .metadata, oldLineNumber: nil, newLineNumber: nil, text: "\\ No newline at end of file"),
        ], isTruncated: false))

        let truncated = parseUnifiedDiff(diff, maxLines: 3)
        if case .lines(let lines, let isTruncated) = truncated {
            #expect(lines.count == 3)
            #expect(isTruncated == true)
        } else {
            Issue.record("Expected truncated lines")
        }

        let binaryDiff = """
        diff --git a/logo.png b/logo.png
        Binary files a/logo.png and b/logo.png differ
        """
        #expect(parseUnifiedDiff(binaryDiff) == .binary)
        #expect(parseUnifiedDiff("") == .empty)
    }

    @Test func buildAddedFileDiffPreviewHandlesTextEmptyBinaryAndTruncation() {
        #expect(buildAddedFileDiffPreview(from: Data()) == .empty)
        #expect(buildAddedFileDiffPreview(from: Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A])) == .binary)

        let textData = Data("first\nsecond\nthird\n".utf8)
        #expect(buildAddedFileDiffPreview(from: textData) == .lines([
            FileDiffLine(id: 0, kind: .addition, oldLineNumber: nil, newLineNumber: 1, text: "first"),
            FileDiffLine(id: 1, kind: .addition, oldLineNumber: nil, newLineNumber: 2, text: "second"),
            FileDiffLine(id: 2, kind: .addition, oldLineNumber: nil, newLineNumber: 3, text: "third"),
        ], isTruncated: false))

        let truncated = buildAddedFileDiffPreview(from: textData, maxLines: 2)
        #expect(truncated == .lines([
            FileDiffLine(id: 0, kind: .addition, oldLineNumber: nil, newLineNumber: 1, text: "first"),
            FileDiffLine(id: 1, kind: .addition, oldLineNumber: nil, newLineNumber: 2, text: "second"),
        ], isTruncated: true))
    }

    @Test func fetchGitFileDiffReadsModifiedDeletedUntrackedBinaryAndUnbornHeadFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravityGitFileDiffTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["init", "-q"], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["config", "user.email", "test@example.com"], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["config", "user.name", "Test"], workingDirectory: tempDir.path)

        let trackedFile = tempDir.appendingPathComponent("Tracked.swift")
        let deletedFile = tempDir.appendingPathComponent("ToDelete.swift")
        try "line1\nline2\n".write(to: trackedFile, atomically: true, encoding: .utf8)
        try "old1\n".write(to: deletedFile, atomically: true, encoding: .utf8)

        // 初回コミット前（unborn HEAD）: staged ファイルの差分が取得できる
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["add", "Tracked.swift"], workingDirectory: tempDir.path)
        let unbornChanges = await fetchGitChanges(at: tempDir.path)
        let unbornTracked = try #require(unbornChanges.files.first(where: { $0.fileName == "Tracked.swift" }))
        let unbornDiff = await fetchGitFileDiff(for: unbornTracked, at: tempDir.path)
        if case .lines(let lines, _) = unbornDiff {
            #expect(lines.contains(where: { $0.kind == .addition && $0.text == "line1" }))
            #expect(lines.contains(where: { $0.kind == .addition && $0.text == "line2" }))
        } else {
            Issue.record("Expected diff lines for unborn HEAD staged file")
        }

        // コミット後
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["add", "."], workingDirectory: tempDir.path)
        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["commit", "-q", "-m", "initial"], workingDirectory: tempDir.path)

        // 変更・削除・未追跡テキスト・未追跡バイナリを作成
        try "line1\nline2-edited\nline3\n".write(to: trackedFile, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: deletedFile)
        let untrackedText = tempDir.appendingPathComponent("Added.swift")
        try "hello\nworld\n".write(to: untrackedText, atomically: true, encoding: .utf8)
        let untrackedBinary = tempDir.appendingPathComponent("image.bin")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]).write(to: untrackedBinary)

        let summary = await fetchGitChanges(at: tempDir.path)
        let byName = Dictionary(uniqueKeysWithValues: summary.files.map { ($0.fileName, $0) })

        let trackedSummary = try #require(byName["Tracked.swift"])
        if case .lines(let lines, _) = await fetchGitFileDiff(for: trackedSummary, at: tempDir.path) {
            #expect(lines.contains(where: { $0.kind == .deletion && $0.text == "line2" }))
            #expect(lines.contains(where: { $0.kind == .addition && $0.text == "line2-edited" }))
            #expect(lines.contains(where: { $0.kind == .addition && $0.text == "line3" }))
        } else {
            Issue.record("Expected modified file diff lines")
        }

        let deletedSummary = try #require(byName["ToDelete.swift"])
        if case .lines(let lines, _) = await fetchGitFileDiff(for: deletedSummary, at: tempDir.path) {
            #expect(lines.contains(where: { $0.kind == .deletion && $0.text == "old1" }))
        } else {
            Issue.record("Expected deleted file diff lines")
        }

        let untrackedTextSummary = try #require(byName["Added.swift"])
        #expect(untrackedTextSummary.isUntracked == true)
        if case .lines(let lines, _) = await fetchGitFileDiff(for: untrackedTextSummary, at: tempDir.path) {
            #expect(lines.map(\.text) == ["hello", "world"])
            #expect(lines.allSatisfy { $0.kind == .addition })
        } else {
            Issue.record("Expected untracked text file lines")
        }

        let untrackedBinarySummary = try #require(byName["image.bin"])
        #expect(await fetchGitFileDiff(for: untrackedBinarySummary, at: tempDir.path) == .binary)
    }

    private func makeTemporaryPNG(prefix: String, fileExtension: String? = "png") throws -> URL {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        let suffix = fileExtension.map { ".\($0)" } ?? ""
        let url = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)\(suffix)")
        try pngData.write(to: url)
        return url
    }
}
