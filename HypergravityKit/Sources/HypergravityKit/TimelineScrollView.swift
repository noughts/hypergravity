import SwiftUI

nonisolated struct TimelineScrollMetrics: Equatable, Sendable {
    let visibleMinY: Double
    let visibleMaxY: Double
    let contentHeight: Double
    let bottomInset: Double

    /// コンテンツ下端（bottomInset 込み）から現在の表示領域下端までの距離（pt）。
    /// 0 以下のときは最下部に到達している（またはコンテンツがビューポート内に収まっている）。
    var distanceFromBottom: Double {
        (contentHeight + bottomInset) - visibleMaxY
    }

    func isAtBottom(threshold: Double = TimelineScrollState.defaultBottomThreshold) -> Bool {
        distanceFromBottom <= threshold
    }
}

nonisolated struct TimelineScrollState: Equatable, Sendable {
    static let defaultBottomThreshold: Double = 32
    /// 上方向スクロールとみなす最小移動量（サブピクセル誤差や微小なレイアウト揺れを無視する）
    static let upwardScrollEpsilon: Double = 2

    /// 最下部に追従しているか（true のとき新着レスポンスで自動スクロールする）
    var isPinnedToBottom: Bool = true
    /// 最下部から離れている間に新着レスポンスが届いたか
    var hasUnreadMessages: Bool = false
    /// 上方向スクロールを検知するための基準 Y 座標
    var scrollAnchorMinY: Double?

    func updatingScrollMetrics(
        _ metrics: TimelineScrollMetrics,
        isUserScrolling: Bool,
        threshold: Double = Self.defaultBottomThreshold
    ) -> TimelineScrollState {
        var next = self
        if metrics.isAtBottom(threshold: threshold) {
            next.isPinnedToBottom = true
            next.hasUnreadMessages = false
            next.scrollAnchorMinY = metrics.visibleMinY
            return next
        }

        // プログラムからのスクロールや LazyVStack のレイアウト再計算では追従を解除しない
        guard isUserScrolling else {
            return next
        }

        if let anchorY = scrollAnchorMinY {
            if metrics.visibleMinY < anchorY - Self.upwardScrollEpsilon {
                next.isPinnedToBottom = false
                next.scrollAnchorMinY = metrics.visibleMinY
            } else if metrics.visibleMinY > anchorY {
                // 下方向へ移動したときは新しい基準点に更新し、微小な上移動の累積検知を壊さない
                next.scrollAnchorMinY = metrics.visibleMinY
            }
        } else {
            next.isPinnedToBottom = false
            next.scrollAnchorMinY = metrics.visibleMinY
        }
        return next
    }

    func receivingTimelineUpdate(
        isUserMessage: Bool
    ) -> (state: TimelineScrollState, shouldScrollToBottom: Bool) {
        var next = self
        if isUserMessage {
            next.isPinnedToBottom = true
            next.hasUnreadMessages = false
            next.scrollAnchorMinY = nil
            return (next, true)
        }
        if isPinnedToBottom {
            next.hasUnreadMessages = false
            return (next, true)
        }
        next.hasUnreadMessages = true
        return (next, false)
    }

    func jumpingToBottom() -> TimelineScrollState {
        TimelineScrollState(
            isPinnedToBottom: true,
            hasUnreadMessages: false,
            scrollAnchorMinY: nil
        )
    }

    func resettingForSessionChange() -> TimelineScrollState {
        TimelineScrollState()
    }

    func shouldFollowContentGrowth(
        from oldMetrics: TimelineScrollMetrics,
        to newMetrics: TimelineScrollMetrics
    ) -> Bool {
        isPinnedToBottom
            && newMetrics.contentHeight > oldMetrics.contentHeight + 0.5
            && !newMetrics.isAtBottom(threshold: 1)
    }
}

struct TimelineScrollView: View {
    let session: SessionState
    let groupToolCalls: Bool
    let thoughtTranslationStrategy: ThoughtTranslationStrategy

    @State private var scrollState: TimelineScrollState
    @State private var isUserScrolling = false

    init(
        session: SessionState,
        groupToolCalls: Bool,
        thoughtTranslationStrategy: ThoughtTranslationStrategy,
        initialScrollState: TimelineScrollState = TimelineScrollState()
    ) {
        self.session = session
        self.groupToolCalls = groupToolCalls
        self.thoughtTranslationStrategy = thoughtTranslationStrategy
        _scrollState = State(initialValue: initialScrollState)
    }

    var body: some View {
        let entries = groupTimelineItems(session.timeline, groupToolCalls: groupToolCalls)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.timeline.isEmpty {
                        emptyConversationPlaceholder(cwd: session.cwd)
                    } else {
                        ForEach(entries) { entry in
                            switch entry {
                            case .item(let item):
                                TimelineItemView(
                                    item: item,
                                    thoughtTranslationStrategy: thoughtTranslationStrategy,
                                    cwd: session.cwd
                                )
                                .id(entry.id)
                            case .toolCallGroup(_, let toolCalls):
                                ToolCallGroupView(toolCalls: toolCalls, cwd: session.cwd)
                                    .id(entry.id)
                            }
                        }
                    }

                    if session.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Thinking...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                        .id("running-indicator")
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(16)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { _, newPhase, context in
                let userScrolling = newPhase == .interacting || newPhase == .decelerating
                isUserScrolling = userScrolling
                let metrics = TimelineScrollMetrics(
                    visibleMinY: Double(context.geometry.visibleRect.minY),
                    visibleMaxY: Double(context.geometry.visibleRect.maxY),
                    contentHeight: Double(context.geometry.contentSize.height),
                    bottomInset: Double(context.geometry.contentInsets.bottom)
                )
                scrollState = scrollState.updatingScrollMetrics(metrics, isUserScrolling: userScrolling)
            }
            .onScrollGeometryChange(for: TimelineScrollMetrics.self) { geometry in
                TimelineScrollMetrics(
                    visibleMinY: Double(geometry.visibleRect.minY),
                    visibleMaxY: Double(geometry.visibleRect.maxY),
                    contentHeight: Double(geometry.contentSize.height),
                    bottomInset: Double(geometry.contentInsets.bottom)
                )
            } action: { oldMetrics, newMetrics in
                scrollState = scrollState.updatingScrollMetrics(newMetrics, isUserScrolling: isUserScrolling)
                if scrollState.shouldFollowContentGrowth(from: oldMetrics, to: newMetrics) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .task(id: session.timeline.last) {
                guard let newLast = session.timeline.last else { return }
                let isUserMessage: Bool
                if case .userMessage = newLast {
                    isUserMessage = true
                } else {
                    isUserMessage = false
                }
                let result = scrollState.receivingTimelineUpdate(isUserMessage: isUserMessage)
                scrollState = result.state
                if result.shouldScrollToBottom {
                    if isUserMessage {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    } else {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
            }
            .onChange(of: session.isRunning) { _, isRunning in
                if isRunning && scrollState.isPinnedToBottom {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .overlay(alignment: .bottom) {
                if scrollState.hasUnreadMessages {
                    newMessagesPillButton {
                        scrollState = scrollState.jumpingToBottom()
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: scrollState.hasUnreadMessages)
        }
    }

    private func newMessagesPillButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("New messages", systemImage: "arrow.down")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .accessibilityIdentifier("timeline-new-messages-pill")
    }

    private func emptyConversationPlaceholder(cwd: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Hypergravity")
                .font(.title2.weight(.semibold))
            Text("Working directory: \(cwd)")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Type a prompt below or start with / for CLI commands.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

#Preview("New Messages Pill") {
    let sampleItems: [TimelineItem] = (1...12).flatMap { index in
        [
            TimelineItem.userMessage(id: "u-\(index)", text: "Question \(index): Can you inspect the timeline scroll behavior?"),
            TimelineItem.agentMessage(id: "a-\(index)", text: "Response \(index): Checking how the scroll view tracks the bottom edge while streaming responses arrive."),
        ]
    }
    let session = SessionState(
        sessionId: "preview-session",
        cwd: "/Users/example/project",
        title: "Preview Session",
        timeline: sampleItems,
        isRunning: true
    )
    TimelineScrollView(
        session: session,
        groupToolCalls: true,
        thoughtTranslationStrategy: .highFidelity,
        initialScrollState: TimelineScrollState(isPinnedToBottom: false, hasUnreadMessages: true)
    )
    .frame(width: 640, height: 480)
}
