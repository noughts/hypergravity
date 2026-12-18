import AppKit
import SwiftUI

nonisolated enum SidebarSelection: Hashable, Sendable {
    case utility(SidebarUtilityPage)
    case session(String)
}

nonisolated enum SidebarSessionIndicator: Equatable, Sendable {
    case permissionRequired
    case inputRequired
    case running
    case checksInProgress
    case waitingForBackgroundTasks
}

nonisolated func sidebarSessionIndicator(
    loadedState: SessionState?,
    pullRequest: GitHubPullRequest?
) -> SidebarSessionIndicator? {
    if let loadedState {
        if !loadedState.pendingPermissions.isEmpty {
            return .permissionRequired
        }
        if !loadedState.pendingElicitations.isEmpty {
            return .inputRequired
        }
        if loadedState.isActivelyRunning {
            return .running
        }
    }
    if pullRequest?.hasPendingChecks == true {
        return .checksInProgress
    }
    if loadedState?.isWaitingForBackgroundTasks == true {
        return .waitingForBackgroundTasks
    }
    return nil
}

nonisolated enum SessionFilter: Hashable {
    case all, needsYou, running
}

nonisolated func sessionFilter(for state: SessionState?) -> SessionFilter? {
    switch sidebarSessionIndicator(loadedState: state, pullRequest: nil) {
    case .permissionRequired, .inputRequired: .needsYou
    case .running: .running
    default: nil
    }
}

nonisolated struct SidebarMatches {
    let groups: [SessionProjectGroup]
    let waiting: [ACPSessionSummary]
    let runningCount: Int

    init(groups: [SessionProjectGroup], query: String, filter: SessionFilter, loaded: [String: SessionState]) {
        var waiting: [ACPSessionSummary] = []
        var runningCount = 0
        self.groups = groups.compactMap { group in
            let matchesProject = query.isEmpty || group.displayName.localizedStandardContains(query)
            var matches: [ACPSessionSummary] = []
            for session in group.sessions {
                guard matchesProject || session.displayTitle.localizedStandardContains(query)
                    || session.cwd.localizedStandardContains(query) else { continue }
                let status = sessionFilter(for: loaded[session.sessionId])
                if status == .needsYou { waiting.append(session) }
                if status == .running { runningCount += 1 }
                if filter == .all || status == filter { matches.append(session) }
            }
            guard !matches.isEmpty else { return nil }
            return SessionProjectGroup(id: group.id, displayName: group.displayName,
                                       workspacePath: group.workspacePath, sessions: matches)
        }
        self.waiting = waiting
        self.runningCount = runningCount
    }

    func nextWaiting(after id: String?) -> ACPSessionSummary? {
        adjacentSession(in: waiting, currentSessionId: id, direction: .next) ?? waiting.first
    }
}

struct SidebarView: View {
    @Bindable var store: HypergravityStore
    @Binding var selectedUtilityPage: SidebarUtilityPage?
    @Binding var multiSelection: Set<SidebarSelection>
    @Binding var isComposerFocused: Bool

    @State private var sessionsPendingDeletion: [ACPSessionSummary]?
    @State private var isArchivedExpanded = false
    @State private var collapsedProjectGroupIds: Set<String> = []
    @State private var search = ""
    @State private var filter = SessionFilter.all

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filtering: Bool { !query.isEmpty || filter != .all }

    private var matches: SidebarMatches {
        SidebarMatches(groups: store.groupedActiveSessions, query: query, filter: filter, loaded: store.loadedSessions)
    }

    private var archives: [ACPSessionSummary] {
        guard filter == .all else { return [] }
        return store.archivedSessions.filter {
            query.isEmpty || $0.displayTitle.localizedStandardContains(query) || $0.cwd.localizedStandardContains(query)
        }
    }

    private func sessionControls(_ matches: SidebarMatches) -> some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search sessions", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            HStack(spacing: 4) {
                Picker("Session filter", selection: $filter) {
                    Text("All").tag(SessionFilter.all)
                    Text("Needs you \(matches.waiting.count)").tag(SessionFilter.needsYou)
                    Text("Running sessions \(matches.runningCount)").tag(SessionFilter.running)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                Button {
                    let current = selectedUtilityPage == nil ? store.activeSessionId : nil
                    if let target = matches.nextWaiting(after: current) {
                        if filter == .running { filter = .needsYou }
                        if !filtering, let group = matches.groups.first(where: { $0.sessions.contains(target) }) {
                            collapsedProjectGroupIds.remove(group.id)
                        }
                        sidebarSelection.wrappedValue = [.session(target.sessionId)]
                    }
                } label: { Image(systemName: "arrow.right.circle") }
                .buttonStyle(.plain)
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .help("Next session needing attention")
                .accessibilityLabel("Next session needing attention")
                .disabled(matches.waiting.isEmpty)
            }
        }
        .onChange(of: search) { multiSelection = [] }
        .onChange(of: filter) { multiSelection = [] }
    }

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

    private var visibleSessions: [ACPSessionSummary] {
        visibleSidebarSessions(
            groupedActiveSessions: matches.groups,
            collapsedProjectGroupIds: filtering ? [] : collapsedProjectGroupIds,
            archivedSessions: archives,
            isArchivedExpanded: isArchivedExpanded || !query.isEmpty
        )
    }

    private func sessions(in selection: Set<SidebarSelection>) -> [ACPSessionSummary] {
        visibleSessions.filter { selection.contains(.session($0.sessionId)) }
    }

    private func forkSession(_ summary: ACPSessionSummary) {
        selectedUtilityPage = nil
        multiSelection = []
        Task {
            await store.forkSession(summary)
        }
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
        let currentSessionId = selectedUtilityPage == nil ? store.activeSessionId : nil
        guard let target = adjacentSession(
            in: visibleSessions,
            currentSessionId: currentSessionId,
            direction: direction
        ) else {
            return
        }
        selectedUtilityPage = nil
        multiSelection = []
        if store.activeSessionId != target.sessionId {
            Task { await store.selectSession(target) }
        }
    }

    var body: some View {
        let matches = self.matches
        let archives = self.archives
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
                sessionControls(matches)
            }
            .padding(12)

            Divider()

            ScrollViewReader { scrollProxy in
                List(selection: sidebarSelection) {
                    sidebarLabel("MCP Servers", systemImage: "powerplug")
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.mcpServers))

                    sidebarLabel("Plugins", systemImage: "puzzlepiece.extension")
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.plugins))

                    sidebarLabel("Storage", systemImage: "internaldrive")
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.utility(.storage))

                    sessionsSectionHeader

                    if filtering && matches.groups.isEmpty && archives.isEmpty {
                        Text("No matching sessions").foregroundStyle(.secondary)
                    }
                    ForEach(matches.groups) { group in
                        Section(isExpanded: filtering ? .constant(true) : projectGroupExpansionBinding(for: group.id)) {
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
                                    .imageScale(.medium)
                                    .foregroundStyle(.primary)
                            }
                            .font(.title3)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .help(group.workspacePath.map(abbreviateHomePath) ?? "")
                        }
                    }

                    if !archives.isEmpty {
                        Section {
                            Button {
                                isArchivedExpanded.toggle()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isArchivedExpanded || !query.isEmpty ? "chevron.down" : "chevron.right")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    sidebarLabel("Archived", systemImage: "archivebox")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(archives.count)")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!query.isEmpty)

                            if isArchivedExpanded || !query.isEmpty {
                                ForEach(archives) { session in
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
                        if store.supportsForkSession, targets.count == 1, let target = targets.first {
                            Button {
                                forkSession(target)
                            } label: {
                                Label("Fork Conversation", systemImage: "arrow.triangle.branch")
                            }
                            .disabled(store.isCreatingSession)
                        }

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
                    let targets = sessions(in: sidebarSelection.wrappedValue)
                    guard !targets.isEmpty else { return }
                    sessionsPendingDeletion = targets
                }
                .confirmationDialog(
                    (sessionsPendingDeletion?.count ?? 0) == 1
                        ? Text("Delete this conversation?")
                        : Text("Delete \(sessionsPendingDeletion?.count ?? 0) conversations?"),
                    item: $sessionsPendingDeletion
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
                    Label("Refresh Conversations", systemImage: "arrow.clockwise")
                }
                .help("Refresh Conversations")
                .disabled(!store.isConnected)
            }
        }
    }

    private func sidebarLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .imageScale(.medium)
        }
        .font(.title3)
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
            switch sidebarSessionIndicator(loadedState: loadedState, pullRequest: pullRequest) {
            case .permissionRequired:
                Image(systemName: "hand.raised.fill")
                    .font(.body)
                    .foregroundStyle(.orange)
                    .help("Permission required")
            case .inputRequired:
                Image(systemName: "questionmark.bubble.fill")
                    .font(.body)
                    .foregroundStyle(.blue)
                    .help("Input required")
            case .running:
                ProgressView()
                    .controlSize(.mini)
                    .help("Running")
            case .checksInProgress:
                Image(systemName: "circle.dotted")
                    .font(.body)
                    .foregroundStyle(.orange)
                    .help("Checks in progress")
            case .waitingForBackgroundTasks:
                Image(systemName: "clock")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .help("Waiting for background tasks…")
            case nil:
                EmptyView()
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
            if pullRequest.hasMergeConflict {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("Merge conflicts"))
                    .help(Text("This pull request has merge conflicts"))
            }
        }
        .padding(.top, 2)
        .help("#\(pullRequest.number) \(pullRequest.title)")
    }
}
