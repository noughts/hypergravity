import AppKit
import SwiftUI
import Testing
@testable import HypergravityKit

struct TimelineScrollTests {
    @Test func staysPinnedAndAutoScrollsWhenAtBottom() {
        var state = TimelineScrollState()
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )

        #expect(state.isPinnedToBottom)
        #expect(!state.hasUnreadMessages)

        let update = state.receivingTimelineUpdate(isUserMessage: false)
        #expect(update.shouldScrollToBottom)
        #expect(update.state.isPinnedToBottom)
        #expect(!update.state.hasUnreadMessages)
    }

    @Test func streamingContentGrowthDoesNotUnpin() {
        var state = TimelineScrollState()
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )

        // ストリーミングでコンテンツ高さが急に増えても、ユーザーがスクロールしていなければ追従を維持する
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1300, bottomInset: 0),
            isUserScrolling: false
        )

        #expect(state.isPinnedToBottom)
        let update = state.receivingTimelineUpdate(isUserMessage: false)
        #expect(update.shouldScrollToBottom)
        #expect(!update.state.hasUnreadMessages)
    }

    @Test func layoutJitterWithoutUserScrollDoesNotUnpin() {
        var state = TimelineScrollState()
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )

        // LazyVStack のレイアウト再計算で一時的に visibleMinY が減っても、ユーザー操作でなければ追従を維持する
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 420, visibleMaxY: 920, contentHeight: 1200, bottomInset: 0),
            isUserScrolling: false
        )

        #expect(state.isPinnedToBottom)
    }

    @Test func scrollingUpUnpinsAndShowsUnreadPillOnNewResponse() {
        var state = TimelineScrollState()
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )

        // ユーザーが上にスクロールして最下部から離れる
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 300, visibleMaxY: 800, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: true
        )

        #expect(!state.isPinnedToBottom)
        #expect(!state.hasUnreadMessages)

        // 新しいレスポンスが到着しても自動スクロールせず、新着フラグを立てる
        let update = state.receivingTimelineUpdate(isUserMessage: false)
        #expect(!update.shouldScrollToBottom)
        #expect(!update.state.isPinnedToBottom)
        #expect(update.state.hasUnreadMessages)
    }

    @Test func slowIncrementalUpwardScrollStillUnpins() {
        var state = TimelineScrollState()
        // 最下部のしきい値境界付近から 0.5pt ずつゆっくり上へスクロールする
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 468, visibleMaxY: 968, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: true
        )
        #expect(state.isPinnedToBottom)

        for step in 1...6 {
            let offset = 468.0 - Double(step) * 0.5
            state = state.updatingScrollMetrics(
                TimelineScrollMetrics(visibleMinY: offset, visibleMaxY: offset + 500, contentHeight: 1000, bottomInset: 0),
                isUserScrolling: true
            )
        }

        #expect(!state.isPinnedToBottom)
    }

    @Test func upwardScrollAfterProgrammaticAutoScrollLandsAboveBottomThresholdStillUnpins() {
        var state = TimelineScrollState()
        // 初期位置: 最下部（scrollAnchorMinY = 500）
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )
        #expect(state.isPinnedToBottom)

        // ストリーミングの自動追従で下にスクロールしたが、List の推定高さなどで最下部しきい値（32pt）手前に着地した
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 900, visibleMaxY: 1400, contentHeight: 1480, bottomInset: 0),
            isUserScrolling: false
        )
        #expect(state.isPinnedToBottom)

        // ユーザーが 900 -> 700 へ上スクロールする（旧 anchor 500 よりはまだ大きい）
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 700, visibleMaxY: 1200, contentHeight: 1480, bottomInset: 0),
            isUserScrolling: true
        )
        #expect(!state.isPinnedToBottom)
    }

    @Test func scrollingBackToBottomClearsUnreadAndResumesPinning() {
        var state = TimelineScrollState()
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 500, visibleMaxY: 1000, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 200, visibleMaxY: 700, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: true
        )
        state = state.receivingTimelineUpdate(isUserMessage: false).state
        #expect(!state.isPinnedToBottom)
        #expect(state.hasUnreadMessages)

        // 途中で下にスクロールしても、まだ最下部に届いていなければ未読のまま
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 400, visibleMaxY: 900, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: true
        )
        #expect(!state.isPinnedToBottom)
        #expect(state.hasUnreadMessages)

        // 最下部のしきい値以内に戻ると自動追従を再開し、新着ピルを消す
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 480, visibleMaxY: 980, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: true
        )
        #expect(state.isPinnedToBottom)
        #expect(!state.hasUnreadMessages)
    }

    @Test func jumpingToBottomResumesPinningAndClearsUnread() {
        var state = TimelineScrollState(isPinnedToBottom: false, hasUnreadMessages: true, scrollAnchorMinY: 200)
        state = state.jumpingToBottom()

        #expect(state.isPinnedToBottom)
        #expect(!state.hasUnreadMessages)

        // ジャンプ中の下方向移動でも追従が切れない
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 300, visibleMaxY: 800, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )
        state = state.updatingScrollMetrics(
            TimelineScrollMetrics(visibleMinY: 450, visibleMaxY: 950, contentHeight: 1000, bottomInset: 0),
            isUserScrolling: false
        )
        #expect(state.isPinnedToBottom)
    }

    @Test func userMessageForcesScrollToBottomEvenWhenUnpinned() {
        let state = TimelineScrollState(isPinnedToBottom: false, hasUnreadMessages: true, scrollAnchorMinY: 100)
        let update = state.receivingTimelineUpdate(isUserMessage: true)

        #expect(update.shouldScrollToBottom)
        #expect(update.state.isPinnedToBottom)
        #expect(!update.state.hasUnreadMessages)
    }

    @Test func shortContentIsAlwaysAtBottom() {
        let metrics = TimelineScrollMetrics(visibleMinY: 0, visibleMaxY: 600, contentHeight: 240, bottomInset: 0)
        #expect(metrics.isAtBottom())
    }

    @Test func followsContentHeightGrowthOnlyWhenPinned() {
        let pinned = TimelineScrollState(isPinnedToBottom: true, hasUnreadMessages: false, scrollAnchorMinY: 500)
        #expect(pinned.shouldFollowContentHeightGrowth(from: 1000, to: 1180))
        #expect(!pinned.shouldFollowContentHeightGrowth(from: 0, to: 1180))
        #expect(!pinned.shouldFollowContentHeightGrowth(from: 1000, to: 1000.2))
        // リサイズによる幅変更に伴う高さ増加では自動スクロールを発火させない
        #expect(!pinned.shouldFollowContentHeightGrowth(from: 1000, to: 1180, widthChanged: true))

        let unpinned = TimelineScrollState(isPinnedToBottom: false, hasUnreadMessages: false, scrollAnchorMinY: 200)
        #expect(!unpinned.shouldFollowContentHeightGrowth(from: 1000, to: 1180))
    }

    @Test @MainActor func listScrollUpPausesAutoScrollAndResumesAtBottom() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let initialItems: [TimelineItem] = (1...25).flatMap { index in
            [
                TimelineItem.userMessage(id: "u-\(index)", text: "Question \(index)"),
                TimelineItem.agentMessage(id: "a-\(index)", text: "Answer \(index) with enough text to make the list tall."),
            ]
        }
        var currentSession = SessionState(
            sessionId: "test-scroll-session",
            cwd: "/tmp",
            title: "Scroll Test",
            timeline: initialItems,
            isRunning: true
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: currentSession,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        window.contentView = hostingView
        window.layoutIfNeeded()

        try await Task.sleep(for: .milliseconds(250))

        let scrollView = try #require(findAllScrollViews(in: hostingView).first)
        let initialBottomY = scrollView.contentView.bounds.minY

        func appendAgentMessage(id: String, text: String) async throws {
            currentSession = SessionState(
                sessionId: currentSession.sessionId,
                cwd: currentSession.cwd,
                title: currentSession.title,
                timeline: currentSession.timeline + [.agentMessage(id: id, text: text)],
                isRunning: currentSession.isRunning
            )
            hostingView.rootView = TimelineScrollView(
                session: currentSession,
                thoughtTranslationStrategy: .highFidelity
            )
            try await Task.sleep(for: .milliseconds(250))
        }

        // 1. 最下部にいる状態で新着エージェントメッセージが届くと、自動で最下部に追従する
        try await appendAgentMessage(id: "a-follow-1", text: "Line 1\nLine 2\nLine 3\nLine 4\nLine 5")

        let bottomAfterFollow = scrollView.contentView.bounds.minY
        #expect(bottomAfterFollow > initialBottomY)

        // 2. ユーザーが上にスクロールして最下部から離れる
        let targetUpY = max(0, bottomAfterFollow - 280)
        await simulateLiveScroll(scrollView, toY: targetUpY)
        try await Task.sleep(for: .milliseconds(200))

        let scrolledUpMinY = scrollView.contentView.bounds.minY
        #expect(scrolledUpMinY < bottomAfterFollow - 50)

        // 3. 最下部から離れている間に新着エージェントメッセージが届いても強制スクロールしない
        try await appendAgentMessage(id: "a-unpinned-1", text: "Incoming 1\nIncoming 2\nIncoming 3\nIncoming 4")

        let metricsAfterIncoming = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterIncoming.isAtBottom())
        #expect(abs(metricsAfterIncoming.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 4. ユーザーが最下部まで戻すと、次の新着メッセージで再び自動追従する
        await simulateLiveScrollToBottom(scrollView)
        try await Task.sleep(for: .milliseconds(200))

        let bottomAfterManualReturn = scrollView.contentView.bounds.minY
        try await appendAgentMessage(id: "a-resumed-1", text: "Resumed 1\nResumed 2\nResumed 3\nResumed 4")

        #expect(scrollView.contentView.bounds.minY > bottomAfterManualReturn)

        window.contentView = nil
    }

    @Test @MainActor func navigationSplitViewWithToolbarAndStreamingPausesAutoScroll() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let initialItems: [TimelineItem] = (1...25).flatMap { index in
            [
                TimelineItem.userMessage(id: "u-\(index)", text: "Question \(index)"),
                TimelineItem.agentMessage(id: "a-\(index)", text: "Answer \(index) with enough text to make the list tall."),
            ]
        }
        var currentSession = SessionState(
            sessionId: "test-nav-scroll-session",
            cwd: "/tmp",
            title: "Scroll Test",
            timeline: initialItems,
            isRunning: true
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "test-toolbar")
        let hostingView = NSHostingView(rootView: makeNavigationSplitViewRoot(session: currentSession))
        hostingView.frame = NSRect(x: 0, y: 0, width: 1100, height: 500)
        window.contentView = hostingView
        window.layoutIfNeeded()

        try await Task.sleep(for: .milliseconds(350))

        let scrollViews = findAllScrollViews(in: hostingView).filter { !($0.documentView is NSTableView) }
        let scrollView = try #require(scrollViews.max(by: { $0.frame.width < $1.frame.width }))
        // NavigationSplitView のオフスクリーン初期レイアウトで defaultScrollAnchor が反映されるのを促す
        if scrollView.contentView.bounds.minY <= 0 {
            window.displayIfNeeded()
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY(for: scrollView)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            try await Task.sleep(for: .milliseconds(150))
        }
        let initialBottomY = scrollView.contentView.bounds.minY

        // 1. ユーザーが上にスクロールして最下部から離れる
        let targetUpY = max(0, initialBottomY - 280)
        await simulateLiveScroll(scrollView, toY: targetUpY)
        try await Task.sleep(for: .milliseconds(200))

        let scrolledUpMinY = scrollView.contentView.bounds.minY
        #expect(scrolledUpMinY < initialBottomY - 50)

        func updateTimeline(_ timeline: [TimelineItem], waitMilliseconds: Int = 250) async throws {
            currentSession = SessionState(
                sessionId: currentSession.sessionId,
                cwd: currentSession.cwd,
                title: currentSession.title,
                timeline: timeline,
                isRunning: true
            )
            hostingView.rootView = makeNavigationSplitViewRoot(session: currentSession)
            try await Task.sleep(for: .milliseconds(waitMilliseconds))
        }

        // 2. 新着エージェントメッセージが追加されても強制スクロールしない
        var streamingText = "Chunk 1\nChunk 2\nChunk 3"
        try await updateTimeline(currentSession.timeline + [.agentMessage(id: "a-stream", text: streamingText)])

        let metricsAfterAppend = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterAppend.isAtBottom())
        #expect(abs(metricsAfterAppend.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 3. 同一メッセージがストリーミングで複数回伸びても強制スクロールしない
        for chunk in 4...8 {
            streamingText += "\nChunk \(chunk) with additional streamed lines\nMore text \(chunk)"
            var updatedTimeline = currentSession.timeline
            updatedTimeline[updatedTimeline.count - 1] = .agentMessage(id: "a-stream", text: streamingText)
            try await updateTimeline(updatedTimeline, waitMilliseconds: 100)
        }

        let metricsAfterStreaming = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterStreaming.isAtBottom())
        #expect(abs(metricsAfterStreaming.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 4. 最下部まで手動スクロールして戻ると、再び自動追従する
        await simulateLiveScrollToBottom(scrollView)
        try await Task.sleep(for: .milliseconds(200))

        let bottomAfterReturn = scrollView.contentView.bounds.minY
        try await updateTimeline(
            currentSession.timeline + [.agentMessage(id: "a-resumed", text: "Resumed 1\nResumed 2\nResumed 3\nResumed 4")]
        )

        #expect(scrollView.contentView.bounds.minY > bottomAfterReturn)

        window.contentView = nil
    }

    @Test @MainActor func initialLoadWithMixedHeightItemsRendersVisibleContentAtBottom() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let longDiffOld = (1...30).map { "    let oldLine\($0) = \($0)" }.joined(separator: "\n")
        let longDiffNew = (1...30).map { "    let newLine\($0) = \($0 * 2)" }.joined(separator: "\n")
        let items: [TimelineItem] = (1...18).flatMap { index -> [TimelineItem] in
            var chunk: [TimelineItem] = [
                .userMessage(id: "u-\(index)", text: "Step \(index): update implementation"),
                .agentThought(id: "th-\(index)", text: "Analyzing change \(index) across files."),
            ]
            if index.isMultiple(of: 3) {
                chunk.append(
                    .toolCall(
                        ToolCallState(
                            toolCallId: "tc-\(index)",
                            name: "edit_file",
                            title: "Edit File\(index).swift",
                            kind: "edit",
                            status: .completed,
                            diffs: [
                                ACPFileDiff(
                                    path: "/tmp/File\(index).swift",
                                    oldText: longDiffOld,
                                    newText: longDiffNew
                                ),
                            ],
                            outputText: nil
                        )
                    )
                )
            }
            chunk.append(
                .agentMessage(id: "a-\(index)", text: "Completed step \(index).\n\n- Updated `File\(index).swift`\n- Verified tests")
            )
            return chunk
        }

        let session = SessionState(
            sessionId: "test-mixed-height-session",
            cwd: "/tmp",
            title: "Mixed Height Session",
            timeline: items,
            isRunning: false
        )

        let rootView = makeNavigationSplitViewRoot(session: session)
            .font(.title2)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "mixed-height-toolbar")
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()

        try await Task.sleep(for: .milliseconds(450))
        window.layoutIfNeeded()
        window.displayIfNeeded()

        let scrollViews = findAllScrollViews(in: hostingView).filter { !($0.documentView is NSTableView) }
        let scrollView = try #require(scrollViews.max(by: { $0.frame.width < $1.frame.width }))
        let visibleRect = scrollView.contentView.bounds
        let metrics = TimelineScrollMetrics.from(scrollView)
        let renderedViews = scrollView.documentView?.subviews.flatMap(\.subviews) ?? []
        let visibleViews = renderedViews.filter { $0.frame.intersects(visibleRect) }

        #expect(visibleRect.minY > 0)
        #expect(metrics.isAtBottom())
        #expect(!visibleViews.isEmpty)

        window.contentView = nil
    }

    @Test func visibleTimelineTailTracksLastIDAndToolGroupGrowth() {
        #expect(visibleTimelineTail(for: []) == nil)

        let userEntries: [TimelineDisplayEntry] = [
            .item(.userMessage(id: "u-1", text: "Hello"))
        ]
        #expect(
            visibleTimelineTail(for: userEntries) == VisibleTimelineTail(
                lastItemID: "u-1",
                isUserMessage: true
            )
        )

        let tool1 = ToolCallState(toolCallId: "t-1", name: "read", title: "Read", kind: "read", status: .completed, outputText: nil)
        let tool2 = ToolCallState(toolCallId: "t-2", name: "edit", title: "Edit", kind: "edit", status: .inProgress, outputText: nil)
        let toolEntries1: [TimelineDisplayEntry] = [
            .item(.userMessage(id: "u-1", text: "Hello")),
            .toolCallGroup(id: "tool-group-t-1", toolCalls: [tool1])
        ]
        let toolEntries2: [TimelineDisplayEntry] = [
            .item(.userMessage(id: "u-1", text: "Hello")),
            .toolCallGroup(id: "tool-group-t-1", toolCalls: [tool1, tool2])
        ]
        #expect(
            visibleTimelineTail(for: toolEntries1) == VisibleTimelineTail(
                lastItemID: "t-1",
                isUserMessage: false
            )
        )
        #expect(
            visibleTimelineTail(for: toolEntries2) == VisibleTimelineTail(
                lastItemID: "t-2",
                isUserMessage: false
            )
        )
    }

    @Test @MainActor func streamingAgentMessageAppearsAndScrollsOnlyAfterCompletion() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let initialItems: [TimelineItem] = (1...20).flatMap { index in
            [
                TimelineItem.userMessage(id: "u-\(index)", text: "Question \(index)"),
                TimelineItem.agentMessage(id: "a-\(index)", text: "Answer \(index) with enough lines to overflow the viewport."),
            ]
        } + [.userMessage(id: "u-21", text: "Latest question")]

        var currentSession = SessionState(
            sessionId: "test-deferred-agent-message",
            cwd: "/tmp",
            title: "Deferred Agent Message Test",
            timeline: initialItems,
            isRunning: true
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: currentSession,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        window.contentView = hostingView
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        let scrollView = try #require(findAllScrollViews(in: hostingView).first)
        let heightBeforeStreaming = scrollView.documentView?.frame.height ?? 0
        let bottomBeforeStreaming = scrollView.contentView.bounds.minY
        let metricsBeforeStreaming = TimelineScrollMetrics.from(scrollView)
        #expect(metricsBeforeStreaming.isAtBottom())

        // ストリーミング中の末尾 agentMessage は表示されないため、コンテンツ高さもスクロール位置も変わらない
        let multiLineAnswer = (1...12).map { "Streamed answer line \($0)" }.joined(separator: "\n")
        currentSession = SessionState(
            sessionId: currentSession.sessionId,
            cwd: currentSession.cwd,
            title: currentSession.title,
            timeline: initialItems + [.agentMessage(id: "a-21", text: multiLineAnswer)],
            isRunning: true
        )
        hostingView.rootView = TimelineScrollView(
            session: currentSession,
            thoughtTranslationStrategy: .highFidelity
        )
        try await Task.sleep(for: .milliseconds(250))

        let heightDuringStreaming = scrollView.documentView?.frame.height ?? 0
        #expect(abs(heightDuringStreaming - heightBeforeStreaming) < 2)
        #expect(abs(scrollView.contentView.bounds.minY - bottomBeforeStreaming) < 2)

        // ターン完了（isRunning = false）でまとめて表示され、最下部へ追従する
        currentSession = SessionState(
            sessionId: currentSession.sessionId,
            cwd: currentSession.cwd,
            title: currentSession.title,
            timeline: currentSession.timeline,
            isRunning: false
        )
        hostingView.rootView = TimelineScrollView(
            session: currentSession,
            thoughtTranslationStrategy: .highFidelity
        )
        window.layoutIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(350))

        let heightAfterCompletion = scrollView.documentView?.frame.height ?? 0
        #expect(heightAfterCompletion > heightBeforeStreaming + 50)
        #expect(scrollView.contentView.bounds.minY > bottomBeforeStreaming + 50)

        window.contentView = nil
    }
}

@MainActor
private func makeNavigationSplitViewRoot(session: SessionState) -> some View {
    NavigationSplitView {
        List(0..<5, id: \.self) { i in
            Text("Sidebar \(i)")
        }
    } detail: {
        VStack(spacing: 0) {
            TimelineScrollView(
                session: session,
                thoughtTranslationStrategy: .highFidelity
            )
            .id(session.sessionId)
            Text("Composer")
                .frame(height: 80)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Archive") {}
            }
        }
    }
    .inspector(isPresented: .constant(true)) {
        Text("Inspector")
    }
}

@MainActor
private extension TimelineScrollMetrics {
    static func from(_ scrollView: NSScrollView) -> TimelineScrollMetrics {
        let visibleRect = scrollView.contentView.bounds
        let contentHeight = scrollView.documentView?.frame.height ?? 0
        return TimelineScrollMetrics(
            visibleMinY: Double(visibleRect.minY),
            visibleMaxY: Double(visibleRect.maxY),
            contentHeight: Double(contentHeight),
            bottomInset: Double(scrollView.contentInsets.bottom)
        )
    }
}

@MainActor
private func findAllScrollViews(in view: NSView) -> [NSScrollView] {
    var result: [NSScrollView] = []
    if let scrollView = view as? NSScrollView {
        result.append(scrollView)
    }
    for subview in view.subviews {
        result.append(contentsOf: findAllScrollViews(in: subview))
    }
    return result
}

@MainActor
private func maxScrollY(for scrollView: NSScrollView) -> CGFloat {
    max(
        0,
        (scrollView.documentView?.frame.height ?? 0) + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height
    )
}

@MainActor
private func simulateLiveScrollToBottom(_ scrollView: NSScrollView) async {
    await simulateLiveScroll(scrollView) { maxScrollY(for: scrollView) }
}

@MainActor
private func simulateLiveScroll(_ scrollView: NSScrollView, toY: CGFloat) async {
    await simulateLiveScroll(scrollView) { toY }
}

@MainActor
private func simulateLiveScroll(_ scrollView: NSScrollView, targetY: () -> CGFloat) async {
    func sendWheel(_ stepDelta: Double, phase: NSEvent.Phase) {
        guard let cg = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(stepDelta.rounded()),
            wheel2: 0,
            wheel3: 0
        ) else { return }
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: stepDelta)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: stepDelta)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        guard let event = NSEvent(cgEvent: cg) else { return }
        scrollView.scrollWheel(with: event)
    }

    for _ in 0..<24 {
        let remaining = Double(scrollView.contentView.bounds.minY - targetY())
        if abs(remaining) <= 4 {
            break
        }
        let step = remaining.sign == .minus ? max(remaining, -120) : min(remaining, 120)
        sendWheel(step, phase: .began)
        try? await Task.sleep(for: .milliseconds(16))
        sendWheel(0, phase: .ended)
        try? await Task.sleep(for: .milliseconds(16))
    }
}
