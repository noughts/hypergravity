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

        let scrollView = try #require(await waitForValue { findAllScrollViews(in: hostingView).first })
        await waitUntil {
            window.layoutIfNeeded()
            return TimelineScrollMetrics.from(scrollView).isAtBottom() && scrollView.contentView.bounds.minY > 0
        }
        let initialBottomY = scrollView.contentView.bounds.minY

        func appendAgentMessage(id: String, text: String, waitForFollowFrom previousY: CGFloat? = nil) async throws {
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
            window.layoutIfNeeded()
            if let previousY {
                await waitUntil {
                    window.layoutIfNeeded()
                    return scrollView.contentView.bounds.minY > previousY
                }
            } else {
                try await Task.sleep(for: .milliseconds(60))
            }
        }

        // 1. 最下部にいる状態で新着エージェントメッセージが届くと、自動で最下部に追従する
        try await appendAgentMessage(id: "a-follow-1", text: "Line 1\nLine 2\nLine 3\nLine 4\nLine 5", waitForFollowFrom: initialBottomY)

        let bottomAfterFollow = scrollView.contentView.bounds.minY
        #expect(bottomAfterFollow > initialBottomY)

        // 2. ユーザーが上にスクロールして最下部から離れる
        let targetUpY = max(0, bottomAfterFollow - 280)
        await simulateLiveScroll(scrollView, toY: targetUpY)
        await waitUntil { scrollView.contentView.bounds.minY < bottomAfterFollow - 50 }

        let scrolledUpMinY = scrollView.contentView.bounds.minY
        #expect(scrolledUpMinY < bottomAfterFollow - 50)

        // 3. 最下部から離れている間に新着エージェントメッセージが届いても強制スクロールしない
        try await appendAgentMessage(id: "a-unpinned-1", text: "Incoming 1\nIncoming 2\nIncoming 3\nIncoming 4")

        let metricsAfterIncoming = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterIncoming.isAtBottom())
        #expect(abs(metricsAfterIncoming.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 4. ユーザーが最下部まで戻すと、次の新着メッセージで再び自動追従する
        await simulateLiveScrollToBottom(scrollView)
        await waitUntil { TimelineScrollMetrics.from(scrollView).isAtBottom() }

        let bottomAfterManualReturn = scrollView.contentView.bounds.minY
        try await appendAgentMessage(id: "a-resumed-1", text: "Resumed 1\nResumed 2\nResumed 3\nResumed 4", waitForFollowFrom: bottomAfterManualReturn)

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

        let scrollView = try #require(await waitForValue { () -> NSScrollView? in
            window.layoutIfNeeded()
            let scrollViews = findAllScrollViews(in: hostingView).filter { !($0.documentView is NSTableView) }
            guard let sv = scrollViews.max(by: { $0.frame.width < $1.frame.width }),
                  (sv.documentView?.frame.height ?? 0) > sv.contentView.bounds.height else {
                return nil
            }
            return sv
        })
        // NavigationSplitView のオフスクリーン初期レイアウトで defaultScrollAnchor が反映されるのを促す
        await waitUntil(timeout: .milliseconds(150)) {
            window.layoutIfNeeded()
            return scrollView.contentView.bounds.minY > 0
        }
        if scrollView.contentView.bounds.minY <= 0 {
            window.displayIfNeeded()
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY(for: scrollView)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            await waitUntil { TimelineScrollMetrics.from(scrollView).isAtBottom() }
        }
        let initialBottomY = scrollView.contentView.bounds.minY

        // 1. ユーザーが上にスクロールして最下部から離れる
        let targetUpY = max(0, initialBottomY - 280)
        await simulateLiveScroll(scrollView, toY: targetUpY)
        await waitUntil { scrollView.contentView.bounds.minY < initialBottomY - 50 }

        let scrolledUpMinY = scrollView.contentView.bounds.minY
        #expect(scrolledUpMinY < initialBottomY - 50)

        func updateTimeline(_ timeline: [TimelineItem], waitMilliseconds: Int = 60, waitForFollowFrom previousY: CGFloat? = nil) async throws {
            currentSession = SessionState(
                sessionId: currentSession.sessionId,
                cwd: currentSession.cwd,
                title: currentSession.title,
                timeline: timeline,
                isRunning: true
            )
            hostingView.rootView = makeNavigationSplitViewRoot(session: currentSession)
            window.layoutIfNeeded()
            if let previousY {
                await waitUntil {
                    window.layoutIfNeeded()
                    return scrollView.contentView.bounds.minY > previousY
                }
            } else {
                try await Task.sleep(for: .milliseconds(waitMilliseconds))
            }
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
            try await updateTimeline(updatedTimeline, waitMilliseconds: 30)
        }

        let metricsAfterStreaming = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterStreaming.isAtBottom())
        #expect(abs(metricsAfterStreaming.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 4. 最下部まで手動スクロールして戻ると、再び自動追従する
        await simulateLiveScrollToBottom(scrollView)
        await waitUntil { TimelineScrollMetrics.from(scrollView).isAtBottom() }

        let bottomAfterReturn = scrollView.contentView.bounds.minY
        try await updateTimeline(
            currentSession.timeline + [.agentMessage(id: "a-resumed", text: "Resumed 1\nResumed 2\nResumed 3\nResumed 4")],
            waitForFollowFrom: bottomAfterReturn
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

        let scrollView = try #require(await waitForValue { () -> NSScrollView? in
            window.layoutIfNeeded()
            window.displayIfNeeded()
            let scrollViews = findAllScrollViews(in: hostingView).filter { !($0.documentView is NSTableView) }
            guard let sv = scrollViews.max(by: { $0.frame.width < $1.frame.width }),
                  TimelineScrollMetrics.from(sv).isAtBottom(),
                  sv.documentView?.subviews.contains(where: { !$0.subviews.isEmpty }) == true else {
                return nil
            }
            return sv
        })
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

        let scrollView = try #require(await waitForValue { findAllScrollViews(in: hostingView).first })
        await waitUntil {
            window.layoutIfNeeded()
            return TimelineScrollMetrics.from(scrollView).isAtBottom() && scrollView.contentView.bounds.minY > 0
        }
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
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(60))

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
        await waitUntil {
            window.layoutIfNeeded()
            let h = scrollView.documentView?.frame.height ?? 0
            return h > heightBeforeStreaming + 50 && scrollView.contentView.bounds.minY > bottomBeforeStreaming + 50
        }

        let heightAfterCompletion = scrollView.documentView?.frame.height ?? 0
        #expect(heightAfterCompletion > heightBeforeStreaming + 50)
        #expect(scrollView.contentView.bounds.minY > bottomBeforeStreaming + 50)

        window.contentView = nil
    }

    @Test func thumbnailDisplaySizePreservesAspectRatioWithinSquareMarkdownBounds() {
        #expect(
            thumbnailDisplaySize(for: CGSize(width: 400, height: 860), maxWidth: 480, maxHeight: 480)
                == CGSize(width: 223, height: 480)
        )
        #expect(
            thumbnailDisplaySize(for: CGSize(width: 960, height: 480), maxWidth: 480, maxHeight: 480)
                == CGSize(width: 480, height: 240)
        )
        #expect(
            thumbnailDisplaySize(for: CGSize(width: 120, height: 80), maxWidth: 480, maxHeight: 480)
                == CGSize(width: 120, height: 80)
        )
        #expect(
            thumbnailDisplaySize(for: .zero, maxWidth: 480, maxHeight: 480)
                == CGSize(width: 480, height: 480)
        )
    }

    @Test @MainActor func localImagePixelSizeReadsDimensionsFromLocalPNG() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("markdown-image-size-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = try writeSolidTestPNG(to: tempDir.appendingPathComponent("sample.png"), width: 400, height: 860)
        #expect(localImagePixelSize(at: url) == CGSize(width: 400, height: 860))
        #expect(localImagePixelSize(at: tempDir.appendingPathComponent("missing.png")) == nil)
    }

    @Test @MainActor func upwardScrollWithMixedHeightDiffsAndMarkdownImagesDoesNotSkip() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scroll-skip-repro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let img1 = try writeSolidTestPNG(to: tempDir.appendingPathComponent("screen1.png"), width: 400, height: 860)
        let img2 = try writeSolidTestPNG(to: tempDir.appendingPathComponent("screen2.png"), width: 400, height: 860)

        let diffOld = (1...30).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        let diffNew = (1...30).map { "let line\($0) = \($0 * 2) // updated" }.joined(separator: "\n")
        let largeDiffCalls: [TimelineItem] = (1...5).map { index in
            .toolCall(
                ToolCallState(
                    toolCallId: "edit-\(index)",
                    name: "edit_file",
                    title: "Edit file \(index)",
                    kind: "edit",
                    status: .completed,
                    diffs: [ACPFileDiff(path: "/tmp/file\(index).swift", oldText: diffOld, newText: diffNew)],
                    outputText: nil
                )
            )
        }

        var timeline: [TimelineItem] = [
            .userMessage(id: "u-0", text: "Initial prompt"),
            .agentMessage(
                id: "a-images",
                text: "Here are the screenshots:\n\n![Screen 1](\(img1.absoluteString))\n\n![Screen 2](\(img2.absoluteString))\n\nSummary text below images."
            ),
            .userMessage(id: "u-1", text: "Please check the implementation details."),
            .agentMessage(id: "a-1", text: "1. First point\n2. Second point\n3. Third point"),
            .userMessage(id: "u-2", text: "Go ahead with the tool calls."),
        ]
        timeline.append(contentsOf: largeDiffCalls)
        for index in 3...12 {
            timeline.append(.userMessage(id: "u-\(index)", text: "Follow up question \(index)"))
            timeline.append(.agentMessage(id: "a-\(index)", text: "Follow up answer \(index) with several lines of explanation.\nLine 2 of answer \(index).\nLine 3 of answer \(index)."))
        }

        let session = SessionState(
            sessionId: "repro-scroll-skip",
            cwd: "/tmp",
            title: "Scroll Skip Repro",
            timeline: timeline,
            isRunning: false
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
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
        try await Task.sleep(for: .milliseconds(350))

        let scrollView = try #require(findAllScrollViews(in: hostingView).max(by: { $0.frame.height < $1.frame.height }))

        let initial = TimelineScrollMetrics.from(scrollView)
        #expect(initial.isAtBottom())
        #expect(initial.visibleMinY > 1000)

        var maxStepDistanceDelta: Double = 0
        var maxHeightDelta: Double = 0
        var prevDist = initial.distanceFromBottom
        var prevHeight = initial.contentHeight
        var reachedTop = false

        for _ in 1...120 {
            sendScrollWheelEvent(to: scrollView, delta: 80, phase: .began)
            try await Task.sleep(for: .milliseconds(16))
            sendScrollWheelEvent(to: scrollView, delta: 0, phase: .ended)
            try await Task.sleep(for: .milliseconds(16))
            let metrics = TimelineScrollMetrics.from(scrollView)
            maxStepDistanceDelta = max(maxStepDistanceDelta, metrics.distanceFromBottom - prevDist)
            maxHeightDelta = max(maxHeightDelta, abs(metrics.contentHeight - prevHeight))
            prevDist = metrics.distanceFromBottom
            prevHeight = metrics.contentHeight
            if metrics.visibleMinY <= 1 {
                reachedTop = true
                break
            }
        }

        #expect(reachedTop)
        #expect(maxHeightDelta < 2, "Content height should stay stable during upward scroll, but changed by \(maxHeightDelta)pt")
        #expect(maxStepDistanceDelta <= 120, "Upward scroll should not skip, but saw jump of \(maxStepDistanceDelta)pt")

        window.contentView = nil
    }

    @Test func stickyUserMessageFindsMatchingUserEntryByID() {
        #expect(stickyUserMessage(withID: "u-1", in: []) == nil)

        let onlyAgent: [TimelineDisplayEntry] = [
            .item(.agentMessage(id: "a-1", text: "Hello"))
        ]
        #expect(stickyUserMessage(withID: "a-1", in: onlyAgent) == nil)

        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let tool = ToolCallState(toolCallId: "tc-1", name: "read", title: "Read", kind: "read", status: .completed, outputText: nil)
        let mixed: [TimelineDisplayEntry] = [
            .item(.userMessage(id: "u-1", text: "First prompt", timestamp: t1)),
            .item(.agentMessage(id: "a-1", text: "First reply")),
            .item(.userMessage(id: "u-2", text: "Latest prompt", timestamp: t2)),
            .toolCallGroup(id: "tg-1", toolCalls: [tool]),
            .item(.agentMessage(id: "a-2", text: "Final reply")),
        ]
        #expect(
            stickyUserMessage(withID: "u-1", in: mixed)
                == StickyUserMessage(id: "u-1", text: "First prompt", images: [], timestamp: t1)
        )
        #expect(
            stickyUserMessage(withID: "u-2", in: mixed)
                == StickyUserMessage(id: "u-2", text: "Latest prompt", images: [], timestamp: t2)
        )
        #expect(stickyUserMessage(withID: "missing", in: mixed) == nil)
    }

    @Test func stickyUserMessagePlacementTracksSectionsAndPushUp() {
        let candidates = [
            StickyUserMessageCandidate(id: "u-1", contentMinY: 16),
            StickyUserMessageCandidate(id: "u-2", contentMinY: 800),
            StickyUserMessageCandidate(id: "u-3", contentMinY: 1800),
        ]

        // バブル上端が topPadding(8pt) に到達する前は stick しない
        #expect(stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 0, headerHeight: 60) == nil)
        #expect(stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 8, headerHeight: 60) == nil)

        // バブル上端が 8pt を越えた瞬間に 0px シフトで u-1 が stick する
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 8.5, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-1", pushUpOffset: 0)
        )

        // u-1 のセクション内では u-1 が stick する
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 400, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-1", pushUpOffset: 0)
        )

        // u-2 が近づいて availableHeaderHeight = (800 - 760) - 8 = 32 < 60 になると u-1 が -28pt 押し上げられる
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 760, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-1", pushUpOffset: -28)
        )

        // u-2 がちょうど y=8pt（visibleMinY=792）に到達すると u-1 は完全に押し出される
        #expect(stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 792, headerHeight: 60) == nil)

        // その直後（visibleMinY=792.5）に u-2 が 0px シフトで stick へバトンタッチする
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 792.5, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-2", pushUpOffset: 0)
        )

        // u-2 のセクション内では末尾の u-3 ではなく u-2 が stick する
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 1200, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-2", pushUpOffset: 0)
        )

        // u-3 のセクションに入ると u-3 が stick する
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: 2200, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-3", pushUpOffset: 0)
        )

        // ツールバー等の topInset がある場合も safe area 下端基準で判定する
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: -52, topInset: 52, headerHeight: 60) == nil
        )
        #expect(
            stickyUserMessagePlacement(sortedCandidates: candidates, visibleMinY: -43, topInset: 52, headerHeight: 60)
                == StickyUserMessagePlacement(messageID: "u-1", pushUpOffset: 0)
        )
    }

    @Test func unpinningForScrollJumpDisablesBottomPinning() {
        let pinned = TimelineScrollState(isPinnedToBottom: true, hasUnreadMessages: false, scrollAnchorMinY: 500)
        let unpinned = pinned.unpinningForScrollJump()
        #expect(!unpinned.isPinnedToBottom)
        #expect(!unpinned.hasUnreadMessages)
        #expect(unpinned.scrollAnchorMinY == nil)

        let withUnread = TimelineScrollState(isPinnedToBottom: true, hasUnreadMessages: true, scrollAnchorMinY: 500)
        #expect(withUnread.unpinningForScrollJump().hasUnreadMessages)
    }

    @Test @MainActor func stickyUserMessageAppearsWhenScrolledPastTopAndHidesWhenVisible() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let longReplies: [TimelineItem] = (1...20).map { index in
            .agentMessage(
                id: "a-\(index)",
                text: "Detailed agent response block \(index).\nSecond line of response \(index) to ensure the timeline overflows well beyond the viewport."
            )
        }
        let session = SessionState(
            sessionId: "test-sticky-user-message",
            cwd: "/tmp",
            title: "Sticky Header Test",
            timeline: [
                .userMessage(id: "u-1", text: "Old prompt"),
                .agentMessage(id: "a-0", text: "Old response"),
                .userMessage(id: "u-2", text: "Remember this latest user message"),
            ] + longReplies,
            isRunning: false
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: TimelineScrollView(
                session: session,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        window.contentView = hostingView
        window.layoutIfNeeded()
        window.displayIfNeeded()

        let scrollView = try #require(await waitForValue { findAllScrollViews(in: hostingView).first })
        await waitUntil {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            return TimelineScrollMetrics.from(scrollView).isAtBottom()
                && hasTopOverlayHeader(in: hostingView, excluding: scrollView)
        }
        #expect(hasTopOverlayHeader(in: hostingView, excluding: scrollView))

        // 最上部までスクロールすると最後のユーザーメッセージが元の位置で見えるため sticky ヘッダーは消える
        await simulateLiveScroll(scrollView, toY: 0)
        await waitUntil {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            return scrollView.contentView.bounds.minY <= 1
                && !hasTopOverlayHeader(in: hostingView, excluding: scrollView)
        }
        #expect(!hasTopOverlayHeader(in: hostingView, excluding: scrollView))

        // 再び最下部へスクロールすると sticky ヘッダーが再表示される
        await simulateLiveScrollToBottom(scrollView)
        await waitUntil {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            return TimelineScrollMetrics.from(scrollView).isAtBottom()
                && hasTopOverlayHeader(in: hostingView, excluding: scrollView)
        }
        #expect(hasTopOverlayHeader(in: hostingView, excluding: scrollView))

        window.contentView = nil
    }

    @Test func visibleTimelineWindowSlicesTrailingEntriesAndCountsHiddenLeading() {
        let entries: [TimelineDisplayEntry] = (0..<50).map { i in
            .item(.userMessage(id: "u-\(i)", text: "msg \(i)"))
        }

        let sliced = visibleTimelineWindow(entries: entries, visibleLimit: 20)
        #expect(sliced.entries.count == 20)
        #expect(sliced.hiddenLeadingCount == 30)
        #expect(sliced.entries.first?.id == "u-30")
        #expect(sliced.entries.last?.id == "u-49")

        let full = visibleTimelineWindow(entries: entries, visibleLimit: 50)
        #expect(full.entries.count == 50)
        #expect(full.hiddenLeadingCount == 0)

        let over = visibleTimelineWindow(entries: entries, visibleLimit: 100)
        #expect(over.entries.count == 50)
        #expect(over.hiddenLeadingCount == 0)
    }

    @Test func nextVisibleEntryLimitGrowsWhenAppendingToWindowedTimeline() {
        #expect(
            nextVisibleEntryLimitAfterCountChange(currentLimit: 26, oldTotalCount: 100, newTotalCount: 102) == 28
        )
        #expect(
            nextVisibleEntryLimitAfterCountChange(currentLimit: 26, oldTotalCount: 10, newTotalCount: 12) == 26
        )
        #expect(
            nextVisibleEntryLimitAfterCountChange(currentLimit: 50, oldTotalCount: 100, newTotalCount: 95) == 50
        )
    }

    @Test @MainActor func upwardScrollInLargeWindowedSessionPrependsWithoutJumping() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        var timeline: [TimelineItem] = []
        for index in 0..<45 {
            timeline.append(.userMessage(id: "u-\(index)", text: "Question \(index)"))
            timeline.append(
                .agentMessage(
                    id: "a-\(index)",
                    text: "Answer \(index) with enough text to span a couple of lines in the timeline view.\nSecond line for item \(index)."
                )
            )
        }

        let session = SessionState(
            sessionId: "large-windowed-scroll",
            cwd: "/tmp",
            title: "Large Windowed Scroll",
            timeline: timeline,
            isRunning: false
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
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
        try await Task.sleep(for: .milliseconds(250))

        let scrollView = try #require(findAllScrollViews(in: hostingView).max(by: { $0.frame.height < $1.frame.height }))
        let initial = TimelineScrollMetrics.from(scrollView)
        #expect(initial.isAtBottom())
        let initialHeight = initial.contentHeight

        var maxStepDistanceDelta: Double = 0
        var prevDist = initial.distanceFromBottom
        var reachedTopWithFullContent = false

        for _ in 1...250 {
            sendScrollWheelEvent(to: scrollView, delta: 120, phase: .began)
            try await Task.sleep(for: .milliseconds(16))
            sendScrollWheelEvent(to: scrollView, delta: 0, phase: .ended)
            try await Task.sleep(for: .milliseconds(16))
            let metrics = TimelineScrollMetrics.from(scrollView)
            maxStepDistanceDelta = max(maxStepDistanceDelta, abs(metrics.distanceFromBottom - prevDist))
            prevDist = metrics.distanceFromBottom
            if metrics.visibleMinY <= 1 && metrics.contentHeight > initialHeight * 2.5 {
                reachedTopWithFullContent = true
                break
            }
        }

        let finalMetrics = TimelineScrollMetrics.from(scrollView)
        #expect(finalMetrics.contentHeight > initialHeight * 2.5, "Expected earlier chunks to be prepended, height stayed \(finalMetrics.contentHeight) vs initial \(initialHeight)")
        #expect(reachedTopWithFullContent, "Expected to reach the top of all 90 entries, final minY=\(finalMetrics.visibleMinY), height=\(finalMetrics.contentHeight)")
        #expect(maxStepDistanceDelta <= 180, "Upward scroll across chunk boundaries should not jump, but saw delta of \(maxStepDistanceDelta)pt")

        window.contentView = nil
    }
}

@MainActor
private func hasTopOverlayHeader(in hostingView: NSView, excluding scrollView: NSScrollView) -> Bool {
    hostingView.subviews.contains { subview in
        subview !== scrollView
            && !subview.isHidden
            && subview.frame.height > 10
            && subview.frame.height < hostingView.bounds.height * 0.5
    }
}

@MainActor
func makeSolidTestPNGData(width: Int, height: Int) throws -> Data {
    let rep = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    )
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.systemBlue.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    return try #require(rep.representation(using: .png, properties: [:]))
}

@MainActor
func writeSolidTestPNG(to url: URL, width: Int, height: Int) throws -> URL {
    let data = try makeSolidTestPNGData(width: width, height: height)
    try data.write(to: url)
    return url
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
func findAllScrollViews(in view: NSView) -> [NSScrollView] {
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
func sendScrollWheelEvent(to scrollView: NSScrollView, delta: Double, phase: NSEvent.Phase) {
    guard let cg = CGEvent(
        scrollWheelEvent2Source: nil,
        units: .pixel,
        wheelCount: 1,
        wheel1: Int32(delta.rounded()),
        wheel2: 0,
        wheel3: 0
    ) else { return }
    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: delta)
    cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta)
    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
    guard let event = NSEvent(cgEvent: cg) else { return }
    scrollView.scrollWheel(with: event)
}

@MainActor
private func simulateLiveScroll(_ scrollView: NSScrollView, targetY: () -> CGFloat) async {
    for _ in 0..<24 {
        let remaining = Double(scrollView.contentView.bounds.minY - targetY())
        if abs(remaining) <= 4 {
            break
        }
        let step = remaining.sign == .minus ? max(remaining, -240) : min(remaining, 240)
        sendScrollWheelEvent(to: scrollView, delta: step, phase: .began)
        try? await Task.sleep(for: .milliseconds(5))
        sendScrollWheelEvent(to: scrollView, delta: 0, phase: .ended)
        try? await Task.sleep(for: .milliseconds(5))
    }
}
