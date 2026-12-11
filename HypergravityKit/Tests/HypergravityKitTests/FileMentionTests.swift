import AppKit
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

    @Test func fileMentionIndexMatchesSingleCharUnicodeAndPathFallbackAccurately() {
        let paths = [
            "README.md",
            "Sources/App.swift",
            "Sources/日本語ファイル.swift",
            "docs/仕様書/設計メモ.md",
            "packages/core/src/alpha.ts",
            "packages/feature/area/detail.swift",
        ]
        let index = FileMentionIndex(paths: paths)

        // 1文字クエリ（m == 1 高速パス）
        let singleChar = index.matchCandidates(query: "a", limit: 10)
        #expect(singleChar.first?.fileName == "App.swift")
        #expect(singleChar.first?.fileNameMatchedIndices == [0])

        // 非 ASCII ファイル名・クエリ
        let unicodeName = index.matchCandidates(query: "日本語", limit: 10)
        #expect(unicodeName.map(\.relativePath) == ["Sources/日本語ファイル.swift"])
        #expect(unicodeName[0].fileNameMatchedIndices == [0, 1, 2])
        #expect(unicodeName[0].directoryMatchedIndices.isEmpty)

        // 非 ASCII ディレクトリ＋ファイル名パス検索
        let unicodePath = index.matchCandidates(query: "仕様/設計", limit: 10)
        #expect(unicodePath.map(\.relativePath) == ["docs/仕様書/設計メモ.md"])
        #expect(!unicodePath[0].directoryMatchedIndices.isEmpty)
        #expect(!unicodePath[0].fileNameMatchedIndices.isEmpty)

        // ファイル名一致が limit 未満のときはパス全体一致も結果に含まれる
        let pathFallback = index.matchCandidates(query: "areadetail", limit: 10)
        #expect(pathFallback.map(\.relativePath) == ["packages/feature/area/detail.swift"])
        #expect(!pathFallback[0].directoryMatchedIndices.isEmpty)
        #expect(!pathFallback[0].fileNameMatchedIndices.isEmpty)

        // defaultLimit を超える空クエリ limit でも順序が保たれる
        let smallDefaultIndex = FileMentionIndex(paths: paths, defaultLimit: 2)
        let allEmpty = smallDefaultIndex.matchCandidates(query: "", limit: 10)
        #expect(allEmpty.count == paths.count)
        #expect(allEmpty.first?.relativePath == "README.md")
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

    @Test func fileMentionPickerKeyActionHandlesArrowKeysWithSystemModifierFlags() {
        // macOS の矢印キーは常に .numericPad と .function が付与される
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        #expect(
            fileMentionPickerKeyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags)
                == .moveDown
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 126, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags)
                == .moveUp
        )

        // Caps Lock 有効時やテンキー Enter (.numericPad) でも動作する
        #expect(
            fileMentionPickerKeyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: [arrowFlags, .capsLock])
                == .moveDown
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 76, charactersIgnoringModifiers: "\r", modifierFlags: .numericPad)
                == .confirm
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 36, charactersIgnoringModifiers: "\r", modifierFlags: [])
                == .confirm
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 48, charactersIgnoringModifiers: "\t", modifierFlags: [])
                == .confirm
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 53, charactersIgnoringModifiers: nil, modifierFlags: [])
                == .dismiss
        )

        // Control+N / Control+P
        #expect(
            fileMentionPickerKeyAction(keyCode: 45, charactersIgnoringModifiers: "n", modifierFlags: .control)
                == .moveDown
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 35, charactersIgnoringModifiers: "p", modifierFlags: [.control, .capsLock])
                == .moveUp
        )

        // Shift / Option / Command を伴う矢印キーはピッカー操作として奪わない
        #expect(
            fileMentionPickerKeyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: [arrowFlags, .shift])
                == nil
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 126, charactersIgnoringModifiers: nil, modifierFlags: [arrowFlags, .command])
                == nil
        )
        #expect(
            fileMentionPickerKeyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: [arrowFlags, .option])
                == nil
        )
    }

    @Test func activeFileMentionHandlesStaleUTF16CursorWithoutCrashing() {
        // クラッシュ 1 の再現: 日本語入力・削除等で text が短くなった直後に、
        // 古い文字列由来の UTF-16 String.Index（raw offset が UTF-16 長超え・UTF-8 長以下）が渡されるケース。
        let nativeText = "あいう" // UTF-8: 9 bytes, UTF-16: 3 units
        let olderNSText = NSString(string: "あいうえお") as String // UTF-16: 5 units
        let staleUTF16Cursor = olderNSText.endIndex

        #expect(normalizedStringIndex(staleUTF16Cursor, in: nativeText) == nil)
        #expect(activeFileMention(in: nativeText, cursor: staleUTF16Cursor) == nil)

        // 末尾に @ があるテキストでもクラッシュせず末尾フォールバックで検出できる
        let nativeMentionText = "あいう @foo"
        let longerNSText = NSString(string: "あいう @foo もっと長い文章") as String
        let staleMentionCursor = longerNSText.index(longerNSText.startIndex, offsetBy: 12)
        #expect(normalizedStringIndex(staleMentionCursor, in: nativeMentionText) == nil)
        #expect(activeFileMention(in: nativeMentionText, cursor: staleMentionCursor)?.query == "foo")
    }

    @Test func activeFileMentionHandlesUTF16CursorMovingLeftAcrossMultibyteText() throws {
        // クラッシュ 2 の再現: 日本語の後ろに @file.swift を挿入した後、
        // AppKit (NSTextView) 由来の UTF-16 String.Index でキャレットを左へ移動するケース。
        let nativeText = "あいう @file.swift "
        let nsText = NSString(string: nativeText) as String

        // "@" の直後（UTF-16 offset 5）: 正規化前だと queryStart(UTF-8) > endIndex(UTF-16) でクラッシュしていた
        let utf16AfterAt = nsText.index(nsText.startIndex, offsetBy: 5)
        let mentionAtBare = try #require(activeFileMention(in: nativeText, cursor: utf16AfterAt))
        #expect(mentionAtBare.query == "")
        #expect(String(nativeText[mentionAtBare.range]) == "@")

        // 末尾から先頭まで全ての UTF-16 カーソル位置を左移動してもクラッシュせず、期待通りのクエリを返す
        var queriesByUTF16Offset: [Int: String] = [:]
        for offset in (0...nsText.utf16.count).reversed() {
            let utf16Cursor = nsText.utf16.index(nsText.utf16.startIndex, offsetBy: offset)
            if let mention = activeFileMention(in: nativeText, cursor: utf16Cursor) {
                queriesByUTF16Offset[offset] = mention.query
                // 返された range は nativeText で安全にスライス・置換できること
                #expect(String(nativeText[mention.range]) == "@\(mention.query)")
            }
        }
        #expect(queriesByUTF16Offset[5] == "")
        #expect(queriesByUTF16Offset[9] == "file")
        #expect(queriesByUTF16Offset[15] == "file.swift")
        #expect(queriesByUTF16Offset[16] == nil) // 末尾スペース後
        #expect(queriesByUTF16Offset[4] == nil) // "@" の直前
    }

    @Test func normalizedStringIndexHandlesUnicodeBoundariesAndCrossEncodings() {
        // 空文字
        let empty = ""
        let nonEmptyNS = NSString(string: "あいう") as String
        #expect(normalizedStringIndex(nonEmptyNS.startIndex, in: empty) == empty.startIndex)
        #expect(normalizedStringIndex(nonEmptyNS.endIndex, in: empty) == nil)

        // マルチバイト UTF-8 の途中バイトは拒否される
        let nativeJP = "あいう"
        let otherNative = "aあいう"
        let midUTF8 = otherNative.index(after: otherNative.startIndex) // 1[utf8]
        #expect(normalizedStringIndex(midUTF8, in: nativeJP) == nil)

        // サロゲートペア（絵文字）の途中 UTF-16 コード単位は拒否される
        let emojiNative = "😀@test"
        let emojiNS = NSString(string: emojiNative) as String
        let midSurrogate = emojiNS.utf16.index(after: emojiNS.utf16.startIndex)
        #expect(normalizedStringIndex(midSurrogate, in: emojiNative) == nil)

        // 結合文字の途中は拒否される
        let combiningNative = "e\u{0301}@test"
        let combiningNS = NSString(string: combiningNative) as String
        let midCombining = combiningNS.utf16.index(after: combiningNS.utf16.startIndex)
        #expect(normalizedStringIndex(midCombining, in: combiningNative) == nil)

        // foreign UTF-16 文字列に native UTF-8 インデックスを渡しても安全に変換される
        let jpNative = "あいう @file.swift"
        let jpNS = NSString(string: jpNative) as String
        let normalizedEnd = normalizedStringIndex(jpNative.endIndex, in: jpNS)
        #expect(normalizedEnd == jpNS.endIndex)
    }
}
