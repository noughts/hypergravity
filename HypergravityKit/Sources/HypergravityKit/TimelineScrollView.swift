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

    static func from(_ geometry: ScrollGeometry) -> TimelineScrollMetrics {
        TimelineScrollMetrics(
            visibleMinY: Double(geometry.visibleRect.minY),
            visibleMaxY: Double(geometry.visibleRect.maxY),
            contentHeight: Double(geometry.contentSize.height),
            bottomInset: Double(geometry.contentInsets.bottom)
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

        // プログラムからのスクロールや List のレイアウト再計算では追従を解除しないが、
        // 自動追従で下方向へ進んだときは基準点を更新しておき、直後の上スクロールを確実にとらえる
        guard isUserScrolling else {
            if isPinnedToBottom {
                next.scrollAnchorMinY = max(scrollAnchorMinY ?? metrics.visibleMinY, metrics.visibleMinY)
            }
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

nonisolated struct VisibleTimelineTail: Equatable, Sendable {
    let lastItemID: String
    let isUserMessage: Bool
}

nonisolated func visibleTimelineTail(for entries: [TimelineDisplayEntry]) -> VisibleTimelineTail? {
    guard let last = entries.last else { return nil }
    let (lastItemID, isUserMessage): (String, Bool) = switch last {
    case .item(.userMessage(let id, _, _, _)):
        (id, true)
    case .item(let item):
        (item.id, false)
    case .toolCallGroup(let groupID, let toolCalls):
        (toolCalls.last?.toolCallId ?? groupID, false)
    }
    return VisibleTimelineTail(
        lastItemID: lastItemID,
        isUserMessage: isUserMessage
    )
}

nonisolated func visibleTimelineWindow(
    entries: [TimelineDisplayEntry],
    visibleLimit: Int
) -> (entries: [TimelineDisplayEntry], hiddenLeadingCount: Int) {
    let clampedLimit = max(1, visibleLimit)
    guard entries.count > clampedLimit else {
        return (entries, 0)
    }
    let startIndex = entries.count - clampedLimit
    return (Array(entries[startIndex...]), startIndex)
}

nonisolated func nextVisibleEntryLimitAfterCountChange(
    currentLimit: Int,
    oldTotalCount: Int,
    newTotalCount: Int
) -> Int {
    guard newTotalCount > oldTotalCount, currentLimit < oldTotalCount else {
        return currentLimit
    }
    return currentLimit + (newTotalCount - oldTotalCount)
}

/// 先頭へ古いエントリを追加した際に、追加された高さ分だけ `NSScrollView` の表示原点を同期補正して
/// 視覚的なジャンプを防ぐヘルパー。
@MainActor
private final class ScrollViewPrependAnchorController {
    private weak var scrollView: NSScrollView?
    private var frameObserver: NSObjectProtocol?
    private var pendingPrepend: (oldHeight: CGFloat, oldMinY: CGFloat)?

    deinit {
        if let frameObserver {
            NotificationCenter.default.removeObserver(frameObserver)
        }
    }

    func attach(to scrollView: NSScrollView?) {
        guard self.scrollView !== scrollView else { return }
        detach()
        self.scrollView = scrollView
    }

    func detach() {
        stopObservingFrameChanges()
        scrollView = nil
        pendingPrepend = nil
    }

    func beginPrepend() {
        stopObservingFrameChanges()
        guard let scrollView, let documentView = scrollView.documentView else { return }
        pendingPrepend = (
            oldHeight: documentView.frame.height,
            oldMinY: scrollView.contentView.bounds.minY
        )
        documentView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: documentView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDocumentFrameChange()
            }
        }
    }

    private func stopObservingFrameChanges() {
        if let frameObserver {
            NotificationCenter.default.removeObserver(frameObserver)
            self.frameObserver = nil
        }
    }

    private func handleDocumentFrameChange() {
        guard let pending = pendingPrepend,
              let scrollView,
              let documentView = scrollView.documentView else {
            stopObservingFrameChanges()
            return
        }
        let deltaHeight = documentView.frame.height - pending.oldHeight
        guard deltaHeight > 0.5 else { return }
        pendingPrepend = nil
        stopObservingFrameChanges()
        let clipView = scrollView.contentView
        let targetOrigin = NSPoint(
            x: clipView.bounds.origin.x,
            y: max(0, pending.oldMinY + deltaHeight)
        )
        clipView.setBoundsOrigin(targetOrigin)
        scrollView.reflectScrolledClipView(clipView)
    }
}

private struct ScrollViewPrependAnchorRepresentable: NSViewRepresentable {
    let controller: ScrollViewPrependAnchorController

    func makeNSView(context: Context) -> AnchorProbeView {
        let view = AnchorProbeView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: AnchorProbeView, context: Context) {
        nsView.controller = controller
        controller.attach(to: nsView.enclosingScrollView)
    }

    final class AnchorProbeView: NSView {
        weak var controller: ScrollViewPrependAnchorController?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            controller?.attach(to: enclosingScrollView)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            controller?.attach(to: enclosingScrollView)
        }
    }
}

private nonisolated struct TopPrependState: Equatable, Sendable {
    let hasNonZeroOffset: Bool
    let isNearTop: Bool
    let fitsInViewport: Bool
}

struct TimelineScrollView: View {
    static let initialVisibleEntryCount = 26
    static let prependChunkSize = 30
    private static let prependTriggerTopDistance: Double = 450

    /// UI 再描画を伴わないスクロール追跡状態（`body` の再評価トリガーから分離する）
    private final class ScrollTracker {
        var state: TimelineScrollState
        var isUserScrolling = false
        var lastShowThoughts: Bool
        var hasObservedNonZeroOffset = false
        var followScrollTask: Task<Void, Never>?
        var pendingAnimationDuration: Double?
        var pendingForce = false
        let prependAnchor = ScrollViewPrependAnchorController()

        init(state: TimelineScrollState, showThoughts: Bool) {
            self.state = state
            self.lastShowThoughts = showThoughts
        }

        func cancelPendingFollowScroll() {
            followScrollTask?.cancel()
            followScrollTask = nil
            pendingAnimationDuration = nil
            pendingForce = false
        }
    }

    let session: SessionState
    let showThoughts: Bool
    let showFileDiffs: Bool
    let thoughtTranslationStrategy: ThoughtTranslationStrategy

    @State private var tracker: ScrollTracker
    @State private var hasUnreadMessages: Bool
    @State private var visibleEntryLimit: Int = TimelineScrollView.initialVisibleEntryCount

    init(
        session: SessionState,
        showThoughts: Bool = true,
        showFileDiffs: Bool = true,
        thoughtTranslationStrategy: ThoughtTranslationStrategy,
        initialScrollState: TimelineScrollState = TimelineScrollState()
    ) {
        self.session = session
        self.showThoughts = showThoughts
        self.showFileDiffs = showFileDiffs
        self.thoughtTranslationStrategy = thoughtTranslationStrategy
        _tracker = State(initialValue: ScrollTracker(state: initialScrollState, showThoughts: showThoughts))
        _hasUnreadMessages = State(initialValue: initialScrollState.hasUnreadMessages)
    }

    private func updateScrollState(_ next: TimelineScrollState) {
        tracker.state = next
        if hasUnreadMessages != next.hasUnreadMessages {
            hasUnreadMessages = next.hasUnreadMessages
        }
    }

    private func scheduleFollowScrollToBottom(
        using proxy: ScrollViewProxy,
        animationDuration: Double? = nil,
        force: Bool = false
    ) {
        if let animationDuration {
            tracker.pendingAnimationDuration = max(tracker.pendingAnimationDuration ?? 0, animationDuration)
        }
        tracker.pendingForce = tracker.pendingForce || force
        guard tracker.followScrollTask == nil else { return }
        tracker.followScrollTask = Task {
            await Task.yield()
            let duration = tracker.pendingAnimationDuration
            let shouldForce = tracker.pendingForce
            tracker.followScrollTask = nil
            tracker.pendingAnimationDuration = nil
            tracker.pendingForce = false
            guard !Task.isCancelled, tracker.state.isPinnedToBottom, (shouldForce || !tracker.isUserScrolling) else { return }
            if let duration {
                withAnimation(.easeOut(duration: duration)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            } else {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
    }

    private func prependEarlierEntriesIfNeeded(totalEntryCount: Int) {
        guard visibleEntryLimit < totalEntryCount else { return }
        tracker.prependAnchor.beginPrepend()
        visibleEntryLimit = min(totalEntryCount, visibleEntryLimit + Self.prependChunkSize)
    }

    var body: some View {
        let allEntries = groupTimelineItems(
            session.timeline,
            showThoughts: showThoughts,
            hideStreamingTrailingAgentMessage: session.isActivelyRunning
        )
        let window = visibleTimelineWindow(entries: allEntries, visibleLimit: visibleEntryLimit)
        let entries = window.entries
        let hasHiddenLeadingEntries = window.hiddenLeadingCount > 0
        let visibleTail = visibleTimelineTail(for: allEntries)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if session.timeline.isEmpty {
                        emptyConversationPlaceholder(cwd: session.cwd)
                    } else {
                        let lastId = entries.last?.id
                        ForEach(entries) { entry in
                            let isLast = entry.id == lastId
                            Group {
                                switch entry {
                                case .item(let item):
                                    TimelineItemView(
                                        item: item,
                                        thoughtTranslationStrategy: thoughtTranslationStrategy,
                                        cwd: session.cwd,
                                        showFileDiffs: showFileDiffs
                                    )
                                case .toolCallGroup(_, let toolCalls):
                                    ToolCallGroupView(
                                        toolCalls: toolCalls,
                                        cwd: session.cwd,
                                        showFileDiffs: showFileDiffs
                                    )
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
                        }
                    }

                    if session.isActivelyRunning {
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
                    } else if session.isWaitingForBackgroundTasks {
                        HStack(spacing: 8) {
                            Image(systemName: "clock")
                            Text("Waiting for background tasks…")
                        }
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                        .id("waiting-background-tasks-indicator")
                    }

                    Color.clear
                        .frame(height: 1)
                        .background(ScrollViewPrependAnchorRepresentable(controller: tracker.prependAnchor))
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 10)
            }
            .defaultScrollAnchor(.bottom)
            .onScrollPhaseChange { oldPhase, newPhase, context in
                let wasUserScrolling = oldPhase == .interacting || oldPhase == .decelerating
                let isUserScrolling = newPhase == .interacting || newPhase == .decelerating
                tracker.isUserScrolling = isUserScrolling
                let metrics = TimelineScrollMetrics.from(context.geometry)
                updateScrollState(
                    tracker.state.updatingScrollMetrics(
                        metrics,
                        isUserScrolling: isUserScrolling || wasUserScrolling
                    )
                )
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                TimelineScrollMetrics.from(geometry).isAtBottom()
            } action: { _, isAtBottom in
                if isAtBottom && !tracker.state.isPinnedToBottom {
                    updateScrollState(tracker.state.jumpingToBottom())
                }
            }
            .onScrollGeometryChange(for: TopPrependState.self) { geometry in
                let minY = Double(geometry.visibleRect.minY)
                let contentHeight = Double(geometry.contentSize.height)
                let containerHeight = Double(geometry.containerSize.height)
                let fitsInViewport = containerHeight > 0 && contentHeight <= containerHeight + 1
                return TopPrependState(
                    hasNonZeroOffset: minY > 1,
                    isNearTop: minY < Self.prependTriggerTopDistance,
                    fitsInViewport: fitsInViewport
                )
            } action: { _, topState in
                if topState.hasNonZeroOffset {
                    tracker.hasObservedNonZeroOffset = true
                }
                guard hasHiddenLeadingEntries else { return }
                if topState.fitsInViewport || (tracker.hasObservedNonZeroOffset && topState.isNearTop) {
                    prependEarlierEntriesIfNeeded(totalEntryCount: allEntries.count)
                }
            }
            .onChange(of: allEntries.count) { oldCount, newCount in
                let nextLimit = nextVisibleEntryLimitAfterCountChange(
                    currentLimit: visibleEntryLimit,
                    oldTotalCount: oldCount,
                    newTotalCount: newCount
                )
                if nextLimit != visibleEntryLimit {
                    visibleEntryLimit = nextLimit
                }
            }
            .onChange(of: visibleTail) { _, newTail in
                guard let newTail else { return }
                if tracker.lastShowThoughts != showThoughts {
                    tracker.lastShowThoughts = showThoughts
                    return
                }
                let result = tracker.state.receivingTimelineUpdate(isUserMessage: newTail.isUserMessage)
                updateScrollState(result.state)
                if result.shouldScrollToBottom && (newTail.isUserMessage || !tracker.isUserScrolling) {
                    scheduleFollowScrollToBottom(
                        using: proxy,
                        animationDuration: newTail.isUserMessage ? 0.2 : 0.15,
                        force: newTail.isUserMessage
                    )
                }
            }
            .onChange(of: showThoughts) { _, newValue in
                tracker.lastShowThoughts = newValue
            }
            .onChange(of: session.isActivelyRunning) { _, isActivelyRunning in
                if isActivelyRunning && tracker.state.isPinnedToBottom && !tracker.isUserScrolling {
                    scheduleFollowScrollToBottom(using: proxy, animationDuration: 0.15)
                }
            }
            .onDisappear {
                tracker.cancelPendingFollowScroll()
                tracker.prependAnchor.detach()
            }
            .overlay(alignment: .bottom) {
                if hasUnreadMessages {
                    newMessagesPillButton {
                        tracker.cancelPendingFollowScroll()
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
        thoughtTranslationStrategy: .highFidelity,
        initialScrollState: TimelineScrollState(isPinnedToBottom: false, hasUnreadMessages: true)
    )
    .frame(width: 640, height: 480)
}

#Preview("Waiting for Background Tasks") {
    let now = Date()
    let session = SessionState(
        sessionId: "preview-waiting-bg",
        cwd: "/Users/example/project",
        title: "Preview Waiting Background Tasks",
        timeline: [
            .userMessage(id: "u-1", text: "閉じていいかな？", timestamp: now.addingTimeInterval(-15)),
            .agentMessage(id: "a-1", text: "はい、閉じて大丈夫です！バックグラウンドのダウンロードはまだ進行中ですが、そのまま閉じて問題ありません。", timestamp: now.addingTimeInterval(-8)),
        ],
        isRunning: true,
        isWaitingForBackgroundTasks: true
    )
    TimelineScrollView(
        session: session,
        thoughtTranslationStrategy: .highFidelity
    )
    .frame(width: 560, height: 220)
}
