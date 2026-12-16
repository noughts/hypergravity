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
private func countTextViews(in view: NSView) -> Int {
    var count = (view is NSTextView) ? 1 : 0
    for subview in view.subviews {
        count += countTextViews(in: subview)
    }
    return count
}
