import AppKit
import Foundation
import QuickLookUI
import Testing
@testable import HypergravityKit

@Suite
struct MarkdownTests {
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

    @Test func splitMarkdownBlocksConvertsHTMLBreakTagsInTableCellsToNewlines() {
        let md = """
        | 項目 | 1. 映画館一覧 (`theaters`)<br>補足 | 2. タイムテーブル |
        | --- | --- | --- |
        | eiga.com へのリクエスト | 多い (新宿で約 48 回)<br>・ `theaters/{areaId}.json`：1 回<br/>・ `common.json`：1 回<br />・ `theater/{id}.json`：館数分 | 少ない<BR>・ `movie/{id}.json`<BR />・ `common.json` |
        | エッジケース | A <br> B<br><br>C | コード内の `<br>` と ``<br />`` と \\<br> と <break> |
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .table(MarkdownTable(
                headers: ["項目", "1. 映画館一覧 (`theaters`)\n補足", "2. タイムテーブル"],
                alignments: [.leading, .leading, .leading],
                rows: [
                    [
                        "eiga.com へのリクエスト",
                        "多い (新宿で約 48 回)\n・ `theaters/{areaId}.json`：1 回\n・ `common.json`：1 回\n・ `theater/{id}.json`：館数分",
                        "少ない\n・ `movie/{id}.json`\n・ `common.json`"
                    ],
                    [
                        "エッジケース",
                        "A\nB\n\nC",
                        "コード内の `<br>` と ``<br />`` と \\<br> と <break>"
                    ]
                ]
            ))
        ])

        // 変換後のセルテキストが inlineMarkdown でも改行とインラインコードを保てることも検証
        guard case let .table(table) = blocks.first else {
            Issue.record("Expected table block")
            return
        }
        let rendered = inlineMarkdown(table.rows[0][1])
        #expect(String(rendered.characters) == "多い (新宿で約 48 回)\n・ theaters/{areaId}.json：1 回\n・ common.json：1 回\n・ theater/{id}.json：館数分")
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

    @MainActor
    @Test func inlineMarkdownTextKit1FillsAvailableWidthWithoutBalancedEarlyWrap() {
        let paragraph = "リリースビルドを準備し、二段階評価を実施しています。まず、空白行やレイアウトの欠陥がゼロであることを視覚的に確認するために、複数のスクロールスクリーンショットを撮ります。同時に、xctrace を利用してパフォーマンス指標をプロファイルし、現実的なユーザー操作条件下でスムーズなレンダリングを実現します。"
        let rendered = makeInlineCodeNSAttributedString(
            from: inlineMarkdown(paragraph),
            textStyle: .title3,
            lineSpacing: 3,
            horizontalPadding: 4,
            outerSpacing: 1.5
        )
        let width: CGFloat = 848
        let storage = NSTextStorage(attributedString: rendered)
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: textContainer)

        var lineWidths: [CGFloat] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { _, usedRect, _, _, _ in
            lineWidths.append(usedRect.width)
        }

        // TextKit 2 の均等割り（約 680pt / 848pt ≒ 80%）ではなく、1・2 行目が右端付近（90% 以上）まで埋まること
        #expect(lineWidths.count == 3)
        #expect(lineWidths[0] > width * 0.9)
        #expect(lineWidths[1] > width * 0.9)
    }

    @Test func groupMarkdownSegmentsMergesAdjacentTextBlocksAndKeepsNonTextSeparate() {
        let blocks: [MarkdownBlock] = [
            .heading(level: 2, text: "Title"),
            .prose("Intro"),
            .thematicBreak,
            .list([MarkdownListItem(marker: .bullet, depth: 0, text: "Item")]),
            .code(language: "swift", content: "let a = 1"),
            .prose("After code"),
            .table(MarkdownTable(headers: ["A"], alignments: [.leading], rows: [["1"]])),
            .prose("After table"),
            .image(alt: "pic", url: URL(filePath: "/tmp/pic.png")),
            .prose("End")
        ]

        let segments = groupMarkdownSegments(blocks)
        #expect(segments == [
            .text([
                .heading(level: 2, text: "Title"),
                .prose("Intro"),
                .thematicBreak,
                .list([MarkdownListItem(marker: .bullet, depth: 0, text: "Item")]),
            ]),
            .code(language: "swift", content: "let a = 1"),
            .text([.prose("After code")]),
            .table(MarkdownTable(headers: ["A"], alignments: [.leading], rows: [["1"]])),
            .text([.prose("After table")]),
            .image(alt: "pic", url: URL(filePath: "/tmp/pic.png")),
            .text([.prose("End")]),
        ])
    }

    @Test func makeMarkdownNSAttributedStringCombinesBlocksIntoSingleSelectableString() {
        let md = """
        そのままコピーして送れる形で作成しました。

        ---

        お疲れ様です！ `ugc-map-prototype` の確認です。

        1. **シークレットウィンドウでの再確認**
           - `https://example.com` を開き直す
        2. **組織からの継承ロールの確認**
           - GCP コンソールを開く
           継続行のテキスト

        よろしくお願いいたします！
        """
        let blocks = splitMarkdownBlocks(md)
        let segments = groupMarkdownSegments(blocks)
        #expect(segments.count == 1)

        let ns = makeMarkdownNSAttributedString(from: blocks)
        let expected = [
            "そのままコピーして送れる形で作成しました。",
            "",
            "お疲れ様です！ ugc-map-prototype の確認です。",
            "1. シークレットウィンドウでの再確認",
            "◦ https://example.com を開き直す",
            "2. 組織からの継承ロールの確認",
            "◦ GCP コンソールを開く",
            "継続行のテキスト",
            "よろしくお願いいたします！",
        ].joined(separator: "\n")
        #expect(ns.string == expected)

        let nsString = ns.string as NSString

        // 水平線行の改行文字に .thematicBreak 属性が付いていること
        let firstLineEnd = nsString.range(of: "\n").location
        let breakIndex = firstLineEnd + 1
        #expect(ns.attribute(.thematicBreak, at: breakIndex, effectiveRange: nil) as? Bool == true)

        // インラインコード属性が保持されていること
        let codeRange = nsString.range(of: "ugc-map-prototype")
        #expect(ns.attribute(.inlineCode, at: codeRange.location, effectiveRange: nil) as? Bool == true)

        // 入れ子リストのインデントが親より深いこと
        let parentItemLoc = nsString.range(of: "1. シークレット").location
        let nestedItemLoc = nsString.range(of: "◦ https://example.com").location
        let continuationLoc = nsString.range(of: "継続行のテキスト").location
        let parentStyle = ns.attribute(.paragraphStyle, at: parentItemLoc, effectiveRange: nil) as? NSParagraphStyle
        let nestedStyle = ns.attribute(.paragraphStyle, at: nestedItemLoc, effectiveRange: nil) as? NSParagraphStyle
        let continuationStyle = ns.attribute(.paragraphStyle, at: continuationLoc, effectiveRange: nil) as? NSParagraphStyle

        #expect(parentStyle != nil)
        #expect(nestedStyle != nil)
        #expect(continuationStyle != nil)
        #expect((nestedStyle?.firstLineHeadIndent ?? 0) > (parentStyle?.firstLineHeadIndent ?? 0))
        #expect((nestedStyle?.headIndent ?? 0) > (parentStyle?.headIndent ?? 0))
        // 継続行は 1 行目と同じ本文開始位置（headIndent）に揃うこと
        #expect(continuationStyle?.firstLineHeadIndent == continuationStyle?.headIndent)
        #expect(continuationStyle?.firstLineHeadIndent == nestedStyle?.headIndent)
    }

    @Test func parseMarkdownImageLineAcceptsOnlyLocalImages() {
        #expect(parseMarkdownImageLine("![a](images/a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](file:///a.png") == nil)
        #expect(parseMarkdownImageLine("[a](file:///a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](https://example.com/a.png)") == nil)
        #expect(parseMarkdownImageLine("![a](data:image/png;base64,AAAA)") == nil)
        #expect(parseMarkdownImageLine("  ![a](file:///tmp/a.png)  ")?.url == URL(string: "file:///tmp/a.png"))
        #expect(parseMarkdownImageLine("![a](/tmp/notes (1).png)")?.url == URL(filePath: "/tmp/notes (1).png"))
        #expect(parseMarkdownImageLine("![a](file:///tmp/app/(dashboard)/a.png)")?.url == URL(string: "file:///tmp/app/(dashboard)/a.png"))
        #expect(parseMarkdownImageLine("![a](/tmp/a.png) trailing (note)") == nil)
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

        // conversation:// は対象セッションへの移動として扱う
        #expect(
            timelineLinkAction(for: URL(string: "conversation://6b9ce8e7-1ec1-4335-b03d-13a2492c7279")!)
                == .session("6b9ce8e7-1ec1-4335-b03d-13a2492c7279")
        )
        #expect(
            timelineLinkAction(for: URL(string: "CONVERSATION://AbC-123/")!)
                == .session("AbC-123")
        )
        #expect(
            timelineLinkAction(for: URL(string: "conversation://session-1#step-2")!)
                == .session("session-1")
        )
        #expect(
            timelineLinkAction(for: URL(string: "conversation:///session-2")!)
                == .session("session-2")
        )
        #expect(
            timelineLinkAction(for: URL(string: "conversation:session-3")!)
                == .session("session-3")
        )
        let emptyConversationURL = URL(string: "conversation://")!
        #expect(timelineLinkAction(for: emptyConversationURL) == .confirm(emptyConversationURL))
        let extraPathConversationURL = URL(string: "conversation://session-1/extra")!
        #expect(timelineLinkAction(for: extraPathConversationURL) == .confirm(extraPathConversationURL))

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

    @Test func makeMarkdownListNSAttributedStringPreservesMarkersIndentAndInlineCode() {
        let items = [
            MarkdownListItem(marker: .bullet, depth: 0, text: "親項目 `roles/owner`"),
            MarkdownListItem(marker: .bullet, depth: 1, text: "子項目 `firebaseauth`\n2行目"),
            MarkdownListItem(marker: .ordered("1."), depth: 0, text: "番号付き `foo`"),
        ]
        let rendered = makeMarkdownListNSAttributedString(items: items, indentWidth: 18)

        #expect(rendered.string == "•\t親項目 roles/owner\n◦\t子項目 firebaseauth\u{2028}2行目\n1.\t番号付き foo")

        // インラインコード属性が付与されていること
        var codeSpans: [String] = []
        let nsString = rendered.string as NSString
        rendered.enumerateAttribute(.inlineCode, in: NSRange(location: 0, length: rendered.length)) { value, range, _ in
            if value as? Bool == true {
                codeSpans.append(nsString.substring(with: range))
            }
        }
        #expect(codeSpans == ["roles/owner", "firebaseauth", "foo"])

        // ネストした項目のインデントが親より深いこと
        let childLocation = nsString.range(of: "◦").location
        let parentStyle = rendered.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let childStyle = rendered.attribute(.paragraphStyle, at: childLocation, effectiveRange: nil) as? NSParagraphStyle
        #expect((parentStyle?.firstLineHeadIndent ?? -1) == 0)
        #expect((childStyle?.firstLineHeadIndent ?? 0) == 18)
        #expect((childStyle?.headIndent ?? 0) > (childStyle?.firstLineHeadIndent ?? 0))
    }

    @Test func inlineMarkdownAutoLinksBareAndInlineCodeHTTPURLs() {
        // インラインコードで囲まれた URL 単体がリンクになること（実例再現）
        let codeURLSource = "開発サーバーは `http://localhost:3001` で起動したまま残してあります。"
        let codeURLNS = makeInlineCodeNSAttributedString(from: inlineMarkdown(codeURLSource))
        let codeURLRange = (codeURLNS.string as NSString).range(of: "http://localhost:3001")
        #expect(codeURLNS.attribute(.link, at: codeURLRange.location, effectiveRange: nil) as? URL == URL(string: "http://localhost:3001"))
        #expect(codeURLNS.attribute(.inlineCode, at: codeURLRange.location, effectiveRange: nil) as? Bool == true)

        // 末尾スラッシュ付きのインラインコード URL もリンクになること
        let codeTrailingSlash = makeInlineCodeNSAttributedString(from: inlineMarkdown("`http://localhost:3001/`"))
        #expect(codeTrailingSlash.attribute(.link, at: 0, effectiveRange: nil) as? URL == URL(string: "http://localhost:3001/"))

        // 裸の URL（末尾スラッシュや日本語・句読点隣接を含む）がリンクになること
        let bareSource = "確認用: http://localhost:3001/ と（https://example.com/wiki/Swift_(lang).）や http://127.0.0.1:8080で起動"
        let bareNS = makeInlineCodeNSAttributedString(from: inlineMarkdown(bareSource))
        let bareStr = bareNS.string as NSString
        let localRange = bareStr.range(of: "http://localhost:3001/")
        let wikiRange = bareStr.range(of: "https://example.com/wiki/Swift_(lang)")
        let ipRange = bareStr.range(of: "http://127.0.0.1:8080")
        #expect(bareNS.attribute(.link, at: localRange.location, effectiveRange: nil) as? URL == URL(string: "http://localhost:3001/"))
        #expect(bareNS.attribute(.link, at: wikiRange.location, effectiveRange: nil) as? URL == URL(string: "https://example.com/wiki/Swift_(lang)"))
        #expect(bareNS.attribute(.link, at: NSMaxRange(wikiRange), effectiveRange: nil) == nil)
        #expect(bareNS.attribute(.link, at: ipRange.location, effectiveRange: nil) as? URL == URL(string: "http://127.0.0.1:8080"))
        #expect(bareNS.attribute(.link, at: NSMaxRange(ipRange), effectiveRange: nil) == nil)

        // 明示的な Markdown リンク先を上書きしないこと
        let explicitNS = makeInlineCodeNSAttributedString(from: inlineMarkdown("[http://localhost:3001](https://example.com)"))
        #expect(explicitNS.attribute(.link, at: 0, effectiveRange: nil) as? URL == URL(string: "https://example.com"))

        // URL を含むコマンド片やプレースホルダー、ファイル名はリンクにしないこと
        let nonLinkNS = makeInlineCodeNSAttributedString(from: inlineMarkdown("`curl http://localhost:3001` と `http://...` と README.md"))
        let nonLinkStr = nonLinkNS.string as NSString
        #expect(nonLinkNS.attribute(.link, at: nonLinkStr.range(of: "http://localhost:3001").location, effectiveRange: nil) == nil)
        #expect(nonLinkNS.attribute(.link, at: nonLinkStr.range(of: "http://...").location, effectiveRange: nil) == nil)
        #expect(nonLinkNS.attribute(.link, at: nonLinkStr.range(of: "README.md").location, effectiveRange: nil) == nil)
    }

    @Test func containsInlineCodeDetectsCodeRunsOnly() {
        #expect(!containsInlineCode(inlineMarkdown("通常のテキストと **太字** と [リンク](https://example.com)")))
        #expect(!containsInlineCode(inlineMarkdown("裸のURL: https://example.com/path")))
        #expect(containsInlineCode(inlineMarkdown("コマンド `swift test` を実行")))
        #expect(containsInlineCode(inlineMarkdown("`code`")))
    }

    @MainActor
    @Test func customTextViewsDoNotHijackQuickLookPreviewPanel() {
        let panel = QLPreviewPanel.shared()
        let inlineCodeTextView = InlineCodeNSTextView()
        let composerTextView = ComposerNSTextView()

        // 複数のファイルリンクを含んでいても、QuickLookPreviewController が管理する
        // QLPreviewPanel を NSTextView 自身の Responder Chain 実装で乗っ取らないこと
        let attr = NSMutableAttributedString()
        attr.append(NSAttributedString(string: "a.png\n", attributes: [.link: URL(filePath: "/tmp/a.png")]))
        attr.append(NSAttributedString(string: "HomeView.swift\n", attributes: [.link: URL(filePath: "/tmp/HomeView.swift")]))
        inlineCodeTextView.textStorage?.setAttributedString(attr)

        #expect(inlineCodeTextView.acceptsPreviewPanelControl(panel) == false)
        #expect(composerTextView.acceptsPreviewPanelControl(panel) == false)
    }

    @Test func splitMarkdownBlocksParsesBlockquotesWithListsAndParagraphs() {
        let md = """
        - 閉じた後：演出が表示される
        > 注意点（以前との違い）
        > PR #6282 で外された演出は戻っていません：
        > - ハニカムが塗られる Lottie アニメーション
        >   - 入れ子の補足
        > - 自治体の達成率ピル
        >
        > （※ `spot-check-in.md` には古い記述が残っています）

        ### 2. エリアチェックイン時
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .list([
                MarkdownListItem(marker: .bullet, depth: 0, text: "閉じた後：演出が表示される")
            ]),
            .blockquote([
                .prose("注意点（以前との違い）\nPR #6282 で外された演出は戻っていません："),
                .list([
                    MarkdownListItem(marker: .bullet, depth: 0, text: "ハニカムが塗られる Lottie アニメーション"),
                    MarkdownListItem(marker: .bullet, depth: 1, text: "入れ子の補足"),
                    MarkdownListItem(marker: .bullet, depth: 0, text: "自治体の達成率ピル"),
                ]),
                .prose("（※ `spot-check-in.md` には古い記述が残っています）"),
            ]),
            .heading(level: 3, text: "2. エリアチェックイン時"),
        ])
    }

    @Test func splitMarkdownBlocksParsesNestedBlockquotesAndEdgeCases() {
        let md = """
        > 外側の引用
        > > 入れ子の引用
        >>スペースなしの入れ子
        >
        > ```swift
        > let x = 1
        > ```
        > | A | B |
        > | --- | --- |
        > | 1 | 2 |

           > 3スペース先頭は引用
            > 4スペース先頭は通常本文

        >

        | Col | Val |
        | --- | --- |
        | a | b |
        > 引用内の | パイプ
        """
        let blocks = splitMarkdownBlocks(md)
        #expect(blocks == [
            .blockquote([
                .prose("外側の引用"),
                .blockquote([
                    .prose("入れ子の引用\nスペースなしの入れ子"),
                ]),
                .code(language: "swift", content: "let x = 1"),
                .table(MarkdownTable(headers: ["A", "B"], alignments: [.leading, .leading], rows: [["1", "2"]])),
            ]),
            .blockquote([
                .prose("3スペース先頭は引用"),
            ]),
            .prose("    > 4スペース先頭は通常本文"),
            .table(MarkdownTable(headers: ["Col", "Val"], alignments: [.leading, .leading], rows: [["a", "b"]])),
            .blockquote([
                .prose("引用内の | パイプ"),
            ]),
        ])
    }

    @Test func groupMarkdownSegmentsAndForegroundColorForBlockquotes() {
        let md = """
        前の本文

        > 引用内の本文と [リンク](https://example.com)
        > - 引用内リスト
        > ```bash
        > echo hi
        > ```

        後の本文
        """
        let blocks = splitMarkdownBlocks(md)
        let segments = groupMarkdownSegments(blocks)
        #expect(segments == [
            .text([.prose("前の本文")]),
            .blockquote([
                .text([
                    .prose("引用内の本文と [リンク](https://example.com)"),
                    .list([MarkdownListItem(marker: .bullet, depth: 0, text: "引用内リスト")]),
                ]),
                .code(language: "bash", content: "echo hi"),
            ]),
            .text([.prose("後の本文")]),
        ])

        guard case .blockquote(let innerSegments) = segments[1],
              case .text(let innerTextBlocks) = innerSegments.first else {
            Issue.record("Expected blockquote text segment")
            return
        }
        let ns = makeMarkdownNSAttributedString(from: innerTextBlocks, foregroundColor: .secondaryLabelColor)
        let nsString = ns.string as NSString
        let bodyLoc = nsString.range(of: "引用内の本文").location
        let linkLoc = nsString.range(of: "リンク").location
        let listLoc = nsString.range(of: "引用内リスト").location
        #expect(ns.attribute(.foregroundColor, at: bodyLoc, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
        #expect(ns.attribute(.foregroundColor, at: linkLoc, effectiveRange: nil) as? NSColor == .linkColor)
        #expect(ns.attribute(.foregroundColor, at: listLoc, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    }

    @Test func isMarkdownFileURLRecognizesMarkdownExtensions() {
        #expect(isMarkdownFileURL(URL(filePath: "/tmp/design.md")))
        #expect(isMarkdownFileURL(URL(filePath: "/tmp/README.MD")))
        #expect(isMarkdownFileURL(URL(filePath: "/tmp/spec.markdown")))
        #expect(isMarkdownFileURL(URL(filePath: "/tmp/notes.mdown")))
        #expect(isMarkdownFileURL(URL(filePath: "/tmp/guide.mkd")))

        #expect(!isMarkdownFileURL(URL(filePath: "/tmp/main.swift")))
        #expect(!isMarkdownFileURL(URL(filePath: "/tmp/plain.txt")))
        #expect(!isMarkdownFileURL(URL(filePath: "/tmp/README")))
        #expect(!isMarkdownFileURL(URL(string: "https://example.com/readme.md")!))
    }

    @Test func timelineLinkActionOpensReadableMarkdownFilesInPreviewSheet() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-md-link-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mdFile = tempDir.appending(path: "design doc.md")
        try Data("# Title\n".utf8).write(to: mdFile)
        let upperFile = tempDir.appending(path: "README.MARKDOWN")
        try Data("# README\n".utf8).write(to: upperFile)

        let expectedMD = URL(filePath: mdFile.path(percentEncoded: false))
        #expect(timelineLinkAction(for: mdFile) == .markdownPreview(expectedMD))

        let fragmentURL = URL(string: "\(mdFile.absoluteString)#L10-L20")!
        #expect(timelineLinkAction(for: fragmentURL) == .markdownPreview(expectedMD))

        let expectedUpper = URL(filePath: upperFile.path(percentEncoded: false))
        #expect(timelineLinkAction(for: upperFile) == .markdownPreview(expectedUpper))

        let missingMD = tempDir.appending(path: "missing.md")
        #expect(timelineLinkAction(for: missingMD) == .confirm(missingMD))
    }

    @Test func isHTMLFileURLRecognizesLocalHTMLExtensionsCaseInsensitively() {
        #expect(isHTMLFileURL(URL(filePath: "/tmp/proposals.html")))
        #expect(isHTMLFileURL(URL(filePath: "/tmp/index.HTM")))
        #expect(isHTMLFileURL(URL(filePath: "/tmp/page.htm")))
        #expect(!isHTMLFileURL(URL(filePath: "/tmp/cell-proposals.png")))
        #expect(!isHTMLFileURL(URL(filePath: "/tmp/README.md")))
        #expect(!isHTMLFileURL(URL(string: "https://example.com/index.html")!))
    }

    @Test func timelineLinkActionOpensReadableHTMLFilesInBrowser() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-html-link-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let htmlFile = tempDir.appending(path: "my proposals.html")
        try Data("<h1>Hi</h1>".utf8).write(to: htmlFile)
        let upperFile = tempDir.appending(path: "INDEX.HTM")
        try Data("<h1>Index</h1>".utf8).write(to: upperFile)

        let expectedHTML = URL(filePath: htmlFile.path(percentEncoded: false))
        #expect(timelineLinkAction(for: htmlFile) == .browser(expectedHTML))

        let fragmentURL = URL(string: "\(htmlFile.absoluteString)#case-a")!
        #expect(timelineLinkAction(for: fragmentURL) == .browser(expectedHTML))

        let expectedUpper = URL(filePath: upperFile.path(percentEncoded: false))
        #expect(timelineLinkAction(for: upperFile) == .browser(expectedUpper))

        let missingHTML = tempDir.appending(path: "missing.html")
        #expect(timelineLinkAction(for: missingHTML) == .confirm(missingHTML))
    }

    @MainActor
    @Test func quickLookPreviewControllerSwitchesItemsAndReclaimsPanel() async throws {
        final class DummyDataSource: NSObject, QLPreviewPanelDataSource {
            func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 0 }
            func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { nil }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-ql-controller-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appending(path: "a.txt")
        let fileB = tempDir.appending(path: "b.txt")
        let missing = tempDir.appending(path: "missing.png")
        try Data("A".utf8).write(to: fileA)
        try Data("B".utf8).write(to: fileB)

        let controller = QuickLookPreviewController.shared
        let panel = try #require(QLPreviewPanel.shared())
        defer { panel.close() }

        controller.show(url: fileB, in: [fileA, fileB])
        #expect(panel.dataSource === controller)
        #expect(panel.isVisible)
        #expect(panel.currentPreviewItemIndex == 1)
        #expect(panel.currentPreviewItem?.previewItemURL == fileB)

        controller.show(url: fileA)
        #expect(panel.isVisible)
        #expect(panel.currentPreviewItemIndex == 0)
        #expect(panel.currentPreviewItem?.previewItemURL == fileA)

        // 別ビューが dataSource を差し替えていた状態でも、show で奪い返して対象を表示できること
        let dummy = DummyDataSource()
        panel.dataSource = dummy
        panel.reloadData()
        #expect(panel.dataSource === dummy)

        controller.show(url: fileB)
        #expect(panel.dataSource === controller)
        #expect(panel.isVisible)
        #expect(panel.currentPreviewItemIndex == 0)
        #expect(panel.currentPreviewItem?.previewItemURL == fileB)

        // 存在しないファイル参照のみのサムネイルを開いても、パネルの表示項目を壊れたパスで上書きせず通知すること
        let missingThumbnail = ToolCallThumbnail.file(missing)
        let reportedURL: URL? = await withCheckedContinuation { continuation in
            controller.show(thumbnails: [missingThumbnail], selecting: missingThumbnail.id) { url in
                continuation.resume(returning: url)
            }
        }
        #expect(reportedURL == missing)
        #expect(panel.currentPreviewItem?.previewItemURL == fileB)
    }

    @Test func resolveMarkdownLinkURLResolvesRelativePathsAndPreservesOthers() {
        let docURL = URL(filePath: "/workspace/docs/design.md")

        #expect(
            resolveMarkdownLinkURL(URL(string: "./other.md")!, relativeTo: docURL)
                == URL(filePath: "/workspace/docs/other.md")
        )
        #expect(
            resolveMarkdownLinkURL(URL(string: "../README.md#section")!, relativeTo: docURL)
                == URL(filePath: "/workspace/README.md")
        )
        #expect(
            resolveMarkdownLinkURL(URL(string: "https://example.com/a.md")!, relativeTo: docURL)
                == URL(string: "https://example.com/a.md")
        )
        #expect(
            resolveMarkdownLinkURL(URL(string: "conversation://abc-123")!, relativeTo: docURL)
                == URL(string: "conversation://abc-123")
        )
        #expect(
            resolveMarkdownLinkURL(URL(string: "#heading")!, relativeTo: docURL)
                == docURL
        )
    }

    @Test func loadMarkdownFileContentHandlesValidMissingAndInvalidUTF8Files() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-md-load-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validFile = tempDir.appending(path: "valid.md")
        try Data("# こんにちは\n\n本文".utf8).write(to: validFile)
        #expect(loadMarkdownFileContent(at: validFile) == .success("# こんにちは\n\n本文"))

        let invalidUTF8File = tempDir.appending(path: "binary.md")
        try Data([0xFF, 0xFE, 0x00, 0x01]).write(to: invalidUTF8File)
        #expect(loadMarkdownFileContent(at: invalidUTF8File) == .failure(.invalidUTF8))

        let missingFile = tempDir.appending(path: "missing.md")
        if case .failure(.unreadable) = loadMarkdownFileContent(at: missingFile) {
            // expected
        } else {
            Issue.record("Expected unreadable error for missing file")
        }
    }
}
