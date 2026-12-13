import AppKit
import Foundation
import SwiftUI

struct SidebarView: View {
    nonisolated private enum SidebarSelection: Hashable {
        case utility(SidebarUtilityPage)
        case session(String)
    }

    @Bindable var store: HypergravityStore
    @Binding var selectedUtilityPage: SidebarUtilityPage?
    @Binding var isComposerFocused: Bool

    /// 2 件以上を選んでいるときだけ保持する。1 件以下の選択は selectedUtilityPage と store の activeSession から導出する
    @State private var multiSelection: Set<SidebarSelection> = []
    @State private var sessionsPendingDeletion: [ACPSessionSummary] = []
    @State private var isArchivedExpanded = false
    @State private var collapsedProjectGroupIds: Set<String> = []

    private var sidebarSelection: Binding<Set<SidebarSelection>> {
        Binding(
            get: {
                if multiSelection.count > 1 {
                    return multiSelection
                }
                if let selectedUtilityPage {
                    return [.utility(selectedUtilityPage)]
                }
                if let sessionId = store.activeSession?.sessionId {
                    return [.session(sessionId)]
                }
                return []
            },
            set: { selection in
                guard selection.count == 1, let single = selection.first else {
                    // 複数選択中は表示中のセッションを切り替えない
                    multiSelection = selection
                    return
                }
                multiSelection = []
                switch single {
                case .utility(let page):
                    selectedUtilityPage = page
                case .session(let selectedId):
                    selectedUtilityPage = nil
                    guard let summary = store.sessions.first(where: { $0.sessionId == selectedId }) else {
                        return
                    }
                    if store.activeSessionId != selectedId {
                        Task { await store.selectSession(summary) }
                    }
                }
            }
        )
    }

    private func sessions(in selection: Set<SidebarSelection>) -> [ACPSessionSummary] {
        store.sessions.filter { selection.contains(.session($0.sessionId)) }
    }

    private func archiveSessions(_ summaries: [ACPSessionSummary]) {
        multiSelection = []
        Task {
            for summary in summaries {
                await store.archiveSession(summary)
            }
        }
    }

    private func unarchiveSessions(_ summaries: [ACPSessionSummary]) {
        multiSelection = []
        for summary in summaries {
            store.unarchiveSession(summary)
        }
    }

    private func deleteSessions(_ summaries: [ACPSessionSummary]) {
        multiSelection = []
        Task {
            for summary in summaries {
                await store.deleteSession(summary)
            }
        }
    }

    private func projectGroupExpansionBinding(for groupId: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedProjectGroupIds.contains(groupId) },
            set: { isExpanded in
                if isExpanded {
                    collapsedProjectGroupIds.remove(groupId)
                } else {
                    collapsedProjectGroupIds.insert(groupId)
                }
            }
        )
    }

    private func navigateSessions(_ direction: SessionNavigationDirection) {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
           textView.hasMarkedText() {
            return
        }
        let visibleSessions = visibleSidebarSessions(
            groupedActiveSessions: store.groupedActiveSessions,
            collapsedProjectGroupIds: collapsedProjectGroupIds,
            archivedSessions: isArchivedExpanded ? store.archivedSessions : [],
            isArchivedExpanded: isArchivedExpanded
        )
        let currentSessionId = selectedUtilityPage == nil ? store.activeSessionId : nil
        guard let target = adjacentSession(
            in: visibleSessions,
            currentSessionId: currentSessionId,
            direction: direction
        ) else {
            return
        }
        selectedUtilityPage = nil
        if store.activeSessionId != target.sessionId {
            Task { await store.selectSession(target) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    let inheritActiveSessionWorkspace = selectedUtilityPage == nil
                    selectedUtilityPage = nil
                    multiSelection = []
                    store.startNewSessionDraft(
                        inheritActiveSessionWorkspace: inheritActiveSessionWorkspace
                    )
                    isComposerFocused = true
                } label: {
                    Label("New Session", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!store.isConnected)
            }
            .padding(12)

            Divider()

            ScrollViewReader { scrollProxy in
                List(selection: sidebarSelection) {
                    Label("MCP Servers", systemImage: "powerplug")
                        .font(.title3)
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.mcpServers))

                    Label("Plugins", systemImage: "puzzlepiece.extension")
                        .font(.title3)
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.plugins))

                    Label("Storage", systemImage: "internaldrive")
                        .font(.title3)
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.storage))

                    sessionsSectionHeader

                    ForEach(store.groupedActiveSessions) { group in
                        Section(isExpanded: projectGroupExpansionBinding(for: group.id)) {
                            ForEach(group.sessions) { session in
                                sessionRow(session, showWorkspaceName: false)
                            }
                        } header: {
                            Label {
                                if group.displayName.isEmpty {
                                    Text("Other")
                                } else {
                                    Text(group.displayName)
                                }
                            } icon: {
                                Image(systemName: "folder")
                                    .foregroundStyle(.primary)
                            }
                            .font(.title3)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .help(group.workspacePath.map(abbreviateHomePath) ?? "")
                        }
                    }

                    if !store.archivedSessions.isEmpty {
                        Section {
                            Button {
                                isArchivedExpanded.toggle()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isArchivedExpanded ? "chevron.down" : "chevron.right")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Label("Archived", systemImage: "archivebox")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(store.archivedSessions.count)")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isArchivedExpanded {
                                ForEach(store.archivedSessions) { session in
                                    sessionRow(session)
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                // セッションの作成・再接続など store 側で表示中のセッションが変わったら複数選択を解き、選択行へスクロールする
                .onChange(of: store.activeSessionId) { _, newSessionId in
                    if !multiSelection.isEmpty {
                        multiSelection = []
                    }
                    if selectedUtilityPage == nil, let newSessionId {
                        scrollProxy.scrollTo(newSessionId)
                    }
                }
                .contextMenu(forSelectionType: SidebarSelection.self) { selection in
                    let targets = sessions(in: selection)
                    if !targets.isEmpty {
                        let unarchivedTargets = targets.filter { !store.archivedSessionIds.contains($0.sessionId) }
                        if !unarchivedTargets.isEmpty {
                            Button {
                                archiveSessions(unarchivedTargets)
                            } label: {
                                if unarchivedTargets.count == 1 {
                                    Label("Archive Conversation", systemImage: "archivebox")
                                } else {
                                    Label("Archive \(unarchivedTargets.count) Conversations", systemImage: "archivebox")
                                }
                            }
                            .keyboardShortcut("a", modifiers: [])
                        } else {
                            Button {
                                unarchiveSessions(targets)
                            } label: {
                                if targets.count == 1 {
                                    Label("Unarchive Conversation", systemImage: "tray.and.arrow.up")
                                } else {
                                    Label("Unarchive \(targets.count) Conversations", systemImage: "tray.and.arrow.up")
                                }
                            }
                            .keyboardShortcut("a", modifiers: [])
                        }

                        Divider()

                        Button(role: .destructive) {
                            sessionsPendingDeletion = targets
                        } label: {
                            if targets.count == 1 {
                                Label("Delete Conversation", systemImage: "trash")
                            } else {
                                Label("Delete \(targets.count) Conversations", systemImage: "trash")
                            }
                        }
                        .keyboardShortcut("d", modifiers: [])
                    }
                }
                .onDeleteCommand {
                    sessionsPendingDeletion = sessions(in: sidebarSelection.wrappedValue)
                }
                .confirmationDialog(
                    sessionsPendingDeletion.count == 1
                        ? Text("Delete this conversation?")
                        : Text("Delete \(sessionsPendingDeletion.count) conversations?"),
                    isPresented: Binding(
                        get: { !sessionsPendingDeletion.isEmpty },
                        set: { if !$0 { sessionsPendingDeletion = [] } }
                    ),
                    presenting: sessionsPendingDeletion
                ) { targets in
                    Button("Delete", role: .destructive) {
                        deleteSessions(targets)
                    }
                } message: { _ in
                    Text("This can't be undone.")
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                connectionFooter
                if store.skipPermissionPrompts {
                    skipPermissionsBadge
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .focusedSceneValue(
            \.navigateSessions,
            store.isConnected && !store.sessions.isEmpty
                ? SessionNavigationAction(owner: store, handler: navigateSessions)
                : nil
        )
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    Task {
                        await store.refreshSessions()
                        await store.refreshPullRequests()
                        await store.refreshQuotaUsage()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh Conversations")
                .disabled(!store.isConnected)
            }
        }
    }

    private var sessionsSectionHeader: some View {
        HStack(spacing: 6) {
            Text("Sessions")
                .font(.body)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu {
                Button {
                    archiveSessions(store.mergedActiveSessions)
                } label: {
                    Label("Archive All Merged Sessions", systemImage: "archivebox")
                }
                .disabled(!store.hasMergedActiveSessions)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Session Actions")
            .accessibilityLabel(Text("Session Actions"))
        }
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func sessionRow(_ session: ACPSessionSummary, showWorkspaceName: Bool = true) -> some View {
        let loadedState = store.loadedSessions[session.sessionId]
        let pullRequest = store.pullRequest(forCwd: session.cwd)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle)
                    .font(.title3)
                    .lineLimit(1)
                if showWorkspaceName && !session.cwd.isEmpty {
                    Text(store.workspaceDisplayName(for: session.cwd))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let pullRequest {
                    SidebarPullRequestRow(pullRequest: pullRequest)
                }
            }
            Spacer(minLength: 4)
            if let loadedState {
                if !loadedState.pendingPermissions.isEmpty {
                    Image(systemName: "hand.raised.fill")
                        .font(.body)
                        .foregroundStyle(.orange)
                        .help("Permission required")
                } else if !loadedState.pendingElicitations.isEmpty {
                    Image(systemName: "questionmark.bubble.fill")
                        .font(.body)
                        .foregroundStyle(.blue)
                        .help("Input required")
                } else if loadedState.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .help("Running")
                }
            }
        }
        .padding(.leading, 12)
        .padding(.vertical, 2)
        .tag(SidebarSelection.session(session.sessionId))
    }

    private var skipPermissionsBadge: some View {
        SettingsLink {
            Label("Permissions Skipped", systemImage: "exclamationmark.triangle.fill")
                .font(.body)
                .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .help("Open Settings to change permission prompt behavior")
    }

    private var connectionFooter: some View {
        HStack(spacing: 6) {
            switch store.connectionState {
            case .connecting:
                ProgressView()
                    .controlSize(.small)
                Text("Connecting to agy...")
                    .font(.body)
                    .foregroundStyle(.secondary)
            case .ready(_, let version, _, _):
                Circle()
                    .fill(.green)
                    .frame(width: 7, height: 7)
                if version.isEmpty {
                    Text("agy connected")
                        .font(.body)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "agy \(version)")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            case .failed:
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                Text("Disconnected")
                    .font(.body)
                    .foregroundStyle(.red)
                Spacer()
                Button("Retry") {
                    Task { await store.connect() }
                }
                .buttonStyle(.link)
                .font(.body)
            }
            Spacer(minLength: 0)
            if let quotaUsage = store.quotaUsage {
                QuotaIndicatorView(usage: quotaUsage) {
                    Task { await store.refreshQuotaUsage() }
                }
            }
        }
    }
}

private struct SidebarPullRequestRow: View {
    let pullRequest: GitHubPullRequest

    var body: some View {
        HStack(spacing: 6) {
            PullRequestStatusBadge(status: pullRequest.status)
            Text("#\(pullRequest.number)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 2)
        .help("#\(pullRequest.number) \(pullRequest.title)")
    }
}

#Preview("Sidebar - Pull Request Statuses") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())

    let cwdOpen = "/Users/noughts/.hypergravity/worktrees/hypergravity/swift-falcon-517e"
    let cwdQueue = "/Users/noughts/.hypergravity/worktrees/hypergravity/gold-pebble-236d"
    let cwdDraft = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"
    let cwdMerged = "/Users/noughts/.hypergravity/worktrees/hypergravity/calm-harbor-91c2"
    let cwdClosed = "/Users/noughts/.hypergravity/worktrees/hypergravity/quiet-ridge-44a1"
    let cwdNoPR = "/Users/noughts/Developer/hypergravity"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.26",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(sessionId: "s-open", cwd: cwdOpen, title: "Show PR status in sidebar", updatedAt: now),
        ACPSessionSummary(sessionId: "s-queue", cwd: cwdQueue, title: "Queue PR for merge", updatedAt: now),
        ACPSessionSummary(sessionId: "s-draft", cwd: cwdDraft, title: "WIP: Refactor session rail", updatedAt: now),
        ACPSessionSummary(sessionId: "s-merged", cwd: cwdMerged, title: "Enlarge session rail fonts", updatedAt: now),
        ACPSessionSummary(sessionId: "s-closed", cwd: cwdClosed, title: "Closed experiment", updatedAt: now),
        ACPSessionSummary(sessionId: "s-nopr", cwd: cwdNoPR, title: "Local investigation", updatedAt: now)
    ]
    store.pullRequestsByCwd = [
        cwdOpen: GitHubPullRequest(
            number: 61,
            title: "Show PR status in sidebar",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/61")!,
            status: .open,
            headRefName: "hypergravity/swift-falcon-517e"
        ),
        cwdQueue: GitHubPullRequest(
            number: 60,
            title: "Queue PR for merge",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/60")!,
            status: .inMergeQueue(position: 2),
            headRefName: "hypergravity/gold-pebble-236d"
        ),
        cwdDraft: GitHubPullRequest(
            number: 59,
            title: "WIP: Refactor session rail",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/59")!,
            status: .draft,
            headRefName: "hypergravity/brisk-summit-ab5f"
        ),
        cwdMerged: GitHubPullRequest(
            number: 58,
            title: "Enlarge session rail fonts",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/58")!,
            status: .merged,
            headRefName: "hypergravity/calm-harbor-91c2"
        ),
        cwdClosed: GitHubPullRequest(
            number: 57,
            title: "Closed experiment",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/57")!,
            status: .closed,
            headRefName: "hypergravity/quiet-ridge-44a1"
        )
    ]
    store.loadedSessions["s-open"] = SessionState(
        sessionId: "s-open",
        cwd: cwdOpen,
        title: "Show PR status in sidebar",
        updatedAt: now,
        gitBranch: "hypergravity/swift-falcon-517e",
        isWorktree: true
    )
    store.activeSessionId = "s-open"

    return ContentView(store: store)
        .frame(width: 980, height: 640)
}

#Preview("Grouped Sessions") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())
    let hypergravityCwd = "/Users/noughts/Developer/hypergravity"
    let wanderlandCwd = "/Users/noughts/Developer/wanderland"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(sessionId: "s-hg-1", cwd: hypergravityCwd, title: "AutoFix Capability in agy", updatedAt: now),
        ACPSessionSummary(sessionId: "s-wl-1", cwd: wanderlandCwd, title: "マイページのフォロー新着削除", updatedAt: now),
        ACPSessionSummary(sessionId: "s-hg-2", cwd: hypergravityCwd, title: "Group sessions by project", updatedAt: now),
        ACPSessionSummary(sessionId: "s-wl-2", cwd: wanderlandCwd, title: "Improve map marker placement", updatedAt: now)
    ]
    store.pullRequestsByCwd = [
        wanderlandCwd: GitHubPullRequest(
            number: 6201,
            title: "マイページのフォロー新着削除",
            url: URL(string: "https://github.com/smartnews/wanderland/pull/6201")!,
            status: .draft,
            headRefName: "fix/mypage-follow"
        )
    ]
    store.loadedSessions["s-hg-1"] = SessionState(
        sessionId: "s-hg-1",
        cwd: hypergravityCwd,
        title: "AutoFix Capability in agy",
        updatedAt: now,
        isRunning: true
    )
    store.activeSessionId = "s-hg-1"

    return ContentView(store: store)
        .frame(width: 980, height: 640)
}

#Preview("Archived Sessions") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())
    let cwd = "/Users/noughts/Developer/hypergravity"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(sessionId: "s-active-1", cwd: cwd, title: "Add session archiving", updatedAt: now),
        ACPSessionSummary(sessionId: "s-active-2", cwd: cwd, title: "Fix sidebar layout", updatedAt: now),
        ACPSessionSummary(sessionId: "s-archived-1", cwd: cwd, title: "Old investigation", updatedAt: now),
        ACPSessionSummary(sessionId: "s-archived-2", cwd: cwd, title: "Completed refactor", updatedAt: now)
    ]
    store.archivedSessionIds = ["s-archived-1", "s-archived-2"]
    store.loadedSessions["s-active-1"] = SessionState(
        sessionId: "s-active-1",
        cwd: cwd,
        title: "Add session archiving",
        updatedAt: now
    )
    store.activeSessionId = "s-active-1"

    return ContentView(store: store)
        .frame(width: 980, height: 640)
}
