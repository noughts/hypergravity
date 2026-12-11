import Foundation
import Testing
@testable import HypergravityKit

@Suite("FileMentionTests")
struct FileMentionTests {
    @Test func activeFileMentionDetectsValidTriggersAndIgnoresEmails() {
        let bare = activeFileMention(in: "@")
        #expect(bare?.query == "")

        let atStart = activeFileMention(in: "@areadetai")
        #expect(atStart?.query == "areadetai")

        let afterSpace = activeFileMention(in: "Please review @ContentView")
        #expect(afterSpace?.query == "ContentView")

        let afterNewline = activeFileMention(in: "Line 1\n@README")
        #expect(afterNewline?.query == "README")

        // メールアドレスや単語途中の @ には反応しない
        #expect(activeFileMention(in: "user@example.com") == nil)
        #expect(activeFileMention(in: "email: foo@bar") == nil)

        // スペースで閉じたトークンには反応しない
        #expect(activeFileMention(in: "@ContentView.swift ") == nil)
    }

    @Test func activeFileMentionRespectsMidTextCursor() {
        let text = "Check @area and explain it"
        let cursor = text.index(text.startIndex, offsetBy: 11) // right after "@area"
        let mention = activeFileMention(in: text, cursor: cursor)
        #expect(mention?.query == "area")
        #expect(mention.map { String(text[$0.range]) } == "@area")
    }

    @Test func applyingFileMentionReplacesTokenAndManagesTrailingSpace() {
        let text1 = "Check @area"
        let mention1 = try! #require(activeFileMention(in: text1))
        let replaced1 = applyingFileMention(
            "ios/UGCMap/Views/Spots/AreaDetailView.swift",
            replacing: mention1,
            in: text1
        )
        #expect(replaced1.text == "Check @ios/UGCMap/Views/Spots/AreaDetailView.swift ")
        #expect(replaced1.cursorOffset == replaced1.text.count)

        // 直後にすでに空白がある場合は二重スペースにしない
        let text2 = "Check @area please"
        let cursor2 = text2.index(text2.startIndex, offsetBy: 11)
        let mention2 = try! #require(activeFileMention(in: text2, cursor: cursor2))
        let replaced2 = applyingFileMention("Sources/Area.swift", replacing: mention2, in: text2)
        #expect(replaced2.text == "Check @Sources/Area.swift please")
        #expect(replaced2.cursorOffset == "Check @Sources/Area.swift".count)

        // 空白を含むパスはクォートする
        let text3 = "@hello"
        let mention3 = try! #require(activeFileMention(in: text3))
        let replaced3 = applyingFileMention("My Docs/hello world.md", replacing: mention3, in: text3)
        #expect(replaced3.text == "@\"My Docs/hello world.md\" ")
    }

    @Test func matchFileMentionCandidatesRanksFilenameMatchesAndHighlightsIndices() {
        let paths = [
            "android/spec/features/spot-detail-content/state-compare.md",
            "ios/UGCMap/Views/Spots/AreaDetailView.swift",
            "ios/UGCMap/Views/Spots/AreaDetailNavigation.swift",
            "android/app/src/main/java/com/smartnews/wander/feature/media/AreaDetailSections.kt",
            "README.md",
        ]

        let results = matchFileMentionCandidates(query: "areadetai", paths: paths)
        #expect(results.count == 4) // README.md does not match
        #expect(results[0].fileName == "AreaDetailView.swift")
        #expect(results[0].directoryPath == "ios/UGCMap/Views/Spots")
        #expect(results[0].fileNameMatchedIndices == [0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(results[0].directoryMatchedIndices.isEmpty)

        // ファイル名一致がパス一致より上位に来る
        let lastMatch = try! #require(results.last)
        #expect(lastMatch.fileName == "state-compare.md")
    }

    @Test func matchFileMentionCandidatesHandlesEmptyQueryAndPathQuery() {
        let paths = [
            "a/b/c/deep.swift",
            "README.md",
            "Sources/App.swift",
        ]

        let emptyResults = matchFileMentionCandidates(query: "", paths: paths, limit: 2)
        #expect(emptyResults.map(\.relativePath) == ["README.md", "Sources/App.swift"])

        let slashResults = matchFileMentionCandidates(query: "src/app", paths: paths)
        #expect(slashResults.map(\.relativePath) == ["Sources/App.swift"])
        #expect(!slashResults[0].directoryMatchedIndices.isEmpty)
        #expect(!slashResults[0].fileNameMatchedIndices.isEmpty)
    }

    @Test func parseGitLsFilesZDeduplicatesAndHandlesUnicode() {
        let raw = "README.md\0Sources/日本語ファイル.swift\0README.md\0My Folder/a b.txt\0"
        let parsed = parseGitLsFilesZ(raw)
        #expect(parsed == ["README.md", "Sources/日本語ファイル.swift", "My Folder/a b.txt"])
    }

    @Test func listWorkspaceFilesRespectsGitignoreInGitRepo() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravityFileMentionGit.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try await runProcess(executablePath: "/usr/bin/git", arguments: ["-C", tempDir.path, "init"])
        try "ignored.log\n".write(to: tempDir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "hello".write(to: tempDir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "secret".write(to: tempDir.appendingPathComponent("ignored.log"), atomically: true, encoding: .utf8)

        let subDir = tempDir.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "struct Foo {}".write(to: subDir.appendingPathComponent("Foo.swift"), atomically: true, encoding: .utf8)

        let files = await listWorkspaceFiles(in: tempDir.path)
        #expect(files.contains("README.md"))
        #expect(files.contains("Sources/Foo.swift"))
        #expect(!files.contains("ignored.log"))
    }

    @Test func listWorkspaceFilesFallsBackToDirectoryWalkOutsideGitRepo() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravityFileMentionPlain.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try "hi".write(to: tempDir.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        let nodeModules = tempDir.appendingPathComponent("node_modules/pkg")
        try FileManager.default.createDirectory(at: nodeModules, withIntermediateDirectories: true)
        try "module.exports = {}".write(to: nodeModules.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let files = await listWorkspaceFiles(in: tempDir.path)
        #expect(files == ["notes.md"])
    }
}
