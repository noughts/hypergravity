import AppKit
import Foundation
import Testing
import Translation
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

    @Test func splitMarkdownBlocksParsesIndentedCodeFenceInsideList() {
        let md = """
        - **Guided Generation**
          - 自由文をパースする必要がなく、Swift の構造体でそのまま候補配列を受け取れます。
          ```swift
          import FoundationModels

          @Generable
          struct SuggestedPrompts {
              var suggestions: [String]
          }
          ```
          - 次の項目
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .list([
                MarkdownListItem(marker: .bullet, depth: 0, text: "**Guided Generation**"),
                MarkdownListItem(marker: .bullet, depth: 1, text: "自由文をパースする必要がなく、Swift の構造体でそのまま候補配列を受け取れます。")
            ]),
            .code(language: "swift", content: """
            import FoundationModels

            @Generable
            struct SuggestedPrompts {
                var suggestions: [String]
            }
            """),
            .list([
                MarkdownListItem(marker: .bullet, depth: 0, text: "次の項目")
            ])
        ])
    }

    @Test func splitMarkdownBlocksParsesExtendedCodeFences() {
        let md = """
        ````markdown
        ```swift
        let x = 1
        ```
        ````

          ~~~bash
          echo "hi"
          ~~~

        ```inline```
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .code(language: "markdown", content: "```swift\nlet x = 1\n```"),
            .code(language: "bash", content: "echo \"hi\""),
            .prose("```inline```")
        ])
    }

    @Test func splitMarkdownBlocksParsesGFMTablesWithAlignmentsAndInlinePipes() {
        let md = """
        取りうる選択肢
        | 案 | 内容 | メリット | デメリット |
        |:---|:---:|---:|---|
        | A. `agy conversations clean` で削除 | `a | b` | a \\| b | 完全削除 |
        | B. 非表示リスト | ローカル保存 | 復元可能 |
        補足テキスト
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .prose("取りうる選択肢"),
            .table(MarkdownTable(
                headers: ["案", "内容", "メリット", "デメリット"],
                alignments: [.leading, .center, .trailing, .leading],
                rows: [
                    ["A. `agy conversations clean` で削除", "`a | b`", "a | b", "完全削除"],
                    ["B. 非表示リスト", "ローカル保存", "復元可能", ""]
                ]
            )),
            .prose("補足テキスト")
        ])
    }

    @Test func splitMarkdownBlocksParsesTablesWithoutOuterPipesAndIgnoresNonTables() {
        let md = """
        Col 1 | Col 2
        --- | ---:
        Left | Right

        Title
        ---
        ```markdown
        | a | b |
        |---|---|
        | 1 | 2 |
        ```
        | mismatched | columns |
        |---|
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .table(MarkdownTable(
                headers: ["Col 1", "Col 2"],
                alignments: [.leading, .trailing],
                rows: [["Left", "Right"]]
            )),
            .prose("Title"),
            .thematicBreak,
            .code(language: "markdown", content: "| a | b |\n|---|---|\n| 1 | 2 |"),
            .prose("| mismatched | columns |\n|---|")
        ])
    }

    @Test func splitMarkdownBlocksParsesStandaloneImageLines() {
        let md = """
        撮影しました。

        ![Sim 1 Screenshot](file:///var/folders/T/Capture%20Sim%201-screenshot.png)
        ![](/tmp/shot.png)
        ![remote](https://example.com/a.png)
        本文中の ![inline](file:///a.png) は画像にしない
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .prose("撮影しました。"),
            .image(alt: "Sim 1 Screenshot", url: URL(string: "file:///var/folders/T/Capture%20Sim%201-screenshot.png")!),
            .image(alt: "", url: URL(filePath: "/tmp/shot.png")),
            .prose("![remote](https://example.com/a.png)\n本文中の ![inline](file:///a.png) は画像にしない")
        ])
    }

    @Test func splitMarkdownBlocksParsesBulletAndOrderedListsWithNestingAndContinuations() {
        let md = """
        主な課題:
        - 冷蔵庫は熱を排出します。
        - ワンルームでは溶かしても
        部屋が暖まります。
          * 入れ子の **項目**

        - 空行を挟んだ項目
        1. 番号付き
        10) 原文の番号を保つ

        続きの段落
        *強調* と **太字** はリストにしない
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .prose("主な課題:"),
            .list([
                MarkdownListItem(marker: .bullet, depth: 0, text: "冷蔵庫は熱を排出します。"),
                MarkdownListItem(marker: .bullet, depth: 0, text: "ワンルームでは溶かしても\n部屋が暖まります。"),
                MarkdownListItem(marker: .bullet, depth: 1, text: "入れ子の **項目**"),
                MarkdownListItem(marker: .bullet, depth: 0, text: "空行を挟んだ項目")
            ]),
            .list([
                MarkdownListItem(marker: .ordered("1."), depth: 0, text: "番号付き"),
                MarkdownListItem(marker: .ordered("10)"), depth: 0, text: "原文の番号を保つ")
            ]),
            .prose("続きの段落\n*強調* と **太字** はリストにしない")
        ])
    }

    @Test func splitMarkdownBlocksEndsListAtOtherBlocks() {
        let md = """
        - 項目
        ---
        - 次のリスト
        ## 見出し
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .list([MarkdownListItem(marker: .bullet, depth: 0, text: "項目")]),
            .thematicBreak,
            .list([MarkdownListItem(marker: .bullet, depth: 0, text: "次のリスト")]),
            .heading(level: 2, text: "見出し")
        ])
    }

    @Test func applyingUnparsedStrongEmphasisBoldsDelimitersNextToCJKPunctuation() throws {
        let source = "力はなく、**「顔\nの近くだけ」レベル（同等）**にとどまります。`a**b**c` と **通常の太字** と ** 空白 ** はそのまま"
        let parsed = try AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
        let result = applyingUnparsedStrongEmphasis(parsed)

        #expect(String(result.characters)
            == "力はなく、「顔\nの近くだけ」レベル（同等）にとどまります。a**b**c と 通常の太字 と ** 空白 ** はそのまま")
        let boldText = result.runs
            .filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
            .map { String(result[$0.range].characters) }
        #expect(boldText == ["「顔\nの近くだけ」レベル（同等）", "通常の太字"])
    }

    @Test func applyingUnparsedStrongEmphasisDoesNotPairAcrossBlankLines() throws {
        let source = "（前）**の段落\n\n次の段落（後）**です"
        let parsed = try AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
        #expect(String(applyingUnparsedStrongEmphasis(parsed).characters) == source)
    }

    @Test func containsInlineCodeDetectsCodeRunsOnly() {
        #expect(containsInlineCode(inlineMarkdown("plain text **bold** [link](https://example.com)")) == false)
        #expect(containsInlineCode(inlineMarkdown("use `TimelineScrollView` here")) == true)
        #expect(containsInlineCode(inlineMarkdown("bold **`@Generable`** code")) == true)
    }

    @Test func inlineCodeBackgroundRectAccountsForPaddingAndTrailingKern() {
        let raw = CGRect(x: 20, y: 10, width: 50, height: 14)

        let withoutKern = inlineCodeBackgroundRect(
            for: raw,
            horizontalPadding: 4,
            verticalPadding: 1,
            trailingKern: 0,
            outerSpacing: 1.5
        )
        #expect(withoutKern == CGRect(x: 16, y: 9, width: 58, height: 16))

        // trailingKern があるときは raw.maxX がすでに余白を含んでいるため outerSpacing 分だけ引く
        let withKern = inlineCodeBackgroundRect(
            for: raw,
            horizontalPadding: 4,
            verticalPadding: 1,
            trailingKern: 5.5,
            outerSpacing: 1.5
        )
        #expect(withKern == CGRect(x: 16, y: 9, width: 52.5, height: 16))
    }

    @Test func makeInlineCodeNSAttributedStringMarksCodeAndPreservesPlainText() {
        let source = "Use `foo`, **`baz`**, and [bar](https://example.com) now"
        let ns = makeInlineCodeNSAttributedString(
            from: inlineMarkdown(source),
            horizontalPadding: 4,
            outerSpacing: 1.5
        )

        // コピーされる文字列に余計な空白が挿入されないこと
        #expect(ns.string == "Use foo, baz, and bar now")

        let nsString = ns.string as NSString
        let fooRange = nsString.range(of: "foo")
        let bazRange = nsString.range(of: "baz")
        let barRange = nsString.range(of: "bar")

        #expect(ns.attribute(.inlineCode, at: fooRange.location, effectiveRange: nil) as? Bool == true)
        #expect(ns.attribute(.inlineCode, at: bazRange.location, effectiveRange: nil) as? Bool == true)
        #expect(ns.attribute(.inlineCode, at: 0, effectiveRange: nil) == nil)
        #expect(ns.attribute(.link, at: barRange.location, effectiveRange: nil) as? URL == URL(string: "https://example.com"))

        // コードの直前文字と末尾文字にカーニングが付くこと
        #expect(ns.attribute(.kern, at: fooRange.location - 1, effectiveRange: nil) as? CGFloat == 5.5)
        #expect(ns.attribute(.kern, at: NSMaxRange(fooRange) - 1, effectiveRange: nil) as? CGFloat == 5.5)

        // 先頭・末尾にコードがある場合は範囲外アクセスせず適切に片側だけカーニングが付くこと
        let edge = makeInlineCodeNSAttributedString(from: inlineMarkdown("`solo`"), horizontalPadding: 4, outerSpacing: 1.5)
        #expect(edge.string == "solo")
        #expect(edge.attribute(.inlineCode, at: 0, effectiveRange: nil) as? Bool == true)
        #expect(edge.attribute(.kern, at: 3, effectiveRange: nil) == nil)
    }

    @Test func parseMarkdownImageLineAcceptsOnlyLocalImages() {
        #expect(parseMarkdownImageLine("![a](images/a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](file:///a.png") == nil)
        #expect(parseMarkdownImageLine("[a](file:///a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](https://example.com/a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](data:image/png;base64,AAAA)") == nil)
        #expect(parseMarkdownImageLine("  ![a](file:///tmp/a.png)  ")?.url == URL(string: "file:///tmp/a.png"))
    }

    @Test func timelineLinkActionOpensReadableLocalFilesWithQuickLookAndConfirmsOthers() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-link-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageFile = tempDir.appending(path: "cozy cat.jpg")
        try Data("img".utf8).write(to: imageFile)
        let sourceFile = tempDir.appending(path: "TimelineViews.swift")
        try Data("let x = 1".utf8).write(to: sourceFile)

        // http(s) はシステムに任せる
        #expect(timelineLinkAction(for: URL(string: "https://example.com")!) == .system)
        #expect(timelineLinkAction(for: URL(string: "HTTP://example.com")!) == .system)

        // 読み取り可能なローカルファイルは Quick Look で開く（スペースや行番号フラグメント付きも正規化される）
        #expect(timelineLinkAction(for: imageFile) == .quickLook(URL(filePath: imageFile.path(percentEncoded: false))))
        let fragmentURL = URL(string: "\(sourceFile.absoluteString)#L10-L20")!
        #expect(timelineLinkAction(for: fragmentURL) == .quickLook(URL(filePath: sourceFile.path(percentEncoded: false))))

        // ディレクトリ・存在しないファイル・その他スキーム・相対パスは確認ダイアログ
        #expect(timelineLinkAction(for: tempDir) == .confirm(tempDir))
        let missingFile = tempDir.appending(path: "missing.png")
        #expect(timelineLinkAction(for: missingFile) == .confirm(missingFile))
        let prefsURL = URL(string: "x-apple.systempreferences:com.apple.preference")!
        #expect(timelineLinkAction(for: prefsURL) == .confirm(prefsURL))
        let relativeURL = URL(string: "relative/path")!
        #expect(timelineLinkAction(for: relativeURL) == .confirm(relativeURL))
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
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/.hypergravity/worktrees/wanderland/amber-brook-0001", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/wanderland", title: "B", updatedAt: nil)
        ]
        let roots = [
            "/Users/me/.hypergravity/worktrees/wanderland/amber-brook-0001": "/Users/me/wanderland"
        ]

        #expect(
            recentWorkspaceDirectories(
                from: sessions,
                selectedPath: "/Users/me/wanderland",
                resolvedRoots: roots
            ) == ["/Users/me/wanderland"]
        )
    }

    @Test func favoriteWorkspaceHelpersNormalizeDeduplicateAndToggle() {
        #expect(normalizeWorkspacePath(" /Users/me/repo/// ") == "/Users/me/repo")
        #expect(normalizeWorkspacePath("/") == "/")
        #expect(normalizeWorkspacePath("   ") == "")

        let initial = normalizedFavoriteWorkspaces(["/Users/me/a/", " ", "/Users/me/b", "/Users/me/a"])
        #expect(initial == ["/Users/me/a", "/Users/me/b"])

        #expect(addFavoriteWorkspace("/Users/me/c/", to: initial) == ["/Users/me/a", "/Users/me/b", "/Users/me/c"])
        #expect(addFavoriteWorkspace("/Users/me/a/", to: initial) == ["/Users/me/a", "/Users/me/b"])
        #expect(addFavoriteWorkspace("   ", to: initial) == ["/Users/me/a", "/Users/me/b"])

        #expect(removeFavoriteWorkspace("/Users/me/a/", from: initial) == ["/Users/me/b"])
        #expect(removeFavoriteWorkspace("/Users/me/missing", from: initial) == ["/Users/me/a", "/Users/me/b"])

        #expect(toggleFavoriteWorkspace("/Users/me/c", in: initial) == ["/Users/me/a", "/Users/me/b", "/Users/me/c"])
        #expect(toggleFavoriteWorkspace("/Users/me/b/", in: initial) == ["/Users/me/a"])
    }

    @Test func recentWorkspaceDirectoriesExcludesFavorites() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/fav-repo/", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/other", title: "B", updatedAt: nil)
        ]

        #expect(
            recentWorkspaceDirectories(
                from: sessions,
                selectedPath: "/Users/me/fav-repo",
                excluding: ["/Users/me/fav-repo"]
            ) == ["/Users/me/other"]
        )
    }

    @Test @MainActor func favoriteWorkspacesPersistInUserDefaultsAndExcludeFromRecent() throws {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hg-fav-\(UUID().uuidString)")
        let alphaURL = tempRoot.appendingPathComponent("alpha")
        let betaURL = tempRoot.appendingPathComponent("beta")
        try FileManager.default.createDirectory(at: alphaURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: betaURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let alpha = alphaURL.path
        let beta = betaURL.path

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.favoriteWorkspaces.isEmpty)

        first.selectWorkspaceDirectory(alpha)
        first.addFavoriteWorkspace("\(alpha)/")
        first.addFavoriteWorkspace(beta)
        #expect(first.favoriteWorkspaces == [alpha, beta])
        #expect(!first.recentWorkspaces.contains(alpha))

        let second = HypergravityStore(userDefaults: defaults)
        #expect(second.favoriteWorkspaces == [alpha, beta])

        second.toggleFavoriteWorkspace(alpha)
        #expect(second.favoriteWorkspaces == [beta])
        #expect(second.recentWorkspaces.contains(alpha))

        let third = HypergravityStore(userDefaults: defaults)
        #expect(third.favoriteWorkspaces == [beta])
    }

    @Test func worktreePureHelpersFormatNamesPathsAndManagedCheck() {
        let name = makeWorktreeName(seed: 0x0012_3456)
        #expect(name == "gold-grove-1234")
        #expect(makeWorktreeBranchName(worktreeName: name) == "hypergravity/gold-grove-1234")
        #expect(sanitizeWorktreeSlug("My Cool Repo!") == "My-Cool-Repo")
        #expect(sanitizeWorktreeSlug("   ") == "repo")

        let path = makeWorktreeDirectoryPath(
            baseDirectory: "/Users/me/.hypergravity/worktrees",
            repositoryRoot: "/Users/me/Hyper Gravity",
            worktreeName: name
        )
        #expect(path == "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234")
        #expect(isManagedWorktreePath(path, baseDirectory: "/Users/me/.hypergravity/worktrees") == true)
        #expect(isManagedWorktreePath("/Users/me/.hypergravity/worktrees-other/foo", baseDirectory: "/Users/me/.hypergravity/worktrees") == false)
        #expect(isManagedWorktreePath("/Users/me/Hyper Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == false)
        #expect(managedWorktreeRepositorySlug(for: path, baseDirectory: "/Users/me/.hypergravity/worktrees") == "Hyper-Gravity")
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234/sub", baseDirectory: "/Users/me/.hypergravity/worktrees") == "Hyper-Gravity")
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/.hypergravity/worktrees/Hyper-Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == nil)
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/Hyper Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == nil)
    }

    @Test func workspaceDisplayNamePrefersResolvedRepositoryRootAndFallsBackToManagedSlugOrFolder() {
        let baseDir = "/Users/me/.hypergravity/worktrees"
        let managedWorktree = "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234"
        let externalWorktree = "/Users/me/worktrees/feature-branch"

        // Resolved root takes precedence (preserves original folder name with spaces)
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [managedWorktree: "/Users/me/Hyper Gravity"],
                worktreesBaseDirectory: baseDir
            ) == "Hyper Gravity"
        )

        // External linked worktree resolves to main repository folder name
        #expect(
            workspaceDisplayName(
                for: externalWorktree,
                resolvedRoots: [externalWorktree: "/Users/me/dev/wanderland"],
                worktreesBaseDirectory: baseDir
            ) == "wanderland"
        )

        // Managed worktree before resolution (or after worktree removal where resolvedRoot == cwd) uses repo slug
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [:],
                worktreesBaseDirectory: baseDir
            ) == "Hyper-Gravity"
        )
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [managedWorktree: managedWorktree],
                worktreesBaseDirectory: baseDir
            ) == "Hyper-Gravity"
        )

        // Regular project directory uses its folder name
        #expect(
            workspaceDisplayName(
                for: "/Users/me/dev/wanderland/",
                resolvedRoots: ["/Users/me/dev/wanderland": "/Users/me/dev/wanderland"],
                worktreesBaseDirectory: baseDir
            ) == "wanderland"
        )
        #expect(
            workspaceDisplayName(for: "   ", resolvedRoots: [:], worktreesBaseDirectory: baseDir) == ""
        )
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
            toplevel: "/Users/me/.hypergravity/worktrees/repo/swift-falcon-abcd",
            gitDir: "/Users/me/repo/.git/worktrees/swift-falcon-abcd",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "hypergravity/swift-falcon-abcd"
        )
        #expect(linked.isGitRepository == true)
        #expect(linked.isLinkedWorktree == true)
        #expect(linked.mainRepositoryRoot == "/Users/me/repo")
        #expect(linked.currentBranch == "hypergravity/swift-falcon-abcd")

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
            .appendingPathComponent("hypergravity-worktree-test-\(UUID().uuidString)", isDirectory: true)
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
        #expect(worktree.branchName.hasPrefix("hypergravity/"))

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

    @Test func resolveWorktreeBaseRefPrefersRemoteDefaultBranchThenFallbacks() {
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: "refs/remotes/origin/develop\n",
                existingRefs: ["refs/remotes/origin/develop", "refs/remotes/origin/main", "refs/heads/main"]
            ) == "refs/remotes/origin/develop"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/remotes/origin/main", "refs/heads/main"]
            ) == "refs/remotes/origin/main"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: "refs/remotes/origin/deleted",
                existingRefs: ["refs/remotes/origin/master", "refs/heads/main"]
            ) == "refs/remotes/origin/master"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/heads/main", "refs/heads/master"]
            ) == "refs/heads/main"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/heads/master"]
            ) == "refs/heads/master"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: []
            ) == "HEAD"
        )
    }

    @Test func createGitWorktreeFetchesOriginAndBranchesFromLatestRemoteMain() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-remote-\(UUID().uuidString)", isDirectory: true)
        let originBareDir = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let upstreamCloneDir = tempRoot.appendingPathComponent("upstream", isDirectory: true)
        let localCloneDir = tempRoot.appendingPathComponent("local", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        @discardableResult
        func runGit(_ args: [String], in dir: URL) throws -> String {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = args
            proc.currentDirectoryURL = dir
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            #expect(proc.terminationStatus == 0)
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Create bare origin with default branch `main`
        try runGit(["init", "--bare", "--initial-branch=main", originBareDir.path], in: tempRoot)

        // Push initial commit to origin/main
        try runGit(["clone", originBareDir.path, upstreamCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: upstreamCloneDir)
        try runGit(["config", "user.name", "Test User"], in: upstreamCloneDir)
        try Data("v1\n".utf8).write(to: upstreamCloneDir.appendingPathComponent("file.txt"))
        try runGit(["add", "file.txt"], in: upstreamCloneDir)
        try runGit(["commit", "-m", "v1"], in: upstreamCloneDir)
        try runGit(["push", "-u", "origin", "main"], in: upstreamCloneDir)

        // Clone locally and switch to a diverged feature branch
        try runGit(["clone", originBareDir.path, localCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: localCloneDir)
        try runGit(["config", "user.name", "Test User"], in: localCloneDir)
        try runGit(["checkout", "-b", "feature/local-only"], in: localCloneDir)
        try Data("local feature\n".utf8).write(to: localCloneDir.appendingPathComponent("feature.txt"))
        try runGit(["add", "feature.txt"], in: localCloneDir)
        try runGit(["commit", "-m", "local feature"], in: localCloneDir)

        // Advance origin/main from upstream without fetching in localCloneDir
        try Data("v2 from remote\n".utf8).write(to: upstreamCloneDir.appendingPathComponent("file.txt"))
        try runGit(["add", "file.txt"], in: upstreamCloneDir)
        try runGit(["commit", "-m", "v2 remote"], in: upstreamCloneDir)
        try runGit(["push", "origin", "main"], in: upstreamCloneDir)
        let latestRemoteCommit = try runGit(["rev-parse", "HEAD"], in: upstreamCloneDir)

        // Creating a worktree from localCloneDir should fetch origin and branch from latest origin/main
        let worktree = try await createGitWorktree(for: localCloneDir.path, baseDirectory: worktreesBase.path)
        let worktreeURL = URL(fileURLWithPath: worktree.worktreePath)
        let worktreeCommit = try runGit(["rev-parse", "HEAD"], in: worktreeURL)
        #expect(worktreeCommit == latestRemoteCommit)

        let content = try String(contentsOf: worktreeURL.appendingPathComponent("file.txt"), encoding: .utf8)
        #expect(content == "v2 from remote\n")
        #expect(!FileManager.default.fileExists(atPath: worktreeURL.appendingPathComponent("feature.txt").path))

        // New worktree branch must not track origin/main (--no-track)
        let upstreamCheck = Process()
        upstreamCheck.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        upstreamCheck.arguments = ["rev-parse", "--abbrev-ref", "@{upstream}"]
        upstreamCheck.currentDirectoryURL = worktreeURL
        upstreamCheck.standardOutput = Pipe()
        upstreamCheck.standardError = Pipe()
        try upstreamCheck.run()
        upstreamCheck.waitUntilExit()
        #expect(upstreamCheck.terminationStatus != 0)

        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)

        // Unreachable origin should fail with gitCommandFailed on fetch
        try runGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: localCloneDir)
        do {
            _ = try await createGitWorktree(for: localCloneDir.path, baseDirectory: worktreesBase.path)
            Issue.record("Expected createGitWorktree to throw when git fetch origin fails")
        } catch let error as GitWorktreeError {
            guard case .gitCommandFailed(let args, _, _) = error else {
                Issue.record("Unexpected GitWorktreeError: \(error)")
                return
            }
            #expect(args == ["fetch", "origin"])
        }
    }

    @Test func parseGitWorktreeBaseBranchesSeparatesLocalRemoteAndResolvesDefault() {
        let output = """
        refs/heads/feat/local-wip\tfeat/local-wip\t
        refs/remotes/origin/HEAD\torigin\trefs/remotes/origin/develop
        refs/remotes/origin/develop\torigin/develop\t
        refs/remotes/origin/main\torigin/main\t
        refs/heads/main\tmain\t
        refs/remotes/upstream/HEAD\tupstream\trefs/remotes/upstream/main
        refs/remotes/upstream/main\tupstream/main\t
        """

        let parsed = parseGitWorktreeBaseBranches(output)
        #expect(parsed.defaultBranch == GitBranchOption(
            refName: "refs/remotes/origin/develop",
            displayName: "origin/develop",
            kind: .remote
        ))
        #expect(parsed.localBranches == [
            GitBranchOption(refName: "refs/heads/feat/local-wip", displayName: "feat/local-wip", kind: .local),
            GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local)
        ])
        #expect(parsed.remoteBranches == [
            GitBranchOption(refName: "refs/remotes/origin/develop", displayName: "origin/develop", kind: .remote),
            GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            GitBranchOption(refName: "refs/remotes/upstream/main", displayName: "upstream/main", kind: .remote)
        ])
        #expect(parsed.contains(refName: "refs/heads/feat/local-wip"))
        #expect(!parsed.contains(refName: "refs/remotes/origin/HEAD"))

        #expect(remoteNameForRef("refs/remotes/origin/feat/foo") == "origin")
        #expect(remoteNameForRef("refs/remotes/upstream/main") == "upstream")
        #expect(remoteNameForRef("refs/heads/main") == nil)
        #expect(displayNameForGitRef("refs/heads/feat/a") == "feat/a")
        #expect(displayNameForGitRef("refs/remotes/origin/feat/a") == "origin/feat/a")
    }

    @Test func resolveSelectedWorktreeBaseRefReturnsSavedOnlyWhenAvailable() {
        let branches = GitWorktreeBaseBranches(
            defaultBranch: GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            localBranches: [
                GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local),
                GitBranchOption(refName: "refs/heads/develop", displayName: "develop", kind: .local)
            ],
            remoteBranches: [
                GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
                GitBranchOption(refName: "refs/remotes/origin/release", displayName: "origin/release", kind: .remote)
            ]
        )

        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/remotes/origin/release",
                availableBranches: branches
            ) == "refs/remotes/origin/release"
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/heads/deleted",
                availableBranches: branches
            ) == nil
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: nil,
                availableBranches: branches
            ) == nil
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/heads/develop",
                availableBranches: .empty
            ) == nil
        )
    }

    @Test @MainActor func worktreeBaseBranchPersistsAndRestoresPerProject() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-base-branch-persist-\(UUID().uuidString)", isDirectory: true)
        let repoA = tempRoot.appendingPathComponent("repoA", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repoB", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        func runGit(_ args: [String], in dir: URL) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = dir
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }

        func initRepo(_ dir: URL, extraBranch: String) throws {
            try runGit(["init", "-b", "main"], in: dir)
            try runGit(["config", "user.email", "test@example.com"], in: dir)
            try runGit(["config", "user.name", "Test User"], in: dir)
            try "hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            try runGit(["add", "README.md"], in: dir)
            try runGit(["commit", "-m", "initial"], in: dir)
            try runGit(["branch", extraBranch], in: dir)
        }

        try initRepo(repoA, extraBranch: "develop")
        try initRepo(repoB, extraBranch: "staging")

        let suiteName = "HypergravityTests.baseBranch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        func waitUntilBranchesLoaded(_ store: HypergravityStore, expectedBranch: String) async {
            for _ in 0..<100 {
                if store.selectedWorkspaceBranches.contains(refName: expectedBranch) {
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        let store = HypergravityStore(userDefaults: defaults)
        store.selectWorkspaceDirectory(repoA.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/develop")
        #expect(store.selectedWorktreeBaseRef == nil)

        store.selectedWorktreeBaseRef = "refs/heads/develop"

        // Switch to repoB: no saved value yet -> nil
        store.selectWorkspaceDirectory(repoB.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/staging")
        #expect(store.selectedWorktreeBaseRef == nil)

        store.selectedWorktreeBaseRef = "refs/heads/staging"

        // Switch back to repoA: restores "refs/heads/develop"
        store.selectWorkspaceDirectory(repoA.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/develop")
        #expect(store.selectedWorktreeBaseRef == "refs/heads/develop")

        // New store instance with same UserDefaults (simulating app relaunch): restores repoA's saved branch
        let relaunchedStore = HypergravityStore(userDefaults: defaults)
        await waitUntilBranchesLoaded(relaunchedStore, expectedBranch: "refs/heads/develop")
        #expect(relaunchedStore.selectedWorktreeBaseRef == "refs/heads/develop")

        // Delete saved branch in repoA and refresh: falls back to nil
        try runGit(["branch", "-D", "develop"], in: repoA)
        relaunchedStore.startNewSessionDraft()
        for _ in 0..<100 {
            if !relaunchedStore.selectedWorkspaceBranches.contains(refName: "refs/heads/develop") {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(relaunchedStore.selectedWorktreeBaseRef == nil)
    }

    @Test func createGitWorktreeSupportsExplicitRemoteAndLocalBaseBranches() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-base-\(UUID().uuidString)", isDirectory: true)
        let bareOriginDir = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let seedDir = tempRoot.appendingPathComponent("seed", isDirectory: true)
        let localCloneDir = tempRoot.appendingPathComponent("local", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        @discardableResult
        func runGit(_ args: [String], in dir: URL) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = dir
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        try FileManager.default.createDirectory(at: bareOriginDir, withIntermediateDirectories: true)
        try runGit(["init", "--bare", "-b", "main"], in: bareOriginDir)

        try FileManager.default.createDirectory(at: seedDir, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: seedDir)
        try runGit(["config", "user.email", "test@example.com"], in: seedDir)
        try runGit(["config", "user.name", "Test User"], in: seedDir)
        try "main v1\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "main initial"], in: seedDir)
        try runGit(["remote", "add", "origin", bareOriginDir.path], in: seedDir)
        try runGit(["push", "-u", "origin", "main"], in: seedDir)

        // Create remote release branch
        try runGit(["checkout", "-b", "release"], in: seedDir)
        try "release v1\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "release v1"], in: seedDir)
        try runGit(["push", "-u", "origin", "release"], in: seedDir)

        // Clone locally and add a local-only branch
        try runGit(["clone", bareOriginDir.path, localCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: localCloneDir)
        try runGit(["config", "user.name", "Test User"], in: localCloneDir)
        try runGit(["checkout", "-b", "local-wip"], in: localCloneDir)
        try "local wip\n".write(to: localCloneDir.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "wip.txt"], in: localCloneDir)
        try runGit(["commit", "-m", "local wip"], in: localCloneDir)
        let localWipCommit = try runGit(["rev-parse", "HEAD"], in: localCloneDir)

        // List branches and verify both remote release and local-wip appear
        let listed = await listGitWorktreeBaseBranches(in: localCloneDir.path)
        #expect(listed.defaultBranch?.refName == "refs/remotes/origin/main")
        #expect(listed.remoteBranches.contains(where: { $0.refName == "refs/remotes/origin/release" }))
        #expect(listed.localBranches.contains(where: { $0.refName == "refs/heads/local-wip" }))

        // Advance origin/release after listing to verify explicit remote baseRef fetches latest
        try "release v2\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "release v2"], in: seedDir)
        try runGit(["push", "origin", "release"], in: seedDir)
        let latestReleaseCommit = try runGit(["rev-parse", "HEAD"], in: seedDir)

        let remoteWorktree = try await createGitWorktree(
            for: localCloneDir.path,
            baseRef: "refs/remotes/origin/release",
            baseDirectory: worktreesBase.path
        )
        let remoteWorktreeURL = URL(fileURLWithPath: remoteWorktree.worktreePath)
        #expect(try runGit(["rev-parse", "HEAD"], in: remoteWorktreeURL) == latestReleaseCommit)
        await removeGitWorktreeIfClean(at: remoteWorktree.worktreePath, baseDirectory: worktreesBase.path)

        // Explicit local baseRef works even if origin is unreachable
        try runGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: localCloneDir)
        let localWorktree = try await createGitWorktree(
            for: localCloneDir.path,
            baseRef: "refs/heads/local-wip",
            baseDirectory: worktreesBase.path
        )
        let localWorktreeURL = URL(fileURLWithPath: localWorktree.worktreePath)
        #expect(try runGit(["rev-parse", "HEAD"], in: localWorktreeURL) == localWipCommit)
        #expect(FileManager.default.fileExists(atPath: localWorktreeURL.appendingPathComponent("wip.txt").path))
        await removeGitWorktreeIfClean(at: localWorktree.worktreePath, baseDirectory: worktreesBase.path)

        // Non-existent explicit baseRef reports gitCommandFailed (not noCommitsInRepository)
        do {
            _ = try await createGitWorktree(
                for: localCloneDir.path,
                baseRef: "refs/heads/does-not-exist",
                baseDirectory: worktreesBase.path
            )
            Issue.record("Expected createGitWorktree to throw for missing explicit baseRef")
        } catch let error as GitWorktreeError {
            guard case .gitCommandFailed(let args, _, _) = error else {
                Issue.record("Unexpected GitWorktreeError: \(error)")
                return
            }
            #expect(args == ["rev-parse", "--verify", "refs/heads/does-not-exist"])
        }
    }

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

    @Test func canSendPromptAllowsImageOnlyWhenReady() {
        let image = ACPImageContent(data: Data([1, 2, 3]), mimeType: "image/png")
        #expect(canSendPrompt(isReady: false, text: "hi", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "   ", images: []) == false)
        #expect(canSendPrompt(isReady: true, text: "", images: [image]) == true)
        #expect(canSendPrompt(isReady: true, text: "hello", images: []) == true)
    }

    @Test func orderedConfigOptionUpdatesPlacesModelFirst() {
        let desired = [
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "xhigh", options: []),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "auto", options: []),
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-4-neon", options: [])
        ]

        let updates = orderedConfigOptionUpdates(from: desired)
        #expect(updates == [
            ConfigOptionUpdate(configId: "model", value: "gemini-4-neon"),
            ConfigOptionUpdate(configId: "thought_level", value: "xhigh"),
            ConfigOptionUpdate(configId: "mode", value: "auto")
        ])
    }

    @Test func shouldApplyConfigOptionUpdateChecksCurrentValueAndAllowedChoices() {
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

        #expect(shouldApplyConfigOptionUpdate(ConfigOptionUpdate(configId: "model", value: "gemini-4-neon"), to: current) == true)
        #expect(shouldApplyConfigOptionUpdate(ConfigOptionUpdate(configId: "model", value: "gemini-4-carbon"), to: current) == false)
        #expect(shouldApplyConfigOptionUpdate(ConfigOptionUpdate(configId: "thought_level", value: "xhigh"), to: current) == false)
        #expect(shouldApplyConfigOptionUpdate(ConfigOptionUpdate(configId: "thought_level", value: "high"), to: current) == true)
        #expect(shouldApplyConfigOptionUpdate(ConfigOptionUpdate(configId: "unknown", value: "x"), to: current) == false)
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
                {"path": "/repo/Hypergravity/HypergravityStore.swift", "line": 12}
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
        if case .toolCall(let created, _) = state.timeline.first {
            #expect(created.locations == ["/repo/Hypergravity/HypergravityStore.swift"])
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
        if case .toolCall(let merged, _) = state.timeline.first {
            #expect(merged.status == .completed)
            #expect(merged.locations == ["/repo/Hypergravity/HypergravityStore.swift"])
        } else {
            Issue.record("Expected merged toolCall item")
        }
    }

    @Test func groupTimelineItemsGroupsConsecutiveToolCallsWhenEnabled() {
        let tool1 = ToolCallState(toolCallId: "t1", name: "read", title: "Read A", kind: "read", status: .completed, outputText: nil)
        let tool2 = ToolCallState(toolCallId: "t2", name: "exec", title: "Run test", kind: "execute", status: .completed, outputText: nil)
        let tool3 = ToolCallState(toolCallId: "t3", name: "edit", title: "Edit B", kind: "edit", status: .inProgress, outputText: nil)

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

    @Test func thoughtSourceLanguageReturnsDetectedLanguageOnlyWhenItDiffersFromTarget() {
        let japanese = Locale.Language(identifier: "ja-JP")
        let english = "I need to inspect the reducer before changing how thought chunks are merged."
        #expect(thoughtSourceLanguage(english, differentFrom: japanese)?.languageCode == "en")
        #expect(thoughtSourceLanguage(english, differentFrom: Locale.Language(identifier: "en-US")) == nil)
        #expect(thoughtSourceLanguage("思考チャンクの結合方法を変える前にリデューサーを確認する。", differentFrom: japanese) == nil)
        #expect(thoughtSourceLanguage("", differentFrom: japanese) == nil)
    }

    @Test func thoughtLinesDropBlankLines() {
        #expect(thoughtLines("**Plan**\n\nFirst step:\n- read\n  \n- edit\n") == ["**Plan**", "First step:", "- read", "- edit"])
        #expect(thoughtLines(" \n\n ") == [])
    }

    @Test func translationSourceSkipsOnlyCodeSpans() {
        let source = translationSource("Open `Store.swift` **now**")
        let skipped = source.runs.filter { $0.translation.skipsTranslation == true }.map { String(source[$0.range].characters) }
        #expect(String(source.characters) == "Open Store.swift now")
        #expect(skipped == ["Store.swift"])
    }

    @Test func translatedThoughtReplacesTranslatedLinesAndKeepsLineBreaks() {
        let text = "**Planning**\n\nReading files"
        let translated = translatedThought(text, translations: ["**Planning**": inlineMarkdown("**計画中**")])
        #expect(String(translated.characters) == "計画中\n\nReading files")
        #expect(translated.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
        #expect(String(translatedThought(text, translations: [:]).characters) == "Planning\n\nReading files")
    }

    @Test func translatedThoughtDropsTrailingBlankLines() {
        let text = "Planning\n\nReading files\n\n  \n"
        #expect(String(translatedThought(text, translations: ["Reading files": AttributedString("ファイルを読む")]).characters) == "Planning\n\nファイルを読む")
        #expect(String(translatedThought(text, translations: [:]).characters) == "Planning\n\nReading files")
        #expect(String(translatedThought("\n \n", translations: [:]).characters) == "")
    }

    @Test func normalizingTranslatedInlineCodeStripsCodeIntentFromSurroundingSpaces() {
        var translated = AttributedString("ネイティブ ")
        var codeRun = AttributedString(" .alignmentGuide ")
        codeRun.inlinePresentationIntent = .code
        translated.append(codeRun)
        translated.append(AttributedString("モディファイア"))

        let normalized = translatedThought("raw", translations: ["raw": translated])
        #expect(String(normalized.characters) == "ネイティブ  .alignmentGuide モディファイア")

        let codeTexts = normalized.runs
            .filter { $0.inlinePresentationIntent?.contains(.code) == true }
            .map { String(normalized[$0.range].characters) }
        #expect(codeTexts == [".alignmentGuide"])

        // 空白だけのコードランはそのまま残す
        var spacesOnly = AttributedString(" ")
        spacesOnly.inlinePresentationIntent = .code
        let normalizedSpaces = normalizingTranslatedInlineCode(spacesOnly)
        #expect(normalizedSpaces.runs.first?.inlinePresentationIntent == .code)
    }

    @Test @MainActor func thoughtTranslationCacheSeparatesByTextStrategyAndTargetAndIgnoresEmpty() {
        let cache = ThoughtTranslationCache()
        let text = "Planning\n\nReading files"
        let japanese = Locale.Language(identifier: "ja-JP")
        let french = Locale.Language(identifier: "fr-FR")
        let highFidelityTranslations = ["Planning": AttributedString("計画中")]
        let lowLatencyTranslations = ["Planning": AttributedString("プランニング")]

        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == nil)

        cache.store([:], for: text, strategy: .highFidelity, target: japanese)
        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == nil)

        cache.store(highFidelityTranslations, for: text, strategy: .highFidelity, target: japanese)
        cache.store(lowLatencyTranslations, for: text, strategy: .lowLatency, target: japanese)

        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == highFidelityTranslations)
        #expect(cache.translations(for: text, strategy: .lowLatency, target: japanese) == lowLatencyTranslations)
        #expect(cache.translations(for: text, strategy: .highFidelity, target: french) == nil)
        #expect(cache.translations(for: "Other", strategy: .highFidelity, target: japanese) == nil)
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
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t2",
                name: "search",
                title: "Search",
                kind: "search",
                status: .completed,
                locations: ["/repo/B.swift"],
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t3",
                name: "edit_file",
                title: "Edit store",
                kind: "edit",
                status: .inProgress,
                locations: ["/repo/HypergravityStore.swift"],
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t4",
                name: "mcp_a",
                title: "MCP A",
                kind: "other",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t5",
                name: "mcp_b",
                title: "MCP B",
                kind: "_custom",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t6",
                name: "run_command",
                title: "xcodebuild",
                kind: "execute",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t7",
                name: "run_command",
                title: "swift test",
                kind: "execute",
                status: .completed,
                outputText: nil
            )
        ]

        let segments = summarizeToolCallGroup(calls)
        #expect(segments.map(\.text) == [
            "Editing HypergravityStore.swift",
            "Explored 2 files",
            "2 tools",
            "Ran 2 commands"
        ])
        #expect(segments[0].isActive == true)
        #expect(segments[1].isActive == false)
    }

    @Test func applySessionUpdateRecordsToolCallStartAndCompletionTimes() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(0.3)
        let t2 = t0.addingTimeInterval(0.8)
        var state = SessionState(sessionId: "s-duration", cwd: "/tmp")

        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "t1",
                name: "read_file",
                title: "Read",
                kind: "read",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t0
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "t1",
                name: "",
                title: "",
                kind: nil,
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t1
        )
        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "t2",
                name: "run_command",
                title: "Run",
                kind: "execute",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t1
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "t2",
                name: "",
                title: "",
                kind: nil,
                status: .completed,
                outputText: "done"
            )),
            to: state,
            receivedAt: t2
        )

        let calls: [ToolCallState] = state.timeline.compactMap { item in
            if case .toolCall(let call, _) = item { return call }
            return nil
        }
        #expect(calls.count == 2)
        #expect(calls[0].startedAt == t0)
        #expect(calls[0].completedAt == t1)
        #expect(calls[1].startedAt == t1)
        #expect(calls[1].completedAt == t2)

        let duration = toolCallGroupDuration(calls)
        #expect(duration != nil)
        #expect(abs((duration ?? 0) - 0.8) < 0.0001)

        // リプレイ（receivedAt == nil）では時刻を持たない
        var replayed = SessionState(sessionId: "s-replay", cwd: "/tmp")
        replayed = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "r1",
                name: "read_file",
                title: "Read",
                kind: "read",
                status: .completed,
                outputText: "ok"
            )),
            to: replayed,
            receivedAt: nil
        )
        let replayedCalls: [ToolCallState] = replayed.timeline.compactMap { item in
            if case .toolCall(let call, _) = item { return call }
            return nil
        }
        #expect(replayedCalls.first?.startedAt == nil)
        #expect(replayedCalls.first?.completedAt == nil)
        #expect(toolCallGroupDuration(replayedCalls) == nil)
    }

    @Test func toolCallDurationHandlesActiveAndBoundaryCases() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "c1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let failed = ToolCallState(
            toolCallId: "c2",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .failed,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.1),
            completedAt: base.addingTimeInterval(0.9)
        )
        let running = ToolCallState(
            toolCallId: "c3",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(1.0)
        )
        let instant = ToolCallState(
            toolCallId: "c4",
            name: "read_file",
            title: "Instant",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base
        )
        let replayed = ToolCallState(
            toolCallId: "c5",
            name: "read_file",
            title: "Replayed",
            kind: "read",
            status: .completed,
            outputText: nil
        )

        #expect(abs((toolCallDuration(finished) ?? 0) - 0.4) < 0.0001)
        #expect(abs((toolCallDuration(failed) ?? 0) - 0.8) < 0.0001)
        #expect(toolCallDuration(running) == nil)
        #expect(toolCallDuration(instant) == nil)
        #expect(toolCallDuration(replayed) == nil)
    }

    @Test func toolCallGroupDurationHandlesActiveAndBoundaryCases() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "c1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let failed = ToolCallState(
            toolCallId: "c2",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .failed,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.1),
            completedAt: base.addingTimeInterval(0.9)
        )
        let running = ToolCallState(
            toolCallId: "c3",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.9),
            completedAt: nil
        )
        let instant = ToolCallState(
            toolCallId: "c4",
            name: "read_file",
            title: "Instant",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base
        )

        #expect(toolCallGroupDuration([]) == nil)
        #expect(toolCallGroupDuration([finished, running]) == nil)
        #expect(toolCallGroupDuration([instant]) == nil)
        let duration = toolCallGroupDuration([finished, failed])
        #expect(duration != nil)
        #expect(abs((duration ?? 0) - 0.9) < 0.0001)
    }

    @Test func formatToolCallDurationFormatsSecondsMinutesAndHours() {
        #expect(formatToolCallDuration(-1.0) == "0.0s")
        #expect(formatToolCallDuration(0.04) == "0.0s")
        #expect(formatToolCallDuration(0.05) == "0.1s")
        #expect(formatToolCallDuration(0.8) == "0.8s")
        #expect(formatToolCallDuration(12.34) == "12.3s")
        #expect(formatToolCallDuration(59.94) == "59.9s")
        #expect(formatToolCallDuration(59.96) == "1m")
        #expect(formatToolCallDuration(60.0) == "1m")
        #expect(formatToolCallDuration(85.2) == "1m 25s")
        #expect(formatToolCallDuration(3600.0) == "1h")
        #expect(formatToolCallDuration(3725.0) == "1h 2m")
    }

    @Test func toolCallGroupStartDateReturnsEarliestStartedAt() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "live-1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let running = ToolCallState(
            toolCallId: "live-2",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.5),
            completedAt: nil
        )
        let replayedRunning = ToolCallState(
            toolCallId: "live-3",
            name: "run_command",
            title: "Replayed",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: nil,
            completedAt: nil
        )

        #expect(toolCallGroupStartDate([]) == nil)
        #expect(toolCallGroupStartDate([replayedRunning]) == nil)
        #expect(toolCallGroupStartDate([running, finished]) == base)
        #expect(toolCallGroupStartDate([replayedRunning, running]) == base.addingTimeInterval(0.5))
    }

    @Test func thinkingStartedAtDerivesCurrentPhaseStart() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let tPrompt = base
        let tThought1 = base.addingTimeInterval(1.0)
        let tToolStart = base.addingTimeInterval(2.0)
        let tToolEndLate = base.addingTimeInterval(10.0)
        let tToolEndEarly = base.addingTimeInterval(6.0)
        let tThought2 = base.addingTimeInterval(11.0)

        let idleSession = SessionState(
            sessionId: "s-idle",
            cwd: "/tmp",
            timeline: [.userMessage(id: "u1", text: "Hi", timestamp: tPrompt)],
            isRunning: false
        )
        #expect(thinkingStartedAt(for: idleSession) == nil)

        // プロンプト送信直後〜最初の思考チャンク群は送信時刻を基準にする
        let initialThinking = SessionState(
            sessionId: "s-1",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .agentThought(id: "th1", text: "Thinking", timestamp: tThought1),
                .plan(id: "p1", entries: [PlanEntry(id: "e1", content: "Step 1", status: "in_progress")], timestamp: tThought1)
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: initialThinking) == tPrompt)

        // 複数ツール完了後は、並列順序に関わらず最も遅い完了時刻を基準にし、後続の思考チャンクでも維持する
        let slowTool = ToolCallState(
            toolCallId: "t-slow",
            name: "run_command",
            title: "Slow",
            kind: "execute",
            status: .completed,
            outputText: nil,
            startedAt: tToolStart,
            completedAt: tToolEndLate
        )
        let fastTool = ToolCallState(
            toolCallId: "t-fast",
            name: "read_file",
            title: "Fast",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: tToolStart,
            completedAt: tToolEndEarly
        )
        let postToolThinking = SessionState(
            sessionId: "s-2",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .toolCall(slowTool, timestamp: tToolStart),
                .toolCall(fastTool, timestamp: tToolStart),
                .agentThought(id: "th2", text: "Next step", timestamp: tThought2)
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: postToolThinking) == tToolEndLate)

        // 実行中ツールが含まれるときはそのツール群の開始時刻
        let runningTool = ToolCallState(
            toolCallId: "t-run",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: tToolStart.addingTimeInterval(1.0),
            completedAt: nil
        )
        let duringTool = SessionState(
            sessionId: "s-3",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .toolCall(fastTool, timestamp: tToolStart),
                .toolCall(runningTool, timestamp: tToolStart.addingTimeInterval(1.0))
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: duringTool) == tToolStart)

        // タイムラインにタイムスタンプがない場合は activePrompt.sentAt にフォールバックする
        let fallbackSession = SessionState(
            sessionId: "s-4",
            cwd: "/tmp",
            timeline: [.userMessage(id: "u1", text: "Hi", timestamp: nil)],
            responseMetrics: SessionResponseMetrics(activePrompt: ActivePromptMetrics(sentAt: tPrompt)),
            isRunning: true
        )
        #expect(thinkingStartedAt(for: fallbackSession) == tPrompt)
    }

    @Test func mergeSearchPathsPreservesLoginShellOrderAndIncludesMacPortsFallback() {
        let merged = mergeSearchPaths(
            loginShellPath: "/opt/local/bin:/Users/test/.cargo/bin:/usr/bin",
            currentPath: "/usr/bin:/custom/bin",
            homeDirectory: "/Users/test"
        )
        #expect(merged == "/opt/local/bin:/Users/test/.cargo/bin:/usr/bin:/custom/bin:/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin")

        let fallbackOnly = mergeSearchPaths(
            loginShellPath: nil,
            currentPath: nil,
            homeDirectory: "/Users/test"
        )
        #expect(fallbackOnly == "/Users/test/.local/bin:/opt/homebrew/bin:/opt/local/bin:/usr/local/bin:/usr/bin:/bin")
    }

    @Test func parseMarkedNullSeparatedEnvironmentIgnoresNoiseAndPreservesSpecialValues() {
        let marker = "__HYPERGRAVITY_ENV__"
        var data = Data("welcome banner\n\(marker)".utf8)
        data.append(Data("PATH=/opt/local/bin:/usr/bin".utf8))
        data.append(0x00)
        data.append(Data("GEMINI_API_KEY=abc=def==123".utf8))
        data.append(0x00)
        data.append(Data("MULTILINE=line1\nline2".utf8))
        data.append(0x00)
        data.append(Data("EMPTY_VALUE=".utf8))
        data.append(0x00)
        data.append(Data("MALFORMED_WITHOUT_EQUALS".utf8))
        data.append(0x00)
        data.append(Data("\(marker)\ntrailing\n".utf8))

        let parsed = parseMarkedNullSeparatedEnvironment(data, marker: marker)
        #expect(parsed == [
            "PATH": "/opt/local/bin:/usr/bin",
            "GEMINI_API_KEY": "abc=def==123",
            "MULTILINE": "line1\nline2",
            "EMPTY_VALUE": ""
        ])

        #expect(parseMarkedNullSeparatedEnvironment(Data("no markers here".utf8), marker: marker) == nil)
        #expect(parseMarkedNullSeparatedEnvironment(Data("\(marker)\(marker)".utf8), marker: marker) == nil)
    }

    @Test func mergeShellEnvironmentSupplementsMissingKeysAndMergesPath() {
        let merged = mergeShellEnvironment(
            current: [
                "HOME": "/Users/test",
                "PATH": "/usr/bin:/custom/bin",
                "EXISTING": "from-current"
            ],
            shell: [
                "PATH": "/opt/local/bin:/usr/bin",
                "GEMINI_API_KEY": "secret-from-shell",
                "EXISTING": "from-shell",
                "SHLVL": "2",
                "_": "/usr/bin/env",
                "PWD": "/Users/test",
                "OLDPWD": "/"
            ],
            homeDirectory: "/Users/test"
        )

        #expect(merged["HOME"] == "/Users/test")
        #expect(merged["GEMINI_API_KEY"] == "secret-from-shell")
        #expect(merged["EXISTING"] == "from-current")
        #expect(merged["SHLVL"] == nil)
        #expect(merged["_"] == nil)
        #expect(merged["PWD"] == nil)
        #expect(merged["OLDPWD"] == nil)
        #expect(merged["PATH"] == "/opt/local/bin:/usr/bin:/custom/bin:/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin")

        let withoutShell = mergeShellEnvironment(
            current: ["HOME": "/Users/test"],
            shell: nil,
            homeDirectory: "/Users/test"
        )
        #expect(withoutShell["HOME"] == "/Users/test")
        #expect(withoutShell["PATH"] == "/Users/test/.local/bin:/opt/homebrew/bin:/opt/local/bin:/usr/local/bin:/usr/bin:/bin")
    }

    @Test func resolveShellEnvironmentReturnsNonEmptyPath() async {
        let env = await resolveShellEnvironment(shell: "/bin/zsh")
        #expect(env != nil)
        #expect(env?["PATH"]?.contains("/usr/bin") == true)
    }

    @Test func isAuthenticationRequiredErrorMatchesOnlyACPAuthRequiredCode() {
        #expect(isAuthenticationRequiredError(ACPClientError.rpcError(ACPRPCError(code: -32000, message: "Authentication required"))) == true)
        #expect(isAuthenticationRequiredError(ACPClientError.rpcError(ACPRPCError(code: -32002, message: "Not found"))) == false)
        #expect(isAuthenticationRequiredError(ACPClientError.processNotRunning) == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled), .timeLimit(.minutes(1)))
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

        let client = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
        try await client.start()

        let initResult = try await client.initialize()
        #expect(!initResult.serverName.isEmpty)
        #expect(initResult.promptCapabilities.image == true)

        let created = try await client.newSession(cwd: "/tmp")
        #expect(!created.sessionId.isEmpty)
        #expect(!created.configOptions.isEmpty)

        let collectorTask = Task<(String, Bool), Never> {
            var collected = ""
            var sawTimestamp = false
            for await envelope in client.events {
                switch envelope.event {
                case .sessionUpdate(let sid, let update, let receivedAt):
                    if sid == created.sessionId,
                       case .agentMessageChunk(let chunk) = update {
                        collected += chunk
                        if receivedAt != nil {
                            sawTimestamp = true
                        }
                    }
                case .permissionRequest(let req):
                    if let option = req.options.first {
                        try? await client.respondToPermission(requestID: req.requestID, optionId: option.optionId)
                    }
                case .elicitationRequest(let req):
                    try? await client.respondToElicitation(requestID: req.requestID, response: .decline)
                case .terminated:
                    break
                }
            }
            return (collected, sawTimestamp)
        }

        try await client.sendPrompt(sessionId: created.sessionId, text: "Reply with just the single word: pong")
        try await client.sendPrompt(
            sessionId: created.sessionId,
            text: "What color is this image? Reply in one English word.",
            images: [redImage]
        )
        await client.stop()
        let (collectedText, sawTimestamp) = await collectorTask.value

        #expect(collectedText.lowercased().contains("pong"))
        #expect(collectedText.lowercased().contains("red"))
        #expect(sawTimestamp == true)

        try await client.deleteConversation(sessionId: created.sessionId)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func loadSessionRestoresConfigOptionsAfterReconnect() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        // 1. thought_level=low でセッションを作り、プロンプトを 1 回送ってから切断する（アプリ終了相当）
        let first = HypergravityStore()
        await first.connect()
        guard case .ready = first.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }
        first.startNewSessionDraft()
        first.setConfigOption(configId: "thought_level", value: "low")
        guard let sessionId = await first.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }
        first.composerText = "reply with just OK"
        first.sendCurrentPrompt()
        let isTurnFinished = {
            let session = first.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        first.disconnect()

        // 2. 新しいプロセスで再接続し、同じセッションを開く（アプリ再起動相当）
        let second = HypergravityStore()
        defer { second.disconnect() }
        await second.connect()
        await second.refreshSessions()
        guard let summary = second.sessions.first(where: { $0.sessionId == sessionId }) else {
            Issue.record("Expected session to be listed after reconnect")
            return
        }
        if second.loadedSessions[sessionId] == nil {
            await second.selectSession(summary)
        }
        let values = configValues(of: second.loadedSessions[sessionId]?.configOptions ?? [])
        #expect(values["thought_level"] == "low")

        await second.deleteSession(summary)
    }

    @Test func reconcileSessionSummariesPrependsUnlistedCreatedSessionsAndPromotesListedOnes() {
        let existing = ACPSessionSummary(
            sessionId: "existing-1",
            cwd: "/repo/a",
            title: "Existing",
            updatedAt: "2026-12-09T10:00:00Z"
        )
        let loadedPendingNewer = SessionState(sessionId: "new-2", cwd: "/repo/c", title: "New Conversation")
        let loadedPendingOlder = SessionState(sessionId: "new-1", cwd: "/repo/b", title: "Draft Title")
        let loadedRemovedExternally = SessionState(sessionId: "gone-1", cwd: "/repo/d", title: "Removed Elsewhere")
        let loadedSessions: [String: SessionState] = [
            loadedPendingNewer.sessionId: loadedPendingNewer,
            loadedPendingOlder.sessionId: loadedPendingOlder,
            loadedRemovedExternally.sessionId: loadedRemovedExternally
        ]

        // まだ session/list に載っていない新規セッションだけ先頭に並び、pending でない未掲載セッションは残らない
        let beforeListed = reconcileSessionSummaries(
            listed: [existing],
            pendingIds: ["new-2", "new-1", "new-2"],
            loadedSessions: loadedSessions,
            deletedIds: []
        )
        #expect(beforeListed.sessions.map(\.sessionId) == ["new-2", "new-1", "existing-1"])
        #expect(beforeListed.sessions[0].cwd == "/repo/c")
        #expect(beforeListed.sessions[1].title == "Draft Title")
        #expect(beforeListed.remainingPendingIds == ["new-2", "new-1"])

        // ACP の session/list に載ったセッションは ACP 側の情報を採用し、pending から卒業する
        let promoted = ACPSessionSummary(
            sessionId: "new-1",
            cwd: "/repo/b",
            title: "Server Title",
            updatedAt: "2026-12-09T11:00:00Z"
        )
        let afterListed = reconcileSessionSummaries(
            listed: [promoted, existing],
            pendingIds: beforeListed.remainingPendingIds,
            loadedSessions: loadedSessions,
            deletedIds: []
        )
        #expect(afterListed.sessions.map(\.sessionId) == ["new-2", "new-1", "existing-1"])
        #expect(afterListed.sessions[1] == promoted)
        #expect(afterListed.remainingPendingIds == ["new-2"])

        // 削除済みセッションは listed からも pending からも除外される
        let afterDelete = reconcileSessionSummaries(
            listed: [promoted, existing],
            pendingIds: ["new-2", "new-1"],
            loadedSessions: loadedSessions,
            deletedIds: ["new-2", "new-1"]
        )
        #expect(afterDelete.sessions.map(\.sessionId) == ["existing-1"])
        #expect(afterDelete.remainingPendingIds.isEmpty)
    }

    @Test func applySessionInfoUpdateToSummariesUpdatesExistingOrPrependsLoadedSession() {
        let existing = ACPSessionSummary(
            sessionId: "s-1",
            cwd: "/repo/a",
            title: "New Conversation",
            updatedAt: "2026-12-09T10:00:00Z"
        )
        let updatedExisting = applySessionInfoUpdateToSummaries(
            sessionId: "s-1",
            title: "Generated Title",
            to: [existing],
            loadedSession: nil,
            deletedIds: []
        )
        #expect(updatedExisting == [
            ACPSessionSummary(
                sessionId: "s-1",
                cwd: "/repo/a",
                title: "Generated Title",
                updatedAt: "2026-12-09T10:00:00Z"
            )
        ])

        // 一覧にまだ無い loadedSession は先頭に追加される
        let loaded = SessionState(sessionId: "s-2", cwd: "/repo/b", title: "New Conversation")
        let prepended = applySessionInfoUpdateToSummaries(
            sessionId: "s-2",
            title: "Fresh Title",
            to: [existing],
            loadedSession: loaded,
            deletedIds: []
        )
        #expect(prepended.map(\.sessionId) == ["s-2", "s-1"])
        #expect(prepended[0].title == "Fresh Title")
        #expect(prepended[0].cwd == "/repo/b")

        // 空タイトルや削除済みセッションは無視される
        #expect(
            applySessionInfoUpdateToSummaries(
                sessionId: "s-1",
                title: "   ",
                to: [existing],
                loadedSession: nil,
                deletedIds: []
            ) == [existing]
        )
        #expect(
            applySessionInfoUpdateToSummaries(
                sessionId: "s-2",
                title: "Ignored",
                to: [existing],
                loadedSession: loaded,
                deletedIds: ["s-2"]
            ) == [existing]
        )
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newlyCreatedSessionAppearsInSessionListImmediatelyAndSurvivesRefresh() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }
        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }

        // session/new 直後（プロンプト送信前）でも一覧の先頭に表示される
        #expect(store.sessions.first?.sessionId == sessionId)
        #expect(store.sessions.first?.cwd == "/tmp")

        // refreshSessions を呼んでも一覧から消えない
        await store.refreshSessions()
        #expect(store.sessions.first?.sessionId == sessionId)
        #expect(store.sessions.filter { $0.sessionId == sessionId }.count == 1)

        // 1 ターン実行後は重複せずに ACP 側のタイトルで一覧に表示される
        store.composerText = "reply with just OK"
        store.sendCurrentPrompt()
        let isTurnFinished = {
            let session = store.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        await store.refreshSessions()
        let matching = store.sessions.filter { $0.sessionId == sessionId }
        #expect(matching.count == 1)
        if let summary = matching.first {
            #expect(!summary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            await store.deleteSession(summary)
        } else {
            await store.deleteSession(ACPSessionSummary(sessionId: sessionId, cwd: "/tmp", title: "", updatedAt: nil))
        }
        #expect(!store.sessions.contains { $0.sessionId == sessionId })
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func deletedSessionStaysOutOfSessionListAfterRefresh() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let store = HypergravityStore()
        defer { store.disconnect() }
        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }
        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }
        // タイトル付きで session/list に載るよう、1 ターン実行する
        store.composerText = "reply with just OK"
        store.sendCurrentPrompt()
        let isTurnFinished = {
            let session = store.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        await store.refreshSessions()
        guard let summary = store.sessions.first(where: { $0.sessionId == sessionId }) else {
            Issue.record("Expected session to be listed")
            return
        }

        await store.deleteSession(summary)
        await store.refreshSessions()

        #expect(!store.sessions.contains { $0.sessionId == sessionId })
        #expect(store.loadedSessions[sessionId] == nil)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newSessionAppliesDraftConfigOptionsIncludingInheritedAndModelDependentValues() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        var createdSessionIds: [String] = []
        defer {
            let ids = createdSessionIds
            if !ids.isEmpty, let agyPath = resolveAgyExecutablePath(
                environment: env,
                homeDirectory: home,
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
            ) {
                let cleanupClient = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
                Task {
                    for sid in ids {
                        try? await cleanupClient.deleteConversation(sessionId: sid)
                    }
                }
            }
        }

        // 1. Start a new draft, explicitly override model and mode, and create session.
        store.startNewSessionDraft()
        store.setConfigOption(configId: "model", value: "gemini-4-neon")
        store.setConfigOption(configId: "mode", value: "auto")
        await store.createNewSession(cwd: "/tmp")

        guard let firstSession = store.activeSession else {
            Issue.record("Expected firstSession to be created")
            return
        }
        createdSessionIds.append(firstSession.sessionId)

        let firstValues = Dictionary(uniqueKeysWithValues: firstSession.configOptions.map { ($0.id, $0.currentValue) })
        #expect(firstValues["model"] == "gemini-4-neon")
        #expect(firstValues["mode"] == "auto")

        // 2. Start another draft (inherits model=gemini-4-neon, mode=auto visually without touching them),
        //    only change thought_level to model-dependent "xhigh", and create session.
        store.startNewSessionDraft()
        store.setConfigOption(configId: "thought_level", value: "xhigh")
        await store.createNewSession(cwd: "/tmp")

        guard let secondSession = store.activeSession else {
            Issue.record("Expected secondSession to be created")
            return
        }
        createdSessionIds.append(secondSession.sessionId)

        let secondValues = Dictionary(uniqueKeysWithValues: secondSession.configOptions.map { ($0.id, $0.currentValue) })
        #expect(secondValues["model"] == "gemini-4-neon")
        #expect(secondValues["thought_level"] == "xhigh")
        #expect(secondValues["mode"] == "auto")

        // Clean up synchronously before test returns
        for sid in createdSessionIds {
            if let summary = store.sessions.first(where: { $0.sessionId == sid }) {
                await store.deleteSession(summary)
            } else {
                let dummy = ACPSessionSummary(sessionId: sid, cwd: "/tmp", title: "", updatedAt: nil)
                await store.deleteSession(dummy)
            }
        }
        createdSessionIds.removeAll()
    }

    @Test func configOptionMatchingCategoryMatchesCategoryOrId() {
        let modelByCategory = ACPConfigOption(
            id: "selected_model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "m1",
            options: []
        )
        let thoughtById = ACPConfigOption(
            id: "thought_level",
            name: "Thinking",
            category: nil,
            type: "select",
            currentValue: "medium",
            options: []
        )

        #expect(configOption(matchingCategory: "model", in: [modelByCategory, thoughtById]) == modelByCategory)
        #expect(configOption(matchingCategory: "thought_level", in: [modelByCategory, thoughtById]) == thoughtById)
        #expect(configOption(matchingCategory: "mode", in: [modelByCategory, thoughtById]) == nil)
    }

    @Test func configOptionChoicesAppendsUnknownSelectedValue() {
        let option = ACPConfigOption(
            id: "thought_level",
            name: "Thinking",
            category: "thought_level",
            type: "select",
            currentValue: "medium",
            options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil)
            ]
        )

        #expect(configOptionChoices(for: option, selectedValue: nil).map(\.value) == ["low", "medium"])
        #expect(configOptionChoices(for: option, selectedValue: "low").map(\.value) == ["low", "medium"])
        #expect(configOptionChoices(for: option, selectedValue: "xhigh").map(\.value) == ["low", "medium", "xhigh"])
    }

    @Test func resolvedDraftConfigOptionsAppliesDefaultsAndPrioritizesPendingOverrides() {
        let base = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", type: "select", currentValue: "medium", options: []),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: [])
        ]

        let withDefaults = resolvedDraftConfigOptions(
            base,
            defaultModel: "m2",
            defaultThoughtLevel: "high",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withDefaults) == ["model": "m2", "thought_level": "high", "mode": "default"])

        let withPending = resolvedDraftConfigOptions(
            base,
            defaultModel: "m2",
            defaultThoughtLevel: "high",
            pendingOverrides: ["thought_level": "low"]
        )
        #expect(configValues(of: withPending) == ["model": "m2", "thought_level": "low", "mode": "default"])

        let withoutDefaults = resolvedDraftConfigOptions(
            base,
            defaultModel: nil,
            defaultThoughtLevel: "",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withoutDefaults) == ["model": "m1", "thought_level": "medium", "mode": "default"])
    }

    @Test @MainActor func defaultModelAndThoughtLevelPersistInUserDefaults() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.defaultModel == nil)
        #expect(first.defaultThoughtLevel == nil)

        first.defaultModel = "gemini-4-neon"
        first.defaultThoughtLevel = "high"

        let second = HypergravityStore(userDefaults: defaults)
        #expect(second.defaultModel == "gemini-4-neon")
        #expect(second.defaultThoughtLevel == "high")

        second.defaultModel = nil
        second.defaultThoughtLevel = ""

        let third = HypergravityStore(userDefaults: defaults)
        #expect(third.defaultModel == nil)
        #expect(third.defaultThoughtLevel == nil)
    }

    @Test @MainActor func thoughtTranslationStrategyDefaultsToHighFidelityAndPersists() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.thoughtTranslationStrategy == .highFidelity)

        first.thoughtTranslationStrategy = .lowLatency
        #expect(HypergravityStore(userDefaults: defaults).thoughtTranslationStrategy == .lowLatency)

        defaults.set("unknown", forKey: "Hypergravity.thoughtTranslationStrategy")
        #expect(HypergravityStore(userDefaults: defaults).thoughtTranslationStrategy == .highFidelity)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newSessionAppliesConfiguredDefaultModelAndThoughtLevel() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        store.defaultModel = "gemini-4-neon"
        store.defaultThoughtLevel = "xhigh"

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }

        let values = configValues(of: store.loadedSessions[sessionId]?.configOptions ?? [])
        #expect(values["model"] == "gemini-4-neon")
        #expect(values["thought_level"] == "xhigh")

        if let summary = store.sessions.first(where: { $0.sessionId == sessionId }) {
            await store.deleteSession(summary)
        } else {
            await store.deleteSession(ACPSessionSummary(sessionId: sessionId, cwd: "/tmp", title: "", updatedAt: nil))
        }
    }

    @Test func configOptionsForModelSelectsModelSpecificOrAgentDefault() {
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ])
        ]
        let neonOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-4-neon", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil),
                ACPConfigChoice(value: "xhigh", name: "Extra", description: nil)
            ])
        ]
        let byModel = [
            "gemini-3.1-pro": proOptions,
            "gemini-4-neon": neonOptions
        ]

        #expect(configOptionsForModel("gemini-4-neon", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == neonOptions)
        #expect(configOptionsForModel("unknown-model", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == nil)
        #expect(configOptionsForModel(nil, agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == proOptions)
        #expect(configOptionsForModel("", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == proOptions)
        #expect(configOptionsForModel(nil, agentDefaultConfigOptions: [], configOptionsByModel: byModel) == nil)
    }

    @Test func reconciledThoughtLevelClearsIncompatibleAndPreservesValidOrUnknown() {
        let proOptions = [
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ])
        ]
        let noThoughtOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: [])
        ]

        #expect(reconciledThoughtLevel("xhigh", forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("medium", forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("high", forModelConfigOptions: proOptions) == "high")
        #expect(reconciledThoughtLevel("low", forModelConfigOptions: noThoughtOptions) == nil)
        #expect(reconciledThoughtLevel("xhigh", forModelConfigOptions: nil) == "xhigh")
        #expect(reconciledThoughtLevel(nil, forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("", forModelConfigOptions: proOptions) == nil)
    }

    @Test func pruneIncompatibleOverridesDropsUnsupportedChoicesAndKeepsValidOnes() {
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: [
                ACPConfigChoice(value: "gemini-3.1-pro", name: "Gemini 3.1 Pro", description: nil),
                ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)
            ]),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: [
                ACPConfigChoice(value: "default", name: "Default", description: nil),
                ACPConfigChoice(value: "plan", name: "Plan", description: nil)
            ])
        ]

        let prunedIncompatible = pruneIncompatibleOverrides(
            ["model": "gemini-3.1-pro", "thought_level": "xhigh", "mode": "plan"],
            for: proOptions
        )
        #expect(prunedIncompatible == ["model": "gemini-3.1-pro", "mode": "plan"])

        let keptCompatible = pruneIncompatibleOverrides(
            ["model": "gemini-3.1-pro", "thought_level": "high", "mode": "plan"],
            for: proOptions
        )
        #expect(keptCompatible == ["model": "gemini-3.1-pro", "thought_level": "high", "mode": "plan"])
    }

    @Test func resolvedDraftConfigOptionsUsesModelSpecificThoughtChoicesAndClampsIncompatibleValues() {
        let modelChoices = [
            ACPConfigChoice(value: "gemini-3.1-pro", name: "Gemini 3.1 Pro", description: nil),
            ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)
        ]
        let modeChoices = [
            ACPConfigChoice(value: "default", name: "Default", description: nil),
            ACPConfigChoice(value: "accept-edits", name: "Accept edits", description: nil)
        ]
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: modelChoices),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "accept-edits", options: modeChoices)
        ]
        let neonOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-4-neon", options: modelChoices),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil),
                ACPConfigChoice(value: "xhigh", name: "Extra", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: modeChoices)
        ]
        let byModel = [
            "gemini-3.1-pro": proOptions,
            "gemini-4-neon": neonOptions
        ]

        // Default model = neon while cached base is pro -> gets neon's thought_level choices, keeps inherited mode
        let neonDraft = resolvedDraftConfigOptions(
            proOptions,
            configOptionsByModel: byModel,
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: [:]
        )
        #expect(configValues(of: neonDraft) == ["model": "gemini-4-neon", "thought_level": "xhigh", "mode": "accept-edits"])
        #expect(configOption(matchingCategory: "thought_level", in: neonDraft)?.options.map(\.value) == ["low", "medium", "high", "xhigh"])

        // Pending override switches to pro while defaultThoughtLevel is xhigh -> clamps to pro's valid default ("low")
        let switchedToPro = resolvedDraftConfigOptions(
            neonOptions,
            configOptionsByModel: byModel,
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: ["model": "gemini-3.1-pro"]
        )
        #expect(configValues(of: switchedToPro) == ["model": "gemini-3.1-pro", "thought_level": "low", "mode": "default"])
        #expect(configOption(matchingCategory: "thought_level", in: switchedToPro)?.options.map(\.value) == ["low", "high"])

        // Without model catalog loaded yet, preserves defaultThoughtLevel so createNewSession can apply model then thought_level
        let withoutCatalog = resolvedDraftConfigOptions(
            proOptions,
            configOptionsByModel: [:],
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withoutCatalog) == ["model": "gemini-4-neon", "thought_level": "xhigh", "mode": "accept-edits"])
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func loadModelConfigOptionsProvidesModelSpecificThoughtLevelsAndReconcilesDefaults() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        await store.loadModelConfigOptionsIfNeeded()

        let modelChoices = store.availableModelConfigOption?.options.map(\.value) ?? []
        #expect(!modelChoices.isEmpty)

        var thoughtChoicesByModel: [String: [String]] = [:]
        for modelId in modelChoices {
            store.defaultModel = modelId
            thoughtChoicesByModel[modelId] = store.availableThoughtLevelConfigOption?.options.map(\.value) ?? []
        }

        // Find a pair of models where widerModel supports a thought_level value that narrowerModel does not
        var pair: (wider: String, narrower: String, incompatible: String, shared: String?)?
        for wider in modelChoices {
            let widerChoices = thoughtChoicesByModel[wider] ?? []
            guard !widerChoices.isEmpty else { continue }
            for narrower in modelChoices where narrower != wider {
                let narrowerChoices = thoughtChoicesByModel[narrower] ?? []
                guard !narrowerChoices.isEmpty else { continue }
                let narrowerSet = Set(narrowerChoices)
                if let incompatible = widerChoices.first(where: { !narrowerSet.contains($0) }) {
                    let shared = widerChoices.first(where: { narrowerSet.contains($0) })
                    pair = (wider: wider, narrower: narrower, incompatible: incompatible, shared: shared)
                    break
                }
            }
            if pair != nil { break }
        }

        let matched = try #require(pair, "Expected agy to expose models with differing thought_level choices")
        let widerChoices = try #require(thoughtChoicesByModel[matched.wider])
        let narrowerChoices = try #require(thoughtChoicesByModel[matched.narrower])

        store.defaultModel = matched.wider
        #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == widerChoices)

        store.defaultThoughtLevel = matched.incompatible
        store.defaultModel = matched.narrower
        #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == narrowerChoices)
        #expect(store.defaultThoughtLevel == nil)

        if let shared = matched.shared {
            store.defaultThoughtLevel = shared
            store.defaultModel = matched.wider
            #expect(store.defaultThoughtLevel == shared)
            #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == widerChoices)
        } else {
            store.defaultModel = matched.wider
        }

        // New session draft also reflects per-model thought_level options and updates on model switch
        store.startNewSessionDraft()
        #expect(configOption(matchingCategory: "thought_level", in: store.draftConfigOptions)?.options.map(\.value) == widerChoices)
        store.setConfigOption(configId: "thought_level", value: matched.incompatible)
        #expect(configValues(of: store.draftConfigOptions)["thought_level"] == matched.incompatible)

        store.setConfigOption(configId: "model", value: matched.narrower)
        let draftThought = configOption(matchingCategory: "thought_level", in: store.draftConfigOptions)
        #expect(draftThought?.options.map(\.value) == narrowerChoices)
        #expect(draftThought?.currentValue != matched.incompatible)
    }
}

struct GlobalRulesTests {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-global-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func fileURLPointsToGeminiMarkdownInHome() {
        #expect(globalRulesFileURL(homeDirectory: "/Users/me").path == "/Users/me/.gemini/GEMINI.md")
    }

    @Test func missingFileLoadsAsEmptyAndSaveCreatesIt() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = globalRulesFileURL(homeDirectory: home.path)

        #expect(try loadGlobalRules(at: url) == "")

        try saveGlobalRules("be bold\n日本語で答える\n", to: url)
        #expect(try loadGlobalRules(at: url) == "be bold\n日本語で答える\n")
    }

    @Test func saveThroughSymlinkKeepsTheLinkAndWritesItsTarget() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let shared = home.appendingPathComponent("CLAUDE.md")
        try "old".write(to: shared, atomically: true, encoding: .utf8)
        let url = globalRulesFileURL(homeDirectory: home.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: shared)

        try saveGlobalRules("new", to: url)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == shared.path)
        #expect(try String(contentsOf: shared, encoding: .utf8) == "new")
    }
}

struct MCPConfigTests {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-mcp-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func fileURLPointsToGeminiMCPConfigInHome() {
        #expect(
            mcpConfigFileURL(homeDirectory: "/Users/me").path
                == "/Users/me/.gemini/config/mcp_config.json"
        )
    }

    @Test func parseMCPConfigHandlesStdioHttpLegacyServerUrlDisabledAndSorting() throws {
        let json = """
        {
          "mcpServers": {
            "xcode": {
              "command": "xcrun",
              "args": ["mcpbridge"],
              "env": {"FOO": "bar"},
              "disabled": false
            },
            "context7": {
              "url": "https://mcp.context7.com/mcp",
              "headers": {"Authorization": "Bearer token"},
              "disabled": true
            },
            "legacy-remote": {
              "serverUrl": "https://legacy.example.com/mcp"
            }
          }
        }
        """

        let servers = try parseMCPConfig(data: Data(json.utf8))
        #expect(servers.map(\.name) == ["context7", "legacy-remote", "xcode"])

        let context7 = servers[0]
        #expect(context7.isLocal == false)
        #expect(context7.isEnabled == false)
        #expect(context7.summaryText == "https://mcp.context7.com/mcp")

        let legacy = servers[1]
        #expect(legacy.isLocal == false)
        #expect(legacy.isEnabled == true)
        #expect(legacy.summaryText == "https://legacy.example.com/mcp")

        let xcode = servers[2]
        #expect(xcode.isLocal == true)
        #expect(xcode.isEnabled == true)
        #expect(xcode.summaryText == "xcrun mcpbridge")
    }

    @Test func parseMCPConfigTreatsEmptyDataAndMissingServersAsEmpty() throws {
        #expect(try parseMCPConfig(data: Data()).isEmpty)
        #expect(try parseMCPConfig(data: Data("  \n\t ".utf8)).isEmpty)
        #expect(try parseMCPConfig(data: Data("{}".utf8)).isEmpty)
    }

    @Test func parseMCPConfigAcceptsCommentsAndTrailingCommas() throws {
        let json = """
        {
          // agy accepts comments and trailing commas
          "mcpServers": {
            "db": { "command": "${PLUGIN_ROOT}/bin/db", "args": ["--ro",], },
            /* remote */
            "web": { "url": "https://example.com/mcp" },
          },
        }
        """

        let servers = try parseMCPConfig(data: Data(json.utf8))
        #expect(servers.map(\.name) == ["db", "web"])
        #expect(servers[0].summaryText == "${PLUGIN_ROOT}/bin/db --ro")
    }

    @Test func loadMCPConfigSectionHandlesMissingValidAndInvalidFiles() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = mcpConfigFileURL(homeDirectory: home.path)

        let missing = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(missing.servers.isEmpty)
        #expect(missing.loadError == nil)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try #"{ "mcpServers": { "xcode": { "command": "xcrun", "args": ["mcpbridge"] } } }"#
            .write(to: url, atomically: true, encoding: .utf8)

        let global = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(global.servers.map(\.name) == ["xcode"])
        #expect(global.loadError == nil)

        let plugin = loadMCPConfigSection(
            configURL: url,
            plugin: AgyPlugin(name: "kit", enabled: false, path: "/p/kit")
        )
        #expect(plugin.servers.map(\.name) == ["kit_xcode"])
        #expect(plugin.isEnabled == false)

        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        let invalid = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(invalid.servers.isEmpty)
        #expect(invalid.loadError != nil)
    }

    @Test func pluginMCPConfigURLPointsInsidePluginDirectory() {
        #expect(
            AgyPlugin(name: "kit", enabled: true, path: "/Users/me/.gemini/config/plugins/kit").mcpConfigURL.path
                == "/Users/me/.gemini/config/plugins/kit/mcp_config.json"
        )
    }

    @Test func parseAgyPluginListDecodesAndSortsByName() throws {
        let json = """
        [
          { "name": "zeta", "enabled": false, "path": "/p/zeta" },
          { "name": "alpha", "enabled": true, "path": "/p/alpha" }
        ]
        """
        #expect(try parseAgyPluginList(data: Data(json.utf8)) == [
            AgyPlugin(name: "alpha", enabled: true, path: "/p/alpha"),
            AgyPlugin(name: "zeta", enabled: false, path: "/p/zeta"),
        ])
        #expect(try parseAgyPluginList(data: Data("[]".utf8)).isEmpty)
    }

    @Test func loadAgyPluginsRunsPluginListAndReportsFailures() async throws {
        let dir = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: dir) }

        // agy の代わりに、受け取った引数を検証して JSON を返す実行ファイル
        let script = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        [ "$*" = "plugin list --json" ] || exit 3
        echo '[{"name":"kit","enabled":true,"path":"/p/kit"}]'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(try await loadAgyPlugins(agyPath: script.path) == [
            AgyPlugin(name: "kit", enabled: true, path: "/p/kit"),
        ])

        let failing = dir.appendingPathComponent("agy-failing")
        try "#!/bin/sh\necho 'not signed in' >&2\nexit 2\n".write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        let error = await #expect(throws: ACPClientError.self) {
            try await loadAgyPlugins(agyPath: failing.path)
        }
        #expect(error?.localizedDescription.contains("not signed in") == true)
    }

    @Test func filterMCPConfigSectionsDropsSectionsWithoutMatchesButKeepsErrors() {
        let global = MCPConfigSection(
            plugin: nil,
            configURL: URL(fileURLWithPath: "/g/mcp_config.json"),
            servers: [
                MCPServerEntry(
                    id: "xcode",
                    transport: .stdio(command: "xcrun", args: ["mcpbridge"], env: [:]),
                    isDisabled: false
                ),
            ],
            loadError: nil
        )
        let plugin = MCPConfigSection(
            plugin: AgyPlugin(name: "kit", enabled: true, path: "/p/kit"),
            configURL: URL(fileURLWithPath: "/p/kit/mcp_config.json"),
            servers: [
                MCPServerEntry(
                    id: "kit_web",
                    transport: .http(url: "https://example.com/mcp", headers: [:]),
                    isDisabled: false
                ),
            ],
            loadError: nil
        )
        let emptyPlugin = MCPConfigSection(
            plugin: AgyPlugin(name: "rules-only", enabled: true, path: "/p/rules-only"),
            configURL: URL(fileURLWithPath: "/p/rules-only/mcp_config.json"),
            servers: [],
            loadError: nil
        )
        let broken = MCPConfigSection(
            plugin: AgyPlugin(name: "broken", enabled: true, path: "/p/broken"),
            configURL: URL(fileURLWithPath: "/p/broken/mcp_config.json"),
            servers: [],
            loadError: "invalid"
        )
        let sections = [global, plugin, emptyPlugin, broken]

        #expect(filterMCPConfigSections(sections, filter: .all, query: "").map(\.id) == [global.id, plugin.id, broken.id])
        #expect(filterMCPConfigSections(sections, filter: .remote, query: "").map(\.id) == [plugin.id, broken.id])
        let searched = filterMCPConfigSections(sections, filter: .all, query: "bridge")
        #expect(searched.map(\.id) == [global.id, broken.id])
        #expect(searched[0].servers.map(\.name) == ["xcode"])
    }

    @Test func filterMCPServersFiltersByTransportAndQuery() {
        let servers = [
            MCPServerEntry(
                id: "xcode",
                transport: .stdio(command: "xcrun", args: ["mcpbridge"], env: [:]),
                isDisabled: false
            ),
            MCPServerEntry(
                id: "context7",
                transport: .http(url: "https://mcp.context7.com/mcp", headers: [:]),
                isDisabled: false
            ),
        ]

        #expect(filterMCPServers(servers, filter: .all, query: "").map(\.name) == ["xcode", "context7"])
        #expect(filterMCPServers(servers, filter: .local, query: "").map(\.name) == ["xcode"])
        #expect(filterMCPServers(servers, filter: .remote, query: "").map(\.name) == ["context7"])
        #expect(filterMCPServers(servers, filter: .all, query: "BRIDGE").map(\.name) == ["xcode"])
        #expect(filterMCPServers(servers, filter: .all, query: "context7").map(\.name) == ["context7"])
        #expect(filterMCPServers(servers, filter: .local, query: "context7").isEmpty)
    }
}

@Suite
struct SessionRailTests {
    @Test func parseUsageUpdateIncludesOptionalCost() {
        let withCost = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"usage_update","used":53000,"size":200000,"cost":{"amount":0.18,"currency":"USD"}}}}
        """
        guard case .sessionUpdate("s-1", .usageUpdate(let usageWithCost)) = parseACPMessage(from: Data(withCost.utf8)) else {
            Issue.record("Expected usageUpdate with cost")
            return
        }
        #expect(usageWithCost == ACPUsage(used: 53_000, size: 200_000, cost: ACPCost(amount: 0.18, currency: "USD")))

        let withoutCost = """
        {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"usage_update","used":12000,"size":1048576}}}
        """
        guard case .sessionUpdate("s-1", .usageUpdate(let usageWithoutCost)) = parseACPMessage(from: Data(withoutCost.utf8)) else {
            Issue.record("Expected usageUpdate without cost")
            return
        }
        #expect(usageWithoutCost == ACPUsage(used: 12_000, size: 1_048_576, cost: nil))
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

    @Test func loadLocalThumbnailImageReturnsNilForMissingFileOrDirectoryAndLoadsExistingImage() throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-missing-\(UUID().uuidString).png")
        #expect(loadLocalThumbnailImage(from: missingURL) == nil)
        #expect(loadLocalThumbnailImage(from: FileManager.default.temporaryDirectory) == nil)

        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        let existingURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-existing-\(UUID().uuidString).png")
        try pngData.write(to: existingURL)
        defer { try? FileManager.default.removeItem(at: existingURL) }

        let loaded = loadLocalThumbnailImage(from: existingURL)
        #expect(loaded != nil)
        #expect(loaded?.size == NSSize(width: 1, height: 1))
    }

    @Test func parsePromptResponseExtractsUsageAndStopReason() {
        let json = """
        {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"inputTokens":2160,"outputTokens":479,"cachedReadTokens":11335,"cachedWriteTokens":0,"thoughtTokens":231,"totalTokens":13974}}}
        """
        guard case .response(_, let result, nil) = parseACPMessage(from: Data(json.utf8)) else {
            Issue.record("Expected JSON-RPC response")
            return
        }
        let parsed = parsePromptResponse(from: result)
        #expect(parsed.stopReason == "end_turn")
        #expect(
            parsed.usage == ACPPromptUsage(
                inputTokens: 2160,
                outputTokens: 479,
                thoughtTokens: 231,
                cachedReadTokens: 11335,
                cachedWriteTokens: 0,
                totalTokens: 13974
            )
        )

        let emptyParsed = parsePromptResponse(from: .object(["stopReason": .string("cancelled")]))
        #expect(emptyParsed.stopReason == "cancelled")
        #expect(emptyParsed.usage == nil)
    }

    @Test func responseMetricsTracksTTFTAndWeightedTokensPerSecondAcrossTurns() {
        var state = SessionState(sessionId: "s-perf", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1ターン目: 非トークンイベントやリプレイ (receivedAt == nil) は TTFT に影響しない
        state = beginPromptMetrics(in: state, sentAt: t0)
        state = applySessionUpdate(
            .sessionInfoUpdate(title: "Title"),
            to: state,
            receivedAt: t0.addingTimeInterval(0.5)
        )
        state = applySessionUpdate(
            .agentMessageChunk("replayed"),
            to: state,
            receivedAt: nil
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == nil)

        // 最初の thought チャンクで TTFT が確定し、後続チャンクでは上書きされない
        state = applySessionUpdate(
            .agentThoughtChunk("Thinking..."),
            to: state,
            receivedAt: t0.addingTimeInterval(1.5)
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == nil)

        // 2つ目のチャンクが到着すると進行中でも推測 TPS を算出する ("Answer" = 6 bytes -> 2 tokens / 1.0s = 2.0 tok/s)
        state = applySessionUpdate(
            .agentMessageChunk("Answer"),
            to: state,
            receivedAt: t0.addingTimeInterval(2.5)
        )
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == 2.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // ターン完了: 実測 usage が来たら確定値に切り替わる (generationDuration = 5.5 - 1.5 = 4.0s, outputTokens = 400 -> 100 tok/s)
        state = finishPromptMetrics(
            in: state,
            completedAt: t0.addingTimeInterval(5.5),
            usage: ACPPromptUsage(inputTokens: 1000, outputTokens: 400, totalTokens: 1400)
        )
        #expect(state.responseMetrics.responseCount == 1)
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.5)
        #expect(state.responseMetrics.averageTokensPerSecond == 100.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == false)

        // 2ターン目: toolCall が最初のトークンになるケース
        let t1 = t0.addingTimeInterval(10.0)
        state = beginPromptMetrics(in: state, sentAt: t1)
        let tool = ToolCallState(
            toolCallId: "tool-1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .inProgress,
            outputText: nil
        )
        state = applySessionUpdate(.toolCall(tool), to: state, receivedAt: t1.addingTimeInterval(0.5))
        // 進行中の TTFT も平均に反映: (1.5 + 0.5) / 2 = 1.0s
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.0)
        #expect(state.responseMetrics.latestTimeToFirstToken == 0.5)

        // ターン完了: generationDuration = 2.5 - 0.5 = 2.0s, outputTokens = 100 -> 50 tok/s
        // セッション全体の加重平均 TPS = (400 + 100) / (4.0 + 2.0) = 500 / 6.0
        state = finishPromptMetrics(
            in: state,
            completedAt: t1.addingTimeInterval(2.5),
            usage: ACPPromptUsage(inputTokens: 1500, outputTokens: 100, totalTokens: 1600)
        )
        #expect(state.responseMetrics.responseCount == 2)
        #expect(state.responseMetrics.averageTimeToFirstToken == 1.0)
        #expect(state.responseMetrics.latestTokensPerSecond == 50.0)
        if let avgTPS = state.responseMetrics.averageTokensPerSecond {
            #expect(abs(avgTPS - (500.0 / 6.0)) < 0.001)
        } else {
            Issue.record("Expected averageTokensPerSecond")
        }

        // エラー等でキャンセルされた進行中ターンは既存サンプルを保ったまま破棄される
        state = beginPromptMetrics(in: state, sentAt: t1.addingTimeInterval(10.0))
        state = cancelPromptMetrics(in: state)
        #expect(state.responseMetrics.activePrompt == nil)
        #expect(state.responseMetrics.responseCount == 2)
    }

    @Test func formatPerformanceMetricsHandlesBoundaries() {
        #expect(formatTimeToFirstToken(0) == "0 ms")
        #expect(formatTimeToFirstToken(0.425) == "425 ms")
        #expect(formatTimeToFirstToken(0.9996) == "1.00 s")
        #expect(formatTimeToFirstToken(1.42) == "1.42 s")
        #expect(formatTimeToFirstToken(12.34) == "12.3 s")

        #expect(formatTokensPerSecond(0) == "0.0 tok/s")
        #expect(formatTokensPerSecond(84.56) == "84.6 tok/s")
        #expect(formatTokensPerSecond(165.4) == "165.4 tok/s")
        #expect(formatTokensPerSecond(42.34, isEstimated: true) == "~42.3 tok/s")
    }

    @Test func responseMetricsEstimatesTokensPerSecondFromThoughtChunksAndFallbacks() {
        var state = SessionState(sessionId: "s-thought", cwd: "/repo")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1ターン目: 思考チャンクのみストリーミング中でも推測 TPS が表示される
        state = beginPromptMetrics(in: state, sentAt: t0)
        let chunk40Bytes = String(repeating: "a", count: 40) // 10 tokens
        let chunk80Bytes = String(repeating: "b", count: 80) // 20 tokens
        state = applySessionUpdate(.agentThoughtChunk(chunk40Bytes), to: state, receivedAt: t0.addingTimeInterval(2.0))
        #expect(state.responseMetrics.averageTimeToFirstToken == 2.0)
        #expect(state.responseMetrics.averageTokensPerSecond == nil)

        // 2つ目の思考チャンクが 2 秒後に到着 -> 20 tokens / 2.0s = 10.0 tok/s
        state = applySessionUpdate(.agentThoughtChunk(chunk80Bytes), to: state, receivedAt: t0.addingTimeInterval(4.0))
        #expect(state.responseMetrics.averageTokensPerSecond == 10.0)
        #expect(state.responseMetrics.latestTokensPerSecond == 10.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // usage なしで完了しても思考チャンク全体の推測トークン数でフォールバック (120 bytes -> 30 tokens / 3.0s = 10.0 tok/s)
        state = finishPromptMetrics(in: state, completedAt: t0.addingTimeInterval(5.0), usage: nil)
        #expect(state.responseMetrics.responseCount == 1)
        #expect(state.responseMetrics.averageTokensPerSecond == 10.0)
        #expect(state.responseMetrics.isTokensPerSecondEstimated == true)

        // 2ターン目: outputTokens == 0 でも thoughtTokens > 0 なら実測値として採用
        let t1 = t0.addingTimeInterval(10.0)
        state = beginPromptMetrics(in: state, sentAt: t1)
        state = applySessionUpdate(.agentThoughtChunk(chunk40Bytes), to: state, receivedAt: t1.addingTimeInterval(1.0))
        state = finishPromptMetrics(
            in: state,
            completedAt: t1.addingTimeInterval(3.0),
            usage: ACPPromptUsage(inputTokens: 500, outputTokens: 0, thoughtTokens: 60, totalTokens: 560)
        )
        #expect(state.responseMetrics.latestTokensPerSecond == 30.0)
    }

    @Test func windowNavigationTitleReflectsActiveSessionAndState() {
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: false,
                isConnected: true,
                activeSessionTitle: "PR状態のサイドバー表示追加"
            ) == "PR状態のサイドバー表示追加"
        )
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: false,
                isConnected: true,
                activeSessionTitle: "  Trimmed Title  \n"
            ) == "Trimmed Title"
        )
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: false,
                isConnected: true,
                activeSessionTitle: "   "
            ) == "Hypergravity"
        )
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: false,
                isConnected: true,
                activeSessionTitle: nil
            ) == String(localized: "New Session")
        )
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: false,
                isConnected: false,
                activeSessionTitle: "Ignored While Disconnected"
            ) == "Hypergravity"
        )
        #expect(
            windowNavigationTitle(
                isShowingMCPServers: true,
                isConnected: true,
                activeSessionTitle: "Active Session"
            ) == String(localized: "MCP Servers")
        )
    }

    @Test func partitionSessionsByArchiveSplitsPreservingOrder() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp", title: "One", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp", title: "Two", updatedAt: nil)
        let s3 = ACPSessionSummary(sessionId: "s3", cwd: "/tmp", title: "Three", updatedAt: nil)
        let all = [s1, s2, s3]

        let noneArchived = partitionSessionsByArchive(all, archivedIds: [])
        #expect(noneArchived.active.map(\.sessionId) == ["s1", "s2", "s3"])
        #expect(noneArchived.archived.isEmpty)

        let mixed = partitionSessionsByArchive(all, archivedIds: ["s2", "unknown"])
        #expect(mixed.active.map(\.sessionId) == ["s1", "s3"])
        #expect(mixed.archived.map(\.sessionId) == ["s2"])

        let allArchived = partitionSessionsByArchive(all, archivedIds: ["s1", "s2", "s3"])
        #expect(allArchived.active.isEmpty)
        #expect(allArchived.archived.map(\.sessionId) == ["s1", "s2", "s3"])
    }

    @Test func prunedArchivedSessionIdsRemovesStaleEntries() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp", title: "One", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp", title: "Two", updatedAt: nil)

        #expect(prunedArchivedSessionIds(["s1", "stale"], validSessions: [s1, s2]) == ["s1"])
        #expect(prunedArchivedSessionIds([], validSessions: [s1, s2]).isEmpty)
        #expect(prunedArchivedSessionIds(["s1"], validSessions: []).isEmpty)
    }

    @Test @MainActor func storeArchiveAndUnarchivePersistsAndClearsActiveSession() async {
        let suiteName = "HypergravityTests.Archive.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/b", title: "Second", updatedAt: nil)
        store.sessions = [s1, s2]
        store.loadedSessions["s1"] = SessionState(sessionId: "s1", cwd: "/tmp/a", title: "First", updatedAt: nil)
        store.activeSessionId = "s1"

        await store.archiveSession(s1)

        #expect(store.archivedSessionIds == ["s1"])
        #expect(store.activeSessions.map(\.sessionId) == ["s2"])
        #expect(store.archivedSessions.map(\.sessionId) == ["s1"])
        #expect(store.loadedSessions["s1"] == nil)
        #expect(store.activeSessionId == nil)

        let restoredStore = HypergravityStore(userDefaults: defaults)
        #expect(restoredStore.archivedSessionIds == ["s1"])

        store.unarchiveSession(s1)

        #expect(store.archivedSessionIds.isEmpty)
        #expect(store.activeSessions.map(\.sessionId) == ["s1", "s2"])
        #expect(store.archivedSessions.isEmpty)
        #expect(store.activeSessionId == nil)
        #expect(defaults.stringArray(forKey: "Hypergravity.archivedSessionIds") == nil)
    }

    @Test func groupSessionsByProjectPreservesOrderAndMergesWorktrees() {
        let baseDir = "/Users/dev/.hypergravity/worktrees"
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/Users/dev/hypergravity/", title: "Main HG", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/Users/dev/wanderland", title: "WL 1", updatedAt: nil)
        let s3 = ACPSessionSummary(
            sessionId: "s3",
            cwd: "\(baseDir)/hypergravity/keen-fjord-fbf3",
            title: "Linked WT",
            updatedAt: nil
        )
        let s4 = ACPSessionSummary(
            sessionId: "s4",
            cwd: "\(baseDir)/hypergravity/deleted-wt-1234",
            title: "Orphaned WT",
            updatedAt: nil
        )
        let s5 = ACPSessionSummary(sessionId: "s5", cwd: "/Users/dev/wanderland", title: "WL 2", updatedAt: nil)
        let s6 = ACPSessionSummary(sessionId: "s6", cwd: "   ", title: "No Cwd", updatedAt: nil)

        let resolvedRoots = [
            "\(baseDir)/hypergravity/keen-fjord-fbf3": "/Users/dev/hypergravity"
        ]

        let groups = groupSessionsByProject(
            [s1, s2, s3, s4, s5, s6],
            resolvedRoots: resolvedRoots,
            worktreesBaseDirectory: baseDir
        )

        #expect(groups.count == 3)
        #expect(groups[0].id == "/Users/dev/hypergravity")
        #expect(groups[0].displayName == "hypergravity")
        #expect(groups[0].workspacePath == "/Users/dev/hypergravity")
        #expect(groups[0].sessions.map(\.sessionId) == ["s1", "s3", "s4"])

        #expect(groups[1].id == "/Users/dev/wanderland")
        #expect(groups[1].displayName == "wanderland")
        #expect(groups[1].workspacePath == "/Users/dev/wanderland")
        #expect(groups[1].sessions.map(\.sessionId) == ["s2", "s5"])

        #expect(groups[2].id == "")
        #expect(groups[2].displayName == "")
        #expect(groups[2].workspacePath == nil)
        #expect(groups[2].sessions.map(\.sessionId) == ["s6"])
    }

    @Test func groupSessionsByProjectKeepsDistinctPathsWithSameNameSeparate() {
        let baseDir = "/Users/dev/.hypergravity/worktrees"
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/Users/dev/work/app", title: "Work App", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/Users/dev/personal/app", title: "Personal App", updatedAt: nil)
        let s3 = ACPSessionSummary(
            sessionId: "s3",
            cwd: "\(baseDir)/app/orphan-1",
            title: "Orphan 1",
            updatedAt: nil
        )
        let s4 = ACPSessionSummary(
            sessionId: "s4",
            cwd: "\(baseDir)/app/orphan-2",
            title: "Orphan 2",
            updatedAt: nil
        )

        let groups = groupSessionsByProject([s1, s2, s3, s4], resolvedRoots: [:], worktreesBaseDirectory: baseDir)

        #expect(groups.count == 3)
        #expect(groups[0].id == "/Users/dev/work/app")
        #expect(groups[0].sessions.map(\.sessionId) == ["s1"])
        #expect(groups[1].id == "/Users/dev/personal/app")
        #expect(groups[1].sessions.map(\.sessionId) == ["s2"])
        #expect(groups[2].id == "worktree:app")
        #expect(groups[2].displayName == "app")
        #expect(groups[2].workspacePath == nil)
        #expect(groups[2].sessions.map(\.sessionId) == ["s3", "s4"])
        #expect(groupSessionsByProject([], resolvedRoots: [:], worktreesBaseDirectory: baseDir).isEmpty)
    }

    @Test @MainActor func storeGroupSessionsByProjectDefaultsToTrueAndPersists() {
        let suiteName = "HypergravityTests.GroupByProject.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        #expect(store.groupSessionsByProject == true)

        store.sessions = [
            ACPSessionSummary(sessionId: "s1", cwd: "/tmp/proj-a", title: "A1", updatedAt: nil),
            ACPSessionSummary(sessionId: "s2", cwd: "/tmp/proj-b", title: "B1", updatedAt: nil),
            ACPSessionSummary(sessionId: "s3", cwd: "/tmp/proj-a", title: "A2", updatedAt: nil)
        ]
        store.archivedSessionIds = ["s3"]

        #expect(store.groupedActiveSessions.map(\.displayName) == ["proj-a", "proj-b"])
        #expect(store.groupedActiveSessions[0].sessions.map(\.sessionId) == ["s1"])
        #expect(store.groupedActiveSessions[1].sessions.map(\.sessionId) == ["s2"])

        store.groupSessionsByProject = false
        let restoredStore = HypergravityStore(userDefaults: defaults)
        #expect(restoredStore.groupSessionsByProject == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func connectStaysOnNewSessionDraftWhenNoPreviousSession() async {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        #expect(store.activeSessionId == nil)
        #expect(store.activeSession == nil)
    }
}
