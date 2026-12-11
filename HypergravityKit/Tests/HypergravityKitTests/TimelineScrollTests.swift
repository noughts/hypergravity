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
                groupToolCalls: true,
                thoughtTranslationStrategy: .highFidelity
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        window.contentView = hostingView
        window.layoutIfNeeded()

        try await Task.sleep(for: .milliseconds(250))

        let scrollView = try #require(findTableScrollView(in: hostingView))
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
                groupToolCalls: true,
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
        simulateLiveScroll(scrollView, toY: targetUpY)
        try await Task.sleep(for: .milliseconds(200))

        let scrolledUpMinY = scrollView.contentView.bounds.minY
        #expect(scrolledUpMinY < bottomAfterFollow - 50)

        // 3. 最下部から離れている間に新着エージェントメッセージが届いても強制スクロールしない
        try await appendAgentMessage(id: "a-unpinned-1", text: "Incoming 1\nIncoming 2\nIncoming 3\nIncoming 4")

        let metricsAfterIncoming = TimelineScrollMetrics.from(scrollView)
        #expect(!metricsAfterIncoming.isAtBottom())
        #expect(abs(metricsAfterIncoming.visibleMinY - Double(scrolledUpMinY)) < 120)

        // 4. ユーザーが最下部まで戻すと、次の新着メッセージで再び自動追従する
        let maxScrollY = max(
            0,
            (scrollView.documentView?.frame.height ?? 0) + scrollView.contentInsets.bottom - scrollView.contentView.bounds.height
        )
        simulateLiveScroll(scrollView, toY: maxScrollY)
        try await Task.sleep(for: .milliseconds(200))

        let bottomAfterManualReturn = scrollView.contentView.bounds.minY
        try await appendAgentMessage(id: "a-resumed-1", text: "Resumed 1\nResumed 2\nResumed 3\nResumed 4")

        #expect(scrollView.contentView.bounds.minY > bottomAfterManualReturn)

        window.contentView = nil
    }
}

@MainActor
private func findTableScrollView(in view: NSView) -> NSScrollView? {
    if let scrollView = view as? NSScrollView, scrollView.documentView is NSTableView {
        return scrollView
    }
    for subview in view.subviews {
        if let found = findTableScrollView(in: subview) {
            return found
        }
    }
    return nil
}

@MainActor
private func simulateLiveScroll(_ scrollView: NSScrollView, toY: CGFloat) {
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: toY))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
}
