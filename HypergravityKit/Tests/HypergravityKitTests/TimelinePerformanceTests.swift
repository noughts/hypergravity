import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite("TimelinePerformanceRegressionTests")
struct TimelinePerformanceRegressionTests {
    @MainActor
    @Test func markdownSizeThatFitsSkipsLayoutOnZeroWidthProbeAndCachesRepeatedWidths() throws {
        let paragraph = (1...40)
            .map { "Paragraph \($0) with `inline_code_\($0)` and enough words to wrap across multiple lines in a narrow viewport." }
            .joined(separator: "\n\n")
        let blocks = splitMarkdownBlocks(paragraph)
        let representable = MarkdownTextViewRepresentable(
            content: .markdownBlocks(blocks: blocks, listIndentWidth: 20)
        )
        let coordinator = MarkdownTextViewRepresentable.Coordinator(openURL: OpenURLAction { _ in .handled })
        let textView = representable.makeTextView(coordinator: coordinator)
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)

        let probeWidth = InlineCodeStyle.horizontalInset * 2
        let probeSize = try #require(
            representable.measureSize(
                proposal: ProposedViewSize(width: probeWidth, height: nil),
                in: textView,
                coordinator: coordinator
            )
        )
        #expect(probeSize.width == probeWidth)
        #expect(textContainer.containerSize.width == 0)
        #expect(layoutManager.firstUnlaidCharacterIndex() == 0)

        let fullSize = try #require(
            representable.measureSize(
                proposal: ProposedViewSize(width: 600, height: nil),
                in: textView,
                coordinator: coordinator
            )
        )
        #expect(fullSize.width == 600)
        #expect(fullSize.height > 200)
        #expect(abs(textContainer.containerSize.width - 600) < 0.01)

        // 直後に最小幅プローブが再度来ても textContainer 幅を壊さず、直前の高さを維持する
        let secondProbeSize = try #require(
            representable.measureSize(
                proposal: ProposedViewSize(width: probeWidth, height: nil),
                in: textView,
                coordinator: coordinator
            )
        )
        #expect(secondProbeSize.height == fullSize.height)
        #expect(abs(textContainer.containerSize.width - 600) < 0.01)

        // 同一幅の再計測はキャッシュを返す
        let repeatedSize = try #require(
            representable.measureSize(
                proposal: ProposedViewSize(width: 600, height: nil),
                in: textView,
                coordinator: coordinator
            )
        )
        #expect(repeatedSize == fullSize)

        // 同一コンテンツで別 NSTextView を生成しても MarkdownRenderCache が同一エントリを再利用すること
        let secondCoordinator = MarkdownTextViewRepresentable.Coordinator(openURL: OpenURLAction { _ in .handled })
        _ = representable.makeTextView(coordinator: secondCoordinator)
        #expect(coordinator.renderedEntry != nil)
        #expect(coordinator.renderedEntry === secondCoordinator.renderedEntry)
    }

    @MainActor
    @Test func markdownMeasureSizeDoesNotRevertContainerWidthViaSetFrameSize() throws {
        let markdown = """
        **はい、macOS の標準フレームワークだけで実現できます。**

        特にこのアプリは macOS 27 ターゲットなので、macOS 26 から導入された Apple 標準の `PaperKit` の `PaperMarkupViewController` と `MarkupToolbarViewController` を組み合わせるだけで標準のマークアップ UI をアプリ内にそのまま埋め込めます。

        - **標準で使える機能**: 四角形・角丸・楕円・線・矢印・吹き出し・多角形・星、テキストボックスの挿入・編集
        - **フリーハンド**: マウス／トラックパッドでの描画（ペン・消しゴム等）と選択モードの切替（`indirectPointerTouchMode`）
        """
        let blocks = splitMarkdownBlocks(markdown)
        let representable = MarkdownTextViewRepresentable(
            content: .markdownBlocks(blocks: blocks, listIndentWidth: 18)
        )
        let coordinator = MarkdownTextViewRepresentable.Coordinator(openURL: OpenURLAction { _ in .handled })
        let textView = representable.makeTextView(coordinator: coordinator)
        let textContainer = try #require(textView.textContainer)

        let wide = try #require(
            representable.measureSize(proposal: ProposedViewSize(width: 650, height: nil), in: textView, coordinator: coordinator)
        )
        textView.setFrameSize(wide)
        #expect(abs(textContainer.containerSize.width - 650) < 0.01)

        // proposal = nil の計測後も有限のコンテナ幅が保持されること
        _ = representable.measureSize(proposal: ProposedViewSize(width: nil, height: nil), in: textView, coordinator: coordinator)
        #expect(abs(textContainer.containerSize.width - 650) < 0.01)

        // 縮小リサイズ時に再入 setFrameSize で古い幅へ書き戻されず、高さが増加すること。
        // また計測終了後は実フレーム幅（650）へ戻り、単なるプローブでコンテナ幅が壊れないこと。
        let narrow = try #require(
            representable.measureSize(proposal: ProposedViewSize(width: 320, height: nil), in: textView, coordinator: coordinator)
        )
        #expect(abs(textContainer.containerSize.width - 650) < 0.01)
        #expect(narrow.height > wide.height)

        // setFrameSize で実フレーム幅が確定するとコンテナ幅も追従すること
        textView.setFrameSize(narrow)
        #expect(abs(textContainer.containerSize.width - 320) < 0.01)

        // 拡大リサイズ時に高さが縮小し、計測後は実フレーム幅（320）へ戻ること
        let wider = try #require(
            representable.measureSize(proposal: ProposedViewSize(width: 900, height: nil), in: textView, coordinator: coordinator)
        )
        #expect(abs(textContainer.containerSize.width - 320) < 0.01)
        #expect(wider.height < wide.height)

        // 再び縮小幅へ戻してもキャッシュに古い高さが残っていないこと
        textView.setFrameSize(wider)
        #expect(abs(textContainer.containerSize.width - 900) < 0.01)
        let narrowAgain = try #require(
            representable.measureSize(proposal: ProposedViewSize(width: 320, height: nil), in: textView, coordinator: coordinator)
        )
        #expect(narrowAgain == narrow)
    }

    @MainActor
    @Test func timelineScrollViewResizesMarkdownAndTableWithoutFrameMismatch() async throws {
        let markdown = #"""
        **はい、macOS の標準フレームワークだけで実現できます。**

        特にこのアプリは macOS 27 ターゲット（[Package.swift](file:///tmp/Package.swift#L18)）なので、macOS 26 から導入された **`PaperKit`** を使うのが一番素直です。

        ---

        ### 1. 最有力: `PaperKit`

        `PaperMarkupViewController` と `MarkupToolbarViewController` を組み合わせるだけで埋め込めます。

        - **図形**: 四角形・角丸・楕円・線・矢印・吹き出し
        - **フリーハンド**: ペン・消しゴムと `indirectPointerTouchMode` の切替

        ### 2. 比較

        | 手段 | 特徴・制約 |
        |---|---|
        | **`PaperKit`**（おすすめ） | アプリ内完結で矢印・枠・テキスト・手書きが全部そろい、`PaperMarkup.draw` で書き出せる。 |
        | **Quick Look（`.quickLookPreview` / `QLPreviewPanel`）** | macOS 版には編集モード指定や保存完了コールバック API が無い。 |
        | **`PencilKit` 単体** | macOS SDK には `PKCanvasView` が含まれていない。 |

        ---

        ご希望であれば、まずは入力欄に貼った画像から `PaperKit` のマークアップシートを開いて実機で使い勝手を確認してみますか？
        """#
        let session = SessionState(
            sessionId: "resize-repro",
            cwd: "/tmp",
            title: "Resize Repro",
            timeline: [
                .userMessage(id: "u1", text: "macOS 標準機能で画像マークアップできる？"),
                .toolCall(ToolCallState(toolCallId: "t0", name: "run_command", title: "Explore", kind: "execute", status: .completed, outputText: nil)),
                .agentMessage(id: "a1", text: markdown),
                .userMessage(id: "u2", text: "はい、最小構成の実装をお願いします。"),
            ],
            isRunning: true
        )

        let window = makeOffscreenWindow(width: 760, height: 700)
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: session,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 700)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        for width in [500.0, 900.0, 420.0, 500.0, 760.0] {
            window.setContentSize(NSSize(width: width, height: 700))
            hostingView.frame = NSRect(x: 0, y: 0, width: width, height: 700)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(50))

            let textViews = collectTextViews(in: hostingView)
            #expect(textViews.count >= 7)

            for (index, textView) in textViews.enumerated() {
                let layoutManager = try #require(textView.layoutManager)
                let textContainer = try #require(textView.textContainer)
                #expect(
                    abs(textContainer.containerSize.width - textView.frame.width) <= 0.5,
                    "w=\(width) view[\(index)] container.w=\(textContainer.containerSize.width) != frame.w=\(textView.frame.width)"
                )
                layoutManager.ensureLayout(for: textContainer)
                let used = layoutManager.usedRect(for: textContainer)
                let expectedHeight = ceil(used.height + textView.textContainerInset.height * 2)
                #expect(
                    abs(textView.frame.height - expectedHeight) <= 2,
                    "w=\(width) view[\(index)] frame.h=\(textView.frame.height) != expected=\(expectedHeight)"
                )
            }
        }

        window.contentView = nil
    }

    @MainActor
    @Test func markdownTableInlineCodeDoesNotCollapseDuringStreaming() async throws {
        let fullMarkdown = #"""
        ### ベンチマーク結果
        `infer` は GPU 純粋推論時間、`enc` はエンコード時間、`e2e` は HTTP 往復実測です。

        | GPU (単価) | 解像度 (×4) | VAE | `infer` | `enc` | `e2e` | VRAM | 推論コスト/枚 |
        |---|---|---|---:|---:|---:|---:|---:|
        | **RTX 4090** (`$1.34/hr`) | 256² → 1024² | FLUX | 437.3 ms | 4.1 ms | 1.54 s | 7.6 GB | `$0.00016` |
        | **RTX 4090** (`$1.34/hr`) | 256² → 1024² | TAEF1 | 176.9 ms | 4.0 ms | 1.45 s | 4.6 GB | `$0.00007` |
        | **RTX 5090** (`$1.89/hr`) | 512² → 2048² | FLUX | 1,855.4 ms | 18.5 ms | 4.16 s | 6.7 GB | `$0.00097` |
        | **H100 SXM** (`$5.89/hr`) | 1024² → 4096² | TAEF1 | **1,160.7 ms** | 74.2 ms | **3.45 s** | 8.6 GB | `$0.00190` |
        """#

        func makeRootView(text: String) -> some View {
            NavigationSplitView {
                Text("Sidebar").frame(width: 240)
            } detail: {
                TimelineScrollView(
                    session: SessionState(
                        sessionId: "table-stream-repro",
                        cwd: "/tmp",
                        title: "Table Stream Repro",
                        timeline: [
                            .userMessage(id: "u1", text: "検証して"),
                            .agentMessage(id: "a1", text: text),
                        ],
                        isRunning: false
                    ),
                    thoughtTranslationStrategy: .highFidelity
                )
                .inspector(isPresented: .constant(true)) {
                    Text("Inspector").frame(width: 280)
                }
            }
        }

        let window = makeOffscreenWindow(width: 1710, height: 900)
        let hostingView = NSHostingView(rootView: makeRootView(text: ""))
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 1710, height: 900))
        window.layoutIfNeeded()
        window.displayIfNeeded()

        let chars = Array(fullMarkdown)
        var chunkEnd = 0
        while chunkEnd < chars.count {
            chunkEnd = min(chars.count, chunkEnd + 18)
            hostingView.rootView = makeRootView(text: String(chars[0..<chunkEnd]))
            window.layoutIfNeeded()
        }
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        let textViews = collectTextViews(in: hostingView)
        #expect(textViews.count >= 11)

        for (index, tv) in textViews.enumerated() {
            let layoutManager = try #require(tv.layoutManager)
            let textContainer = try #require(tv.textContainer)
            #expect(
                abs(textContainer.containerSize.width - tv.frame.width) <= 0.5,
                "view[\(index)] '\(tv.string)' container.w=\(textContainer.containerSize.width) != frame.w=\(tv.frame.width)"
            )
            layoutManager.ensureLayout(for: textContainer)
            let lines = lineCount(in: layoutManager)
            if tv.string.count <= 10 {
                #expect(lines == 1, "view[\(index)] '\(tv.string)' unexpectedly wrapped to \(lines) lines (frame.w=\(tv.frame.width))")
            }
        }

        window.contentView = nil
    }

    private func lineCount(in layoutManager: NSLayoutManager) -> Int {
        var count = 0
        let fullGlyphRange = NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { _, _, _, _, _ in
            count += 1
        }
        return count
    }

    @MainActor
    @Test func cachedInlineImageReusesDecodedInstance() throws {
        let pngData = try makeSolidTestPNGData(width: 64, height: 64)
        let image = ACPImageContent(
            id: "perf-inline-\(UUID().uuidString)",
            data: pngData,
            mimeType: "image/png",
            filename: "sample.png"
        )

        let first = try #require(cachedInlineImage(for: image))
        let second = try #require(cachedInlineImage(for: image))
        #expect(first === second)
    }

    @MainActor
    @Test func toolCallThumbnailViewDoesNotSynchronouslyProbeUncachedFileHeader() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = try writeSolidTestPNG(
            to: tempDir.appendingPathComponent("uncached.png"),
            width: 320,
            height: 240
        )

        #expect(LocalImageCache.toolCallThumbnail.cachedDisplaySize(for: imageURL) == nil)

        let window = makeOffscreenWindow(width: 400, height: 300)
        let hostingView = NSHostingView(
            rootView: ToolCallThumbnailView(thumbnail: .file(imageURL), onPreview: { _ in })
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()

        // body の初回評価中に同期ファイル I/O（displaySize）が走っていないことを検証する
        #expect(LocalImageCache.toolCallThumbnail.cachedDisplaySize(for: imageURL) == nil)
        #expect(LocalImageCache.toolCallThumbnail.cachedImage(for: imageURL) == nil)

        window.contentView = nil
    }

    @MainActor
    @Test func cachedPullRequestRefsReusesResultForUnchangedTimelineAndInvalidatesOnChange() {
        let defaults = UserDefaults(suiteName: "HypergravityPerfTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)

        var timeline: [TimelineItem] = (0..<500).map { index in
            .agentMessage(
                id: "msg-\(index)",
                text: "Step \(index): checked module and ran unit tests without issues."
            )
        }
        timeline.append(
            .agentMessage(
                id: "msg-pr-1",
                text: "Opened https://github.com/acme/hypergravity/pull/101 for review."
            )
        )

        let session = SessionState(
            sessionId: "perf-pr-cache",
            cwd: "/tmp/perf",
            title: "PR Cache",
            timeline: timeline,
            isRunning: false
        )

        let initialRefs = store.cachedPullRequestRefs(for: session)
        #expect(initialRefs.map(\.number) == [101])

        // タイムラインが変わらない場合は O(1) キャッシュヒットする
        let clock = ContinuousClock()
        let cachedDuration = clock.measure {
            for _ in 0..<200 {
                let refs = store.cachedPullRequestRefs(for: session)
                #expect(refs.count == 1)
            }
        }
        #expect(cachedDuration < .milliseconds(50), "200 cache hits should be near-instant, took \(cachedDuration)")

        // タイムライン更新時はキャッシュが無効化され、新しい PR 参照を返す
        var updatedTimeline = timeline
        updatedTimeline.append(
            .agentMessage(
                id: "msg-pr-2",
                text: "Follow-up https://github.com/acme/hypergravity/pull/202 merged."
            )
        )
        let updatedSession = SessionState(
            sessionId: "perf-pr-cache",
            cwd: "/tmp/perf",
            title: "PR Cache",
            timeline: updatedTimeline,
            isRunning: false
        )
        let updatedRefs = store.cachedPullRequestRefs(for: updatedSession)
        #expect(updatedRefs.map(\.number) == [101, 202])
    }

    @MainActor
    @Test func largeSessionInitialRenderRespectsVisibleEntryWindow() async throws {
        let smallSession = makeMixedTimelineSession(id: "perf-window-small", turnCount: 15)
        let largeSession = makeMixedTimelineSession(id: "perf-window-large", turnCount: 150)

        let smallTextViews = try await renderAndCountTextViews(for: smallSession)
        let largeTextViews = try await renderAndCountTextViews(for: largeSession)

        // 10倍のターン数（300件超）でも初期描画で実体化される NSTextView 数はウィンドウ上限内に収まる
        #expect(largeTextViews > 0)
        #expect(
            largeTextViews <= max(smallTextViews * 2, TimelineScrollView.initialVisibleEntryCount * 2),
            "Large session materialized \(largeTextViews) NSTextViews vs \(smallTextViews) for small session"
        )
    }

    @MainActor
    @Test func largeDiffCardDoesNotCreatePerLineTextViews() async throws {
        let oldLines = (1...200).map { "let value\($0) = \($0)" }.joined(separator: "\n")
        let newLines = (1...200).map { "let value\($0) = \($0 * 2) // updated" }.joined(separator: "\n")
        let session = SessionState(
            sessionId: "perf-large-diff",
            cwd: "/tmp",
            title: "Large Diff",
            timeline: [
                .userMessage(id: "u-0", text: "Update file"),
                .toolCall(
                    ToolCallState(
                        toolCallId: "edit-big",
                        name: "edit_file",
                        title: "Edit BigFile.swift",
                        kind: "edit",
                        status: .completed,
                        diffs: [ACPFileDiff(path: "/tmp/BigFile.swift", oldText: oldLines, newText: newLines)],
                        outputText: nil
                    )
                ),
            ],
            isRunning: false
        )

        let textViewCount = try await renderAndCountTextViews(for: session)
        // 200行の diff が行ごとの NSTextView に展開されていないこと（Canvas 描画であること）
        #expect(textViewCount < 20, "Expected lightweight Canvas diff card, but found \(textViewCount) NSTextViews")
    }
}

@Suite("TimelinePerformanceBudgetTests", .serialized)
struct TimelinePerformanceBudgetTests {
    #if DEBUG
    private static let initialLayoutMaxDuration: Duration = .milliseconds(1500)
    private static let interactiveStepMaxDuration: Duration = .milliseconds(250)
    #else
    private static let initialLayoutMaxDuration: Duration = .milliseconds(350)
    private static let interactiveStepMaxDuration: Duration = .milliseconds(60)
    #endif

    @MainActor
    @Test func largeSessionInitialLayoutScalesSublinearly() async throws {
        // ウォームアップ（初回フォント・キャッシュ初期化コストを除外）
        _ = try await measureInitialLayout(for: makeMixedTimelineSession(id: "perf-warmup", turnCount: 10))

        let smallDuration = try await measureInitialLayout(
            for: makeMixedTimelineSession(id: "perf-scale-small", turnCount: 15)
        )
        let largeDuration = try await measureInitialLayout(
            for: makeMixedTimelineSession(id: "perf-scale-large", turnCount: 150)
        )

        #expect(
            largeDuration < Self.initialLayoutMaxDuration,
            "Large session initial layout stalled: \(largeDuration) (budget: \(Self.initialLayoutMaxDuration))"
        )

        // ターン数が10倍になっても初期レイアウトは線形(10倍)に悪化しない
        let maxAllowedRatio = max(smallDuration * 5, .milliseconds(250))
        #expect(
            largeDuration < maxAllowedRatio,
            "Initial layout did not scale sublinearly: small=\(smallDuration), large=\(largeDuration)"
        )
    }

    @MainActor
    @Test func upwardScrollAndWindowResizeAvoidMainThreadStalls() async throws {
        let session = makeMixedTimelineSession(id: "perf-scroll-resize", turnCount: 60)
        let window = makeOffscreenWindow(width: 720, height: 600)
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: session,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(200))

        let scrollView = try #require(findAllScrollViews(in: hostingView).max(by: { $0.frame.height < $1.frame.height }))
        let clock = ContinuousClock()

        // 1. 上方向スクロール 20 ステップ（チャンク先頭追加を含む）のメインスレッド占有時間
        var maxScrollStepDuration: Duration = .zero
        for _ in 0..<20 {
            let stepDuration = clock.measure {
                sendScrollWheelEvent(to: scrollView, delta: 140, phase: .began)
                window.layoutIfNeeded()
                sendScrollWheelEvent(to: scrollView, delta: 0, phase: .ended)
                window.layoutIfNeeded()
            }
            if stepDuration > maxScrollStepDuration {
                maxScrollStepDuration = stepDuration
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        #expect(
            maxScrollStepDuration < Self.interactiveStepMaxDuration,
            "Upward scroll step stalled main thread for \(maxScrollStepDuration) (budget: \(Self.interactiveStepMaxDuration))"
        )

        // 2. ウィンドウ幅リサイズ連続ステップのメインスレッド占有時間
        let widths: [CGFloat] = [760, 820, 900, 840, 740, 640, 560, 720]
        var maxResizeStepDuration: Duration = .zero
        for width in widths {
            let stepDuration = clock.measure {
                window.setContentSize(NSSize(width: width, height: 600))
                hostingView.frame = NSRect(x: 0, y: 0, width: width, height: 600)
                window.layoutIfNeeded()
            }
            if stepDuration > maxResizeStepDuration {
                maxResizeStepDuration = stepDuration
            }
        }
        #expect(
            maxResizeStepDuration < Self.interactiveStepMaxDuration,
            "Window resize step stalled main thread for \(maxResizeStepDuration) (budget: \(Self.interactiveStepMaxDuration))"
        )

        window.contentView = nil
    }
}

// MARK: - Helpers

private func makeMixedTimelineSession(id: String, turnCount: Int) -> SessionState {
    let diffOld = (1...18).map { "let line\($0) = \($0)" }.joined(separator: "\n")
    let diffNew = (1...18).map { "let line\($0) = \($0 * 2) // changed" }.joined(separator: "\n")

    var timeline: [TimelineItem] = []
    timeline.reserveCapacity(turnCount * 3)
    for index in 0..<turnCount {
        timeline.append(.userMessage(id: "\(id)-u-\(index)", text: "Question \(index): explain `Module\(index)` behavior."))
        if index % 5 == 0 {
            timeline.append(
                .toolCall(
                    ToolCallState(
                        toolCallId: "\(id)-edit-\(index)",
                        name: "edit_file",
                        title: "Edit File\(index).swift",
                        kind: "edit",
                        status: .completed,
                        diffs: [ACPFileDiff(path: "/tmp/File\(index).swift", oldText: diffOld, newText: diffNew)],
                        outputText: nil
                    )
                )
            )
        }
        timeline.append(
            .agentMessage(
                id: "\(id)-a-\(index)",
                text: """
                ### Turn \(index) Summary

                Updated `File\(index).swift` to avoid redundant work during scrolling.

                - First detail for turn \(index) with `inline_symbol_\(index)`
                - Second detail explaining layout caching and viewport reuse
                """
            )
        )
    }

    return SessionState(
        sessionId: id,
        cwd: "/tmp/perf",
        title: "Performance Session \(id)",
        timeline: timeline,
        isRunning: false
    )
}

@MainActor
private func makeOffscreenWindow(width: CGFloat, height: CGFloat) -> NSWindow {
    NSApplication.shared.setActivationPolicy(.prohibited)
    return NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false
    )
}

@MainActor
private func renderAndCountTextViews(for session: SessionState) async throws -> Int {
    let window = makeOffscreenWindow(width: 700, height: 600)
    let hostingView = NSHostingView(
        rootView: TimelineScrollView(
            session: session,
            thoughtTranslationStrategy: .highFidelity
        )
    )
    hostingView.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
    window.contentView = hostingView
    window.layoutIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    let count = countTextViews(in: hostingView)
    window.contentView = nil
    return count
}

@MainActor
private func measureInitialLayout(for session: SessionState) async throws -> Duration {
    let window = makeOffscreenWindow(width: 700, height: 600)
    let clock = ContinuousClock()
    let duration = clock.measure {
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: session,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()
    }
    try await Task.sleep(for: .milliseconds(50))
    window.contentView = nil
    return duration
}

@MainActor
private func collectTextViews(in view: NSView) -> [NSTextView] {
    var result: [NSTextView] = []
    if let textView = view as? NSTextView {
        result.append(textView)
    }
    for subview in view.subviews {
        result.append(contentsOf: collectTextViews(in: subview))
    }
    return result
}

@MainActor
private func countTextViews(in view: NSView) -> Int {
    collectTextViews(in: view).count
}
