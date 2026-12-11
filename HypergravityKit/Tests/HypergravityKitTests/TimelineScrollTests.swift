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
}
