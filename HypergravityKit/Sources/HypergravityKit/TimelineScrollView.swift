import AppKit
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

    @MainActor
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

    func shouldFollowContentHeightGrowth(
        from oldHeight: Double,
        to newHeight: Double,
        widthChanged: Bool = false
    ) -> Bool {
        !widthChanged && isPinnedToBottom && oldHeight > 0 && newHeight > oldHeight + 0.5
    }
}

struct TimelineScrollView: View {
    /// UI 再描画を伴わないスクロール追跡状態（`body` の再評価トリガーから分離する）
    private final class ScrollTracker {
        var state: TimelineScrollState
        var isUserScrolling = false
        var followScrollTask: Task<Void, Never>?

        init(state: TimelineScrollState) {
            self.state = state
        }
    }

    let session: SessionState
    let groupToolCalls: Bool
    let thoughtTranslationStrategy: ThoughtTranslationStrategy

    @State private var tracker: ScrollTracker
    @State private var hasUnreadMessages: Bool

    init(
        session: SessionState,
        groupToolCalls: Bool,
        thoughtTranslationStrategy: ThoughtTranslationStrategy,
        initialScrollState: TimelineScrollState = TimelineScrollState()
    ) {
        self.session = session
        self.groupToolCalls = groupToolCalls
        self.thoughtTranslationStrategy = thoughtTranslationStrategy
        _tracker = State(initialValue: ScrollTracker(state: initialScrollState))
        _hasUnreadMessages = State(initialValue: initialScrollState.hasUnreadMessages)
    }

    private static func updateScrollState(
        _ next: TimelineScrollState,
        tracker: ScrollTracker,
        hasUnreadMessages: Binding<Bool>
    ) {
        tracker.state = next
        if hasUnreadMessages.wrappedValue != next.hasUnreadMessages {
            hasUnreadMessages.wrappedValue = next.hasUnreadMessages
        }
    }

    private func updateScrollState(_ next: TimelineScrollState) {
        Self.updateScrollState(next, tracker: tracker, hasUnreadMessages: $hasUnreadMessages)
    }

    private func scheduleFollowScrollToBottom(using proxy: ScrollViewProxy) {
        guard tracker.followScrollTask == nil else { return }
        tracker.followScrollTask = Task {
            await Task.yield()
            tracker.followScrollTask = nil
            guard !Task.isCancelled, tracker.state.isPinnedToBottom, !tracker.isUserScrolling else { return }
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    var body: some View {
        let entries = groupTimelineItems(session.timeline, groupToolCalls: groupToolCalls)
        ScrollViewReader { proxy in
            List {
                if session.timeline.isEmpty {
                    emptyConversationPlaceholder(cwd: session.cwd)
                        .timelineListRow(top: 16, bottom: 16)
                } else {
                    let firstId = entries.first?.id
                    let lastId = entries.last?.id
                    ForEach(entries) { entry in
                        let isLast = entry.id == lastId
                        Group {
                            switch entry {
                            case .item(let item):
                                TimelineItemView(
                                    item: item,
                                    thoughtTranslationStrategy: thoughtTranslationStrategy,
                                    cwd: session.cwd
                                )
                            case .toolCallGroup(_, let toolCalls):
                                ToolCallGroupView(toolCalls: toolCalls, cwd: session.cwd)
                            }
                        }
                        .background {
                            if isLast {
                                Color.clear
                                    .onGeometryChange(for: CGSize.self) { geometry in
                                        geometry.size
                                    } action: { oldSize, newSize in
                                        guard oldSize != .zero, newSize != .zero else { return }
                                        let widthChanged = abs(newSize.width - oldSize.width) > 0.5
                                        if !tracker.isUserScrolling
                                            && tracker.state.shouldFollowContentHeightGrowth(
                                                from: Double(oldSize.height),
                                                to: Double(newSize.height),
                                                widthChanged: widthChanged
                                            )
                                        {
                                            scheduleFollowScrollToBottom(using: proxy)
                                        }
                                    }
                            }
                        }
                        .id(entry.id)
                        .timelineListRow(top: entry.id == firstId ? 16 : 6, bottom: 6)
                    }
                }

                if session.isRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Thinking...")
                            .font(.body)
                            .foregroundStyle(.secondary)
                        if let startedAt = thinkingStartedAt(for: session) {
                            LiveDurationText(startDate: startedAt)
                        }
                    }
                    .padding(.top, 4)
                    .id("running-indicator")
                    .timelineListRow(top: 6, bottom: 6)
                }

                Color.clear
                    .frame(height: 1)
                    .id("bottom-anchor")
                    .timelineListRow(top: 0, bottom: 10)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .background(
                TimelineListScrollObserver { [tracker, unreadBinding = $hasUnreadMessages] metrics, isUserScrolling, isLiveScrolling in
                    tracker.isUserScrolling = isLiveScrolling
                    Self.updateScrollState(
                        tracker.state.updatingScrollMetrics(
                            metrics,
                            isUserScrolling: isUserScrolling
                        ),
                        tracker: tracker,
                        hasUnreadMessages: unreadBinding
                    )
                }
            )
            .task(id: session.timeline.last) {
                guard let newLast = session.timeline.last else { return }
                let isUserMessage: Bool
                if case .userMessage = newLast {
                    isUserMessage = true
                } else {
                    isUserMessage = false
                }
                let result = tracker.state.receivingTimelineUpdate(isUserMessage: isUserMessage)
                updateScrollState(result.state)
                if result.shouldScrollToBottom && (isUserMessage || !tracker.isUserScrolling) {
                    tracker.followScrollTask?.cancel()
                    tracker.followScrollTask = nil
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
                if isRunning && tracker.state.isPinnedToBottom {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onDisappear {
                tracker.followScrollTask?.cancel()
                tracker.followScrollTask = nil
            }
            .overlay(alignment: .bottom) {
                if hasUnreadMessages {
                    newMessagesPillButton {
                        tracker.followScrollTask?.cancel()
                        tracker.followScrollTask = nil
                        updateScrollState(tracker.state.jumpingToBottom())
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: hasUnreadMessages)
        }
    }

    private func newMessagesPillButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("New messages", systemImage: "arrow.down")
                .font(.body.weight(.medium))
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
                .font(.title.weight(.semibold))
            Text("Working directory: \(cwd)")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Type a prompt below or start with / for CLI commands.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

private extension View {
    func timelineListRow(top: CGFloat, bottom: CGFloat) -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowBackground(Color.clear)
    }
}

/// macOS の `List`（`ListCoreScrollView`）では SwiftUI の `.onScrollPhaseChange` が
/// スクロール時に発火しないため、背後の `NSScrollView` 通知を直接購読してスクロール位置を監視する。
private struct TimelineListScrollObserver: NSViewRepresentable {
    typealias ScrollHandler = (_ metrics: TimelineScrollMetrics, _ isUserScrolling: Bool, _ isLiveScrolling: Bool) -> Void

    let onScrollEvent: ScrollHandler

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        view.onScrollEvent = onScrollEvent
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        nsView.onScrollEvent = onScrollEvent
        nsView.attachIfNeeded()
    }

    final class ObserverNSView: NSView {
        var onScrollEvent: ScrollHandler?
        private weak var attachedScrollView: NSScrollView?
        private var isLiveScrolling = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                detach()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        override func layout() {
            super.layout()
            attachIfNeeded()
        }

        isolated deinit {
            detach()
        }

        func attachIfNeeded() {
            guard attachedScrollView == nil, window != nil else { return }
            guard let scrollView = findMatchingScrollView() else { return }
            attachedScrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true

            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(handleWillStartLiveScroll(_:)),
                name: NSScrollView.willStartLiveScrollNotification,
                object: scrollView
            )
            center.addObserver(
                self,
                selector: #selector(handleDidLiveScroll(_:)),
                name: NSScrollView.didLiveScrollNotification,
                object: scrollView
            )
            center.addObserver(
                self,
                selector: #selector(handleDidEndLiveScroll(_:)),
                name: NSScrollView.didEndLiveScrollNotification,
                object: scrollView
            )
            center.addObserver(
                self,
                selector: #selector(handleBoundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
        }

        private func detach() {
            NotificationCenter.default.removeObserver(self)
            attachedScrollView = nil
            isLiveScrolling = false
        }

        private func findMatchingScrollView() -> NSScrollView? {
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let targetFrame = convert(bounds, to: nil)
            var ancestor = superview
            var visited: NSView = self
            while let container = ancestor {
                for sibling in container.subviews where sibling !== visited {
                    if let found = Self.findMatchingTableScrollView(in: sibling, matchingWindowFrame: targetFrame) {
                        return found
                    }
                }
                visited = container
                ancestor = container.superview
            }
            return nil
        }

        private static func findMatchingTableScrollView(
            in view: NSView,
            matchingWindowFrame targetFrame: NSRect
        ) -> NSScrollView? {
            if let scrollView = view as? NSScrollView,
               scrollView.documentView is NSTableView,
               framesApproximatelyEqual(scrollView.convert(scrollView.bounds, to: nil), targetFrame)
            {
                return scrollView
            }
            for subview in view.subviews {
                if let found = findMatchingTableScrollView(in: subview, matchingWindowFrame: targetFrame) {
                    return found
                }
            }
            return nil
        }

        private static func framesApproximatelyEqual(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
            let tolerance: CGFloat = 2
            return abs(lhs.origin.x - rhs.origin.x) <= tolerance
                && abs(lhs.origin.y - rhs.origin.y) <= tolerance
                && abs(lhs.size.width - rhs.size.width) <= tolerance
                && abs(lhs.size.height - rhs.size.height) <= tolerance
        }

        @objc private func handleWillStartLiveScroll(_ notification: Notification) {
            guard let scrollView = attachedScrollView else { return }
            isLiveScrolling = true
            onScrollEvent?(TimelineScrollMetrics.from(scrollView), true, true)
        }

        @objc private func handleDidLiveScroll(_ notification: Notification) {
            guard let scrollView = attachedScrollView else { return }
            onScrollEvent?(TimelineScrollMetrics.from(scrollView), true, isLiveScrolling)
        }

        @objc private func handleDidEndLiveScroll(_ notification: Notification) {
            guard let scrollView = attachedScrollView else { return }
            isLiveScrolling = false
            onScrollEvent?(TimelineScrollMetrics.from(scrollView), true, false)
        }

        @objc private func handleBoundsDidChange(_ notification: Notification) {
            guard let scrollView = attachedScrollView, !isLiveScrolling else { return }
            let userInitiated = Self.isUserInitiatedBoundsChange(in: scrollView, event: NSApp.currentEvent)
            onScrollEvent?(TimelineScrollMetrics.from(scrollView), userInitiated, false)
        }

        private static func isUserInitiatedBoundsChange(
            in scrollView: NSScrollView,
            event: NSEvent?
        ) -> Bool {
            guard let event, event.window === scrollView.window else { return false }
            if event.type == .scrollWheel {
                return true
            }
            if event.type == .keyDown {
                guard let responderView = scrollView.window?.firstResponder as? NSView else {
                    return false
                }
                return responderView.isDescendant(of: scrollView)
            }
            if event.type == .leftMouseDown || event.type == .leftMouseDragged,
               let scroller = scrollView.verticalScroller,
               !scroller.isHidden
            {
                let point = scroller.convert(event.locationInWindow, from: nil)
                return scroller.isMousePoint(point, in: scroller.bounds)
            }
            return false
        }
    }
}

#Preview("Thinking Elapsed Duration") {
    let now = Date()
    let completedTool = ToolCallState(
        toolCallId: "t1",
        name: "run_command",
        title: "swift test",
        kind: "execute",
        status: .failed,
        outputText: nil,
        startedAt: now.addingTimeInterval(-35.1),
        completedAt: now.addingTimeInterval(-1.2)
    )
    let session = SessionState(
        sessionId: "preview-thinking",
        cwd: "/Users/example/project",
        title: "Preview Thinking",
        timeline: [
            .userMessage(id: "u-1", text: "テストを実行してください", timestamp: now.addingTimeInterval(-40)),
            .toolCall(completedTool, timestamp: now.addingTimeInterval(-35.1)),
        ],
        isRunning: true
    )
    TimelineScrollView(
        session: session,
        groupToolCalls: true,
        thoughtTranslationStrategy: .highFidelity
    )
    .frame(width: 560, height: 220)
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
