import AppKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum SidebarUtilityPage: Hashable, Sendable {
    case mcpServers
    case plugins
    case storage
}

struct ContentView: View {
    nonisolated private enum SidebarSelection: Hashable {
        case utility(SidebarUtilityPage)
        case session(String)
    }

    nonisolated private enum SessionInspectorTab: Hashable {
        case info
        case terminal
    }

    @Bindable var store: HypergravityStore
    @FocusState private var isComposerFocused: Bool
    @State private var selectedUtilityPage: SidebarUtilityPage?
    /// 2 件以上を選んでいるときだけ保持する。1 件以下の選択は selectedUtilityPage と store の activeSession から導出する
    @State private var multiSelection: Set<SidebarSelection> = []
    @State private var sessionsPendingDeletion: [ACPSessionSummary] = []
    @State private var isArchivedExpanded = false
    @State private var collapsedProjectGroupIds: Set<String> = []
    @State private var prRefreshTrigger = 0
    @State private var thoughtTranslation = ThoughtTranslationCoordinator()
    @State private var inspectorTab: SessionInspectorTab = .info
    @State private var terminalManager = SessionTerminalManager()

    private var shouldPollPullRequests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] == nil && env["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
    }

    private var pullRequestPollKey: String {
        let cwds = Set(store.pullRequestQueryTargets.map(\.cwd))
        return "\(cwds.sorted().joined(separator: "\n"))|\(prRefreshTrigger)"
    }

    private var activeSessionPullRequestRefreshKey: String {
        guard let session = store.unarchivedActiveSession, !store.isLoadingSession else {
            return ""
        }
        let completedToolCallCount = session.timeline.count { item in
            if case .toolCall(let call, _) = item {
                return call.status == .completed
            }
            return false
        }
        return "\(session.sessionId)|\(session.cwd)|\(session.gitBranch ?? "")|\(completedToolCallCount)"
    }

    private var canShowSessionRail: Bool {
        store.activeSession != nil && selectedUtilityPage == nil
    }

    private var isShowingSessionRail: Bool {
        canShowSessionRail && store.showSessionRail
    }

    private var sessionRailPresented: Binding<Bool> {
        Binding(
            get: { isShowingSessionRail },
            set: { newValue in
                if canShowSessionRail {
                    store.showSessionRail = newValue
                }
            }
        )
    }

    private var activeSessionSummary: ACPSessionSummary? {
        guard selectedUtilityPage == nil, let session = store.activeSession else { return nil }
        return store.sessions.first { $0.sessionId == session.sessionId }
            ?? ACPSessionSummary(
                sessionId: session.sessionId,
                cwd: session.cwd,
                title: session.title,
                updatedAt: session.updatedAt
            )
    }

    private var isActiveSessionArchived: Bool {
        guard let sessionId = activeSessionSummary?.sessionId else { return false }
        return store.archivedSessionIds.contains(sessionId)
    }

    private var windowTitle: String {
        windowNavigationTitle(
            selectedUtilityPage: selectedUtilityPage,
            isConnected: store.isConnected,
            activeSessionTitle: store.activeSession?.title
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(windowTitle)
                .toolbar {
                    if store.isLoadingSession {
                        ToolbarItem(placement: .automatic) {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    if let summary = activeSessionSummary {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                if isActiveSessionArchived {
                                    unarchiveSessions([summary])
                                } else {
                                    archiveSessions([summary])
                                }
                            } label: {
                                Image(systemName: isActiveSessionArchived ? "tray.and.arrow.up" : "archivebox")
                            }
                            .help(isActiveSessionArchived ? LocalizedStringKey("Unarchive Conversation") : LocalizedStringKey("Archive Conversation"))
                            .accessibilityLabel(isActiveSessionArchived ? Text("Unarchive Conversation") : Text("Archive Conversation"))
                        }
                    }
                }
        }
        .inspector(isPresented: sessionRailPresented) {
            Group {
                if let session = store.activeSession {
                    VStack(spacing: 0) {
                        Picker("", selection: $inspectorTab) {
                            Text("Info").tag(SessionInspectorTab.info)
                            Text("Terminal").tag(SessionInspectorTab.terminal)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                        Divider()

                        switch inspectorTab {
                        case .info:
                            SessionRailView(
                                session: session,
                                repositoryName: store.repositoryName(for: session.cwd),
                                skipPermissionPrompts: store.skipPermissionPrompts,
                                pullRequest: store.pullRequest(forCwd: session.cwd),
                                onRefreshPullRequest: {
                                    Task {
                                        await store.refreshPullRequest(
                                            forCwd: session.cwd,
                                            fallbackBranch: session.gitBranch
                                        )
                                    }
                                }
                            ) { configId, value in
                                store.setConfigOption(configId: configId, value: value)
                            }
                        case .terminal:
                            SessionTerminalView(
                                instance: terminalManager.instance(
                                    for: session.sessionId,
                                    cwd: session.cwd
                                )
                            )
                        }
                    }
                }
            }
            .inspectorColumnWidth(min: 240, ideal: 320, max: 720)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.showSessionRail.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help(store.showSessionRail ? LocalizedStringKey("Hide Session Rail") : LocalizedStringKey("Show Session Rail"))
                    .accessibilityLabel(store.showSessionRail ? Text("Hide Session Rail") : Text("Show Session Rail"))
                    .disabled(!canShowSessionRail)
                }
            }
        }
        .transaction(value: isShowingSessionRail) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .task {
            // Xcode のユニットテストホストや Preview 実行時は agy を起動しない
            if shouldPollPullRequests {
                await store.connect()
            }
            isComposerFocused = true
        }
        .task(id: pullRequestPollKey) {
            guard shouldPollPullRequests, !store.pullRequestQueryTargets.isEmpty else { return }
            while !Task.isCancelled {
                await store.refreshPullRequests()
                guard !Task.isCancelled else { return }
                let interval = pullRequestPollIntervalSeconds(for: store.pullRequestsByCwd)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        .task(id: activeSessionPullRequestRefreshKey) {
            guard shouldPollPullRequests,
                  !activeSessionPullRequestRefreshKey.isEmpty,
                  let session = store.activeSession else {
                return
            }
            await store.refreshPullRequest(forCwd: session.cwd, fallbackBranch: session.gitBranch)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard shouldPollPullRequests else { return }
            prRefreshTrigger += 1
            Task { await store.refreshQuotaUsage() }
        }
        .environment(\.thoughtTranslationCoordinator, thoughtTranslation)
        .environment(\.sessionTerminalManager, terminalManager)
        .background(ThoughtTranslationHostView(coordinator: thoughtTranslation))
        .onAppear {
            terminalManager.onRunRequest = { command in
                guard let session = store.activeSession else { return }
                store.showSessionRail = true
                inspectorTab = .terminal
                terminalManager.run(command: command, sessionId: session.sessionId, cwd: session.cwd)
            }
        }
        .onDisappear {
            terminalManager.onRunRequest = nil
            terminalManager.terminateAll()
        }
    }

    // MARK: - Sidebar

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
        .padding(.vertical, 2)
        .tag(SidebarSelection.session(session.sessionId))
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    selectedUtilityPage = nil
                    multiSelection = []
                    store.startNewSessionDraft()
                    isComposerFocused = true
                } label: {
                    Label("New Session", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!isReady)
            }
            .padding(12)

            Divider()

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

                ForEach(store.groupedActiveSessions) { group in
                    Section(isExpanded: projectGroupExpansionBinding(for: group.id)) {
                        ForEach(group.sessions) { session in
                            sessionRow(session, showWorkspaceName: false)
                        }
                    } header: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                            if group.displayName.isEmpty {
                                Text("Other")
                            } else {
                                Text(group.displayName)
                            }
                        }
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
            // セッションの作成・再接続など store 側で表示中のセッションが変わったら複数選択を解く
            .onChange(of: store.activeSessionId) {
                if !multiSelection.isEmpty {
                    multiSelection = []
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
                .disabled(!isReady)
            }
        }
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
                    guard shouldPollPullRequests else { return }
                    Task { await store.refreshQuotaUsage() }
                }
            }
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            if let selectedUtilityPage {
                switch selectedUtilityPage {
                case .mcpServers:
                    MCPServersView()
                case .plugins:
                    PluginsView()
                case .storage:
                    ConversationStorageView { deletedIds in
                        await store.syncAfterConversationStorageChange(deletedIds: deletedIds)
                    }
                }
            } else if case .failed(let message) = store.connectionState {
                connectionErrorView(message: message)
            } else if case .connecting = store.connectionState {
                ProgressView("Starting Antigravity CLI...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = store.activeSession {
                TimelineScrollView(
                    session: session,
                    groupToolCalls: store.groupToolCalls,
                    thoughtTranslationStrategy: store.thoughtTranslationStrategy
                )
                .id(session.sessionId)
                if !session.pendingPermissions.isEmpty || !session.pendingElicitations.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(session.pendingPermissions) { request in
                            PermissionRequestCardView(request: request) { optionId in
                                store.respondToPermission(request, optionId: optionId)
                            }
                        }
                        ForEach(session.pendingElicitations) { request in
                            ElicitationCardView(request: request) { response in
                                store.respondToElicitation(request, response: response)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                if let steps = pinnedChecklist(in: session.timeline, isRunning: session.isRunning) {
                    ChecklistView(steps: steps, initiallyExpanded: true)
                        .timelineCard()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                ComposerAreaView(
                    store: store,
                    workspacePath: session.cwd.isEmpty ? store.selectedWorkspacePath : session.cwd,
                    isRunning: session.isRunning,
                    errorMessage: store.activeErrorMessage,
                    replySuggestionSource: replySuggestionSource(
                        in: session.timeline,
                        isRunning: session.isRunning
                    ),
                    isFocused: $isComposerFocused
                )
                .zIndex(10)
            } else {
                newSessionView
            }
        }
    }

    private var newSessionView: some View {
        VStack(spacing: 0) {
            if store.isCreatingSession {
                ProgressView("Starting session...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Spacer()

                    VStack(alignment: .leading, spacing: 0) {
                        VerticalFittingScrollView {
                            workspaceListContent
                        }

                        Divider()
                            .padding(.vertical, 6)

                        Button {
                            store.chooseWorkspaceFolder()
                            isComposerFocused = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                Text("Choose Folder...")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(6)
                    .frame(maxWidth: 340)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )

                    NewSessionOptionsCard(
                        useWorktree: $store.useWorktreeForNewSession,
                        canCreateWorktree: store.canCreateWorktreeForSelectedWorkspace,
                        selectedWorktreeBaseRef: $store.selectedWorktreeBaseRef,
                        worktreeBaseBranches: store.selectedWorkspaceBranches,
                        configOptions: visibleConfigOptions(
                            store.draftConfigOptions,
                            skipPermissionPrompts: store.skipPermissionPrompts
                        )
                    ) { configId, value in
                        store.setConfigOption(configId: configId, value: value)
                    }
                    .frame(maxWidth: 340)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            ComposerAreaView(
                store: store,
                workspacePath: store.selectedWorkspacePath,
                isRunning: false,
                errorMessage: store.activeErrorMessage,
                replySuggestionSource: nil,
                isFocused: $isComposerFocused
            )
            .zIndex(10)
        }
        .task(id: store.isConnected) {
            if store.isConnected {
                await store.loadModelConfigOptionsIfNeeded()
            }
        }
    }

    private var workspaceListContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !store.favoriteWorkspaces.isEmpty {
                Text("Favorites")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 4)

                ForEach(store.favoriteWorkspaces, id: \.self) { path in
                    workspaceRow(path: path, isFavorite: true)
                }

                if !store.recentWorkspaces.isEmpty {
                    Divider()
                        .padding(.vertical, 6)

                    Text("Recent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }
            }

            ForEach(store.recentWorkspaces, id: \.self) { path in
                workspaceRow(path: path, isFavorite: false)
            }
        }
    }

    private func workspaceRow(path: String, isFavorite: Bool) -> some View {
        let isSelected = normalizeWorkspacePath(path) == normalizeWorkspacePath(store.selectedWorkspacePath)
        return HStack(spacing: 4) {
            Button {
                store.selectWorkspaceDirectory(path)
                isComposerFocused = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.title3.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(abbreviateHomePath(path))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(path)

            Button {
                store.toggleFavoriteWorkspace(path)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.body)
                    .foregroundStyle(isFavorite ? Color.yellow : Color.secondary.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
            .help(isFavorite ? LocalizedStringKey("Remove from Favorites") : LocalizedStringKey("Add to Favorites"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.primary.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private func connectionErrorView(message: String) -> some View {
        ContentUnavailableView {
            Label("Antigravity CLI Connection Failed", systemImage: "terminal")
        } description: {
            Text(message)
        } actions: {
            Button("Reconnect") {
                Task { await store.connect() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isReady: Bool {
        store.isConnected
    }
}

/// 入力欄だけを独立した View に分離し、`composerText` の更新で
/// `ContentView`（タイムライン・サイドバー・セッションレール）全体が再評価されるのを防ぐ。
private struct ComposerAreaView: View {
    @Bindable var store: HypergravityStore
    let workspacePath: String
    let isRunning: Bool
    let errorMessage: String?
    let replySuggestionSource: ReplySuggestionSource?
    var replySuggestionCache: ReplySuggestionCache = .shared
    var isFocused: FocusState<Bool>.Binding

    private struct MentionSearchTrigger: Equatable {
        let isActive: Bool
        let query: String
        let indexID: UUID
    }

    @State private var isImageDropTargeted = false
    @State private var keyDownMonitor: Any?
    @State private var composerSelection: TextSelection?
    @State private var workspaceFileIndex: FileMentionIndex = .empty
    @State private var mentionCandidates: [FileMentionCandidate] = []
    @State private var loadedWorkspacePath: String = ""
    @State private var isLoadingWorkspaceFiles = false
    @State private var selectedMentionIndex = 0
    @State private var dismissedMentionStartOffset: Int?

    private var canSend: Bool {
        canSendPrompt(
            isReady: store.isConnected,
            text: store.composerText,
            images: store.supportsImagePrompt ? store.composerImages : []
        )
    }

    private var displayedReplySuggestion: String? {
        guard !isRunning,
              store.composerText.isEmpty,
              store.composerImages.isEmpty,
              let source = replySuggestionSource,
              case .some(let suggestion) = replySuggestionCache.cachedSuggestion(for: source) else {
            return nil
        }
        return suggestion
    }

    private var currentActiveMention: ActiveFileMention? {
        let text = store.composerText
        let cursor: String.Index? = {
            guard let selection = composerSelection,
                  case .selection(let range) = selection.indices,
                  range.lowerBound == range.upperBound,
                  range.upperBound <= text.endIndex else {
                return nil
            }
            return range.upperBound
        }()
        return activeFileMention(in: text, cursor: cursor)
    }

    private func mentionStartOffset(for mention: ActiveFileMention?) -> Int? {
        mention.map {
            store.composerText.distance(from: store.composerText.startIndex, to: $0.range.lowerBound)
        }
    }

    private func isMentionDismissed(_ mention: ActiveFileMention?) -> Bool {
        guard let startOffset = mentionStartOffset(for: mention) else { return false }
        return dismissedMentionStartOffset == startOffset
    }

    private func selectFileMention(_ candidate: FileMentionCandidate) {
        guard let mention = currentActiveMention else { return }
        let replacement = applyingFileMention(
            candidate.relativePath,
            replacing: mention,
            in: store.composerText
        )
        store.composerText = replacement.text
        let safeOffset = min(replacement.cursorOffset, replacement.text.count)
        let cursorIndex = replacement.text.index(replacement.text.startIndex, offsetBy: safeOffset)
        composerSelection = TextSelection(insertionPoint: cursorIndex)
        selectedMentionIndex = 0
        dismissedMentionStartOffset = nil
        isFocused.wrappedValue = true
    }

    var body: some View {
        let filteredCommands = store.filteredSlashCommands
        let activeMention = currentActiveMention
        let mentionStartOffset = mentionStartOffset(for: activeMention)
        let isMentionActive = activeMention != nil && !isMentionDismissed(activeMention)
        let activeCandidates = isMentionActive ? mentionCandidates : []
        let clampedMentionIndex = activeCandidates.isEmpty
            ? 0
            : min(max(selectedMentionIndex, 0), activeCandidates.count - 1)
        let shouldShowFileMentionPicker = isMentionActive && (!activeCandidates.isEmpty || isLoadingWorkspaceFiles)
        let mentionLoadTrigger = isMentionActive ? workspacePath : ""
        let mentionSearchTrigger = MentionSearchTrigger(
            isActive: isMentionActive,
            query: activeMention?.query ?? "",
            indexID: workspaceFileIndex.id
        )

        let queuedPrompts = store.activeQueuedPrompts
        let fieldShape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let isDropHighlighted = isImageDropTargeted && store.supportsImagePrompt
        let placeholderText: LocalizedStringKey = if !isRunning {
            "Ask anything..."
        } else if !queuedPrompts.isEmpty {
            "Press Return to steer, or type to queue..."
        } else {
            "Queue a follow-up..."
        }

        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.body)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .padding(.horizontal, 4)
            }

            if !queuedPrompts.isEmpty {
                QueuedPromptsStripView(
                    prompts: queuedPrompts,
                    onSteer: { store.steerQueuedPrompt(id: $0) },
                    onRemove: { store.removeQueuedPrompt(id: $0) }
                )
            }

            if !filteredCommands.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(filteredCommands) { cmd in
                            Button {
                                store.applySlashCommand(cmd)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("/\(cmd.name)")
                                        .font(.body.monospaced().weight(.semibold))
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .frame(maxWidth: 220, alignment: .leading)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            GlassEffectContainer(spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    if store.supportsImagePrompt {
                        Button {
                            store.chooseImages()
                        } label: {
                            Image(systemName: "plus")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Attach Images")
                        .help("Attach Images (or paste / drag & drop)")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if !store.composerImages.isEmpty {
                            ComposerImagesStripView(
                                images: store.composerImages,
                                onRemove: { store.removeComposerImage(id: $0) }
                            )
                        }

                        ZStack(alignment: .topLeading) {
                            if let suggestion = displayedReplySuggestion {
                                HStack(spacing: 6) {
                                    Text(suggestion)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(verbatim: "Tab")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .strokeBorder(.quaternary, lineWidth: 0.75)
                                        )
                                        .fixedSize()
                                }
                                .allowsHitTesting(false)
                            } else {
                                Text(placeholderText)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .allowsHitTesting(false)
                                    .opacity(store.composerText.isEmpty ? 1 : 0)
                            }

                            TextField("", text: $store.composerText, selection: $composerSelection, axis: .vertical)
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .lineLimit(1...8)
                                .focused(isFocused)
                                .accessibilityLabel(Text(placeholderText))
                                .onSubmit {
                                    if shouldShowFileMentionPicker, !activeCandidates.isEmpty {
                                        selectFileMention(activeCandidates[clampedMentionIndex])
                                    } else if canSend {
                                        store.sendCurrentPrompt()
                                    } else if isRunning, !queuedPrompts.isEmpty {
                                        store.steerNextQueuedPrompt()
                                    }
                                }
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        isDropHighlighted
                            ? Color.accentColor.opacity(0.08)
                            : Color.primary.opacity(0.03),
                        in: fieldShape
                    )
                    .overlay(
                        fieldShape.strokeBorder(
                            isDropHighlighted
                                ? Color.accentColor
                                : Color.primary.opacity(0.14),
                            lineWidth: isDropHighlighted ? 1.5 : 1
                        )
                    )

                    if isRunning {
                        if canSend {
                            Button {
                                store.sendCurrentPrompt()
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
                            .accessibilityLabel("Queue Prompt")
                            .help("Queue Prompt")
                        }

                        Button {
                            store.cancelActiveTurn()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Stop Generation")
                        .help("Stop Generation")
                    } else {
                        Button {
                            store.sendCurrentPrompt()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(canSend ? Color.white : Color.secondary.opacity(0.5))
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            canSend ? .regular.tint(.accentColor).interactive() : .regular,
                            in: .circle
                        )
                        .disabled(!canSend)
                        .accessibilityLabel("Send Prompt")
                        .help("Send Prompt")
                    }
                }
            }
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottom) {
                        if shouldShowFileMentionPicker {
                            FileMentionPickerView(
                                candidates: activeCandidates,
                                selectedIndex: clampedMentionIndex,
                                isLoading: isLoadingWorkspaceFiles,
                                onSelect: { selectFileMention($0) },
                                onHover: { selectedMentionIndex = $0 }
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                        }
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .onChange(of: activeMention?.query) { _, _ in
            selectedMentionIndex = 0
        }
        .onChange(of: mentionStartOffset) { _, newOffset in
            if newOffset != dismissedMentionStartOffset {
                dismissedMentionStartOffset = nil
            }
        }
        .task(id: replySuggestionSource) {
            guard let source = replySuggestionSource else { return }
            guard replySuggestionCache.cachedSuggestion(for: source) == nil else { return }
            let generated = await generateReplySuggestion(for: source)
            guard !Task.isCancelled else { return }
            replySuggestionCache.store(generated, for: source)
        }
        .task(id: mentionLoadTrigger) {
            guard !mentionLoadTrigger.isEmpty else { return }
            let needsSpinner = workspaceFileIndex.isEmpty || loadedWorkspacePath != mentionLoadTrigger
            if needsSpinner {
                isLoadingWorkspaceFiles = true
            }
            let files = await listWorkspaceFiles(in: mentionLoadTrigger)
            guard !Task.isCancelled else { return }
            let index = await Task.detached(priority: .userInitiated) {
                FileMentionIndex(paths: files)
            }.value
            guard !Task.isCancelled else { return }
            workspaceFileIndex = index
            loadedWorkspacePath = mentionLoadTrigger
            isLoadingWorkspaceFiles = false
        }
        .task(id: mentionSearchTrigger) {
            guard mentionSearchTrigger.isActive, !workspaceFileIndex.isEmpty else {
                mentionCandidates = []
                return
            }
            let index = workspaceFileIndex
            let query = mentionSearchTrigger.query
            let searchTask = Task.detached(priority: .userInitiated) {
                index.matchCandidates(query: query)
            }
            let results = await withTaskCancellationHandler {
                await searchTask.value
            } onCancel: {
                searchTask.cancel()
            }
            guard !Task.isCancelled else { return }
            mentionCandidates = results
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isImageDropTargeted) { providers in
            store.handleDroppedImageProviders(providers)
        }
        .onAppear {
            installPasteMonitor()
        }
        .onDisappear {
            removePasteMonitor()
        }
    }

    private func installPasteMonitor() {
        removePasteMonitor()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard isFocused.wrappedValue else {
                return event
            }
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
               textView.hasMarkedText() {
                return event
            }

            let keyChar = event.charactersIgnoringModifiers?.lowercased()
            let isEscape = flags.isEmpty && event.keyCode == 53
            let isMoveDown = (flags.isEmpty && event.keyCode == 125) || (flags == .control && keyChar == "n")
            let isMoveUp = (flags.isEmpty && event.keyCode == 126) || (flags == .control && keyChar == "p")
            let isConfirm = flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 48)

            if isEscape || isMoveDown || isMoveUp || isConfirm {
                let mention = currentActiveMention
                if let mention, !isMentionDismissed(mention) {
                    if isEscape && (!mentionCandidates.isEmpty || isLoadingWorkspaceFiles) {
                        dismissedMentionStartOffset = store.composerText.distance(
                            from: store.composerText.startIndex,
                            to: mention.range.lowerBound
                        )
                        return nil
                    }
                    if !mentionCandidates.isEmpty {
                        let clampedIndex = min(max(selectedMentionIndex, 0), mentionCandidates.count - 1)
                        if isMoveDown {
                            selectedMentionIndex = (clampedIndex + 1) % mentionCandidates.count
                        } else if isMoveUp {
                            selectedMentionIndex = (clampedIndex - 1 + mentionCandidates.count) % mentionCandidates.count
                        } else if isConfirm {
                            selectFileMention(mentionCandidates[clampedIndex])
                        }
                        return nil
                    }
                }
            }

            if flags.isEmpty,
               event.keyCode == 48,
               store.isConnected,
               store.composerText.isEmpty,
               store.composerImages.isEmpty,
               let session = store.activeSession,
               let source = HypergravityKit.replySuggestionSource(
                   in: session.timeline,
                   isRunning: session.isRunning
               ),
               case .some(.some(let suggestion)) = replySuggestionCache.cachedSuggestion(for: source) {
                store.sendPromptText(suggestion)
                return nil
            }

            if flags.isEmpty,
               (event.keyCode == 36 || event.keyCode == 76),
               isRunning,
               !canSend,
               !store.activeQueuedPrompts.isEmpty {
                store.steerNextQueuedPrompt()
                return nil
            }
            if flags == .command,
               event.charactersIgnoringModifiers?.lowercased() == "v",
               store.supportsImagePrompt {
                if store.pasteImagesFromPasteboard() {
                    return nil
                }
            }
            return event
        }
    }

    private func removePasteMonitor() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }
}

private struct QueuedPromptsStripView: View {
    let prompts: [QueuedPrompt]
    let onSteer: (UUID) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(prompts) { item in
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("Image attachment")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    if !item.images.isEmpty {
                        Label("\(item.images.count)", systemImage: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        onSteer(item.id)
                    } label: {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send Immediately (Steer)")
                    .help("Send Immediately (Steer)")

                    Button {
                        onRemove(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove Queued Prompt")
                    .help("Remove Queued Prompt")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
    }
}

private struct ComposerImagesStripView: View {
    let images: [ACPImageContent]
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    ComposerImageThumbnailView(image: image) {
                        onRemove(image.id)
                    }
                }
            }
        }
    }
}

private struct ComposerImageThumbnailView: View {
    let image: ACPImageContent
    let onRemove: () -> Void
    @State private var nsImage: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    )
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.75))
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
            .accessibilityLabel("Remove Image")
            .help("Remove Image")
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
        .help(image.filename ?? String(localized: "Attached Image"))
        .onAppear {
            if nsImage == nil {
                nsImage = NSImage(data: image.data)
            }
        }
    }
}

/// 収まるときはコンテンツの高さに縮み、収まらないときだけ縦スクロールするコンテナ。
/// `ViewThatFits` は親 `VStack` のレイアウト計測ごとに子サブツリーを再構築・再計測して
/// 入力遅延の原因になるため、単一の `ScrollView` と計測済み `maxHeight` で実現する。
private struct VerticalFittingScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if abs(contentHeight - newHeight) > 0.5 {
                        contentHeight = newHeight
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: contentHeight > 0 ? contentHeight : nil)
    }
}

private struct NewSessionOptionsCard: View {
    @Binding var useWorktree: Bool
    let canCreateWorktree: Bool
    @Binding var selectedWorktreeBaseRef: String?
    let worktreeBaseBranches: GitWorktreeBaseBranches
    let configOptions: [ACPConfigOption]
    let onSelectConfigOption: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(canCreateWorktree ? .secondary : .tertiary)
                    .frame(width: 16, alignment: .center)
                Text("Worktree")
                    .foregroundStyle(canCreateWorktree ? .secondary : .tertiary)
                Spacer(minLength: 8)
                Toggle("Worktree", isOn: $useWorktree)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!canCreateWorktree)
            }
            .help(
                canCreateWorktree
                    ? LocalizedStringKey("Create an isolated Git worktree for this session")
                    : LocalizedStringKey("Select a Git repository to create a worktree")
            )

            if useWorktree && canCreateWorktree {
                WorktreeBaseBranchRow(
                    selectedBaseRef: $selectedWorktreeBaseRef,
                    branches: worktreeBaseBranches
                )
            }

            ForEach(configOptions) { option in
                ConfigOptionRow(option: option) { value in
                    onSelectConfigOption(option.id, value)
                }
            }
        }
        .font(.body)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

private struct WorktreeBaseBranchRow: View {
    @Binding var selectedBaseRef: String?
    let branches: GitWorktreeBaseBranches

    // borderlessButton の Menu ラベルは環境のフォントを継承しないため、明示的に引き継ぐ。
    @Environment(\.font) private var font

    private var effectiveBaseRef: String? {
        selectedBaseRef ?? branches.defaultBranch?.refName
    }

    private var currentLabel: String {
        if let selectedBaseRef {
            return branches.option(for: selectedBaseRef)?.displayName
                ?? displayNameForGitRef(selectedBaseRef)
        }
        return branches.defaultBranch?.displayName ?? String(localized: "Default")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            Text("Base Branch")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            if branches.isEmpty {
                Text(currentLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Menu {
                    if !branches.remoteBranches.isEmpty {
                        Section("Remote") {
                            ForEach(branches.remoteBranches) { branch in
                                Button {
                                    selectedBaseRef = branch.refName
                                } label: {
                                    if effectiveBaseRef == branch.refName {
                                        Label(branch.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(branch.displayName)
                                    }
                                }
                            }
                        }
                    }

                    if !branches.localBranches.isEmpty {
                        Section("Local") {
                            ForEach(branches.localBranches) { branch in
                                Button {
                                    selectedBaseRef = branch.refName
                                } label: {
                                    if effectiveBaseRef == branch.refName {
                                        Label(branch.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(branch.displayName)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(currentLabel)
                        .font(font)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .help(LocalizedStringKey("Choose the base branch for the new worktree"))
    }
}

/// ウィンドウのタイトルバーに表示するタイトルを決定する。
nonisolated func windowNavigationTitle(
    selectedUtilityPage: SidebarUtilityPage?,
    isConnected: Bool,
    activeSessionTitle: String?
) -> String {
    switch selectedUtilityPage {
    case .mcpServers:
        return String(localized: "MCP Servers")
    case .plugins:
        return String(localized: "Plugins")
    case .storage:
        return String(localized: "Storage")
    case nil:
        break
    }
    guard isConnected else {
        return "Hypergravity"
    }
    guard let activeSessionTitle else {
        return String(localized: "New Session")
    }
    let trimmed = activeSessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "Hypergravity" : trimmed
}

/// 表示用にホームディレクトリを `~` に縮める。
func abbreviateHomePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path == home { return "~" }
    if path.hasPrefix(home + "/") {
        return "~" + path.dropFirst(home.count)
    }
    return path
}

#Preview("Main Window with Session Rail") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let sessionId = "0294816f-9d90-4ded-bc6b-f09088871e1c"
    let cwd = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.26",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(
            sessionId: sessionId,
            cwd: cwd,
            title: "Add Session Rail",
            updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120))
        )
    ]
    store.loadedSessions[sessionId] = SessionState(
        sessionId: sessionId,
        cwd: cwd,
        title: "Add Session Rail",
        updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120)),
        timeline: [
            .userMessage(id: "u1", text: "Add a session rail on the right side showing context usage and changed line counts."),
            .toolCall(
                ToolCallState(
                    toolCallId: "t1",
                    name: "edit_file",
                    title: "Edit ContentView.swift",
                    kind: "edit",
                    status: .completed,
                    locations: ["\(cwd)/HypergravityKit/Sources/HypergravityKit/ContentView.swift"],
                    diffs: [
                        ACPFileDiff(
                            path: "\(cwd)/HypergravityKit/Sources/HypergravityKit/ContentView.swift",
                            oldText: "a\nb\nc\nd\ne\n",
                            newText: "a\nB\nc\nD\nE\nF\n"
                        )
                    ],
                    outputText: nil
                )
            ),
            .agentMessage(id: "a1", text: "Added the ACP-compliant session rail inspector to the right side of the window.")
        ],
        configOptions: [
            ACPConfigOption(
                id: "model",
                name: "Model",
                category: "model",
                type: "select",
                currentValue: "gemini-3-pro",
                options: [
                    ACPConfigChoice(value: "gemini-3-pro", name: "Gemini 3 Pro", description: nil)
                ]
            )
        ],
        availableCommands: [
            ACPSlashCommand(name: "compact", description: "Compact conversation history")
        ],
        usage: ACPUsage(used: 168_000, size: 1_048_576),
        gitBranch: "hypergravity/brisk-summit-ab5f",
        isWorktree: true
    )
    store.activeSessionId = sessionId

    return ContentView(store: store)
        .font(.title2)
        .frame(width: 1200, height: 740)
}

#Preview("Narrow Window with Session Rail") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let sessionId = "0294816f-9d90-4ded-bc6b-f09088871e1c"
    let cwd = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.26",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(
            sessionId: sessionId,
            cwd: cwd,
            title: "Add Session Rail",
            updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120))
        )
    ]
    store.loadedSessions[sessionId] = SessionState(
        sessionId: sessionId,
        cwd: cwd,
        title: "Add Session Rail",
        updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120)),
        timeline: [
            .userMessage(id: "u1", text: "Add a session rail on the right side showing context usage and changed line counts."),
            .agentMessage(id: "a1", text: "Added the ACP-compliant session rail to the right side of the window.")
        ],
        configOptions: [
            ACPConfigOption(
                id: "model",
                name: "Model",
                category: "model",
                type: "select",
                currentValue: "gemini-3-pro",
                options: [
                    ACPConfigChoice(value: "gemini-3-pro", name: "Gemini 3 Pro", description: nil)
                ]
            ),
            ACPConfigOption(
                id: "thought_level",
                name: "Thinking Level",
                category: "thought_level",
                type: "select",
                currentValue: "medium",
                options: [
                    ACPConfigChoice(value: "medium", name: "Medium", description: nil)
                ]
            )
        ],
        availableCommands: [
            ACPSlashCommand(name: "compact", description: "Compact conversation history")
        ],
        usage: ACPUsage(used: 168_000, size: 1_048_576),
        gitBranch: "hypergravity/brisk-summit-ab5f",
        isWorktree: true
    )
    store.activeSessionId = sessionId

    return ContentView(store: store)
        .font(.title2)
        .frame(width: 760, height: 740)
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

#Preview("Queued Prompts") {
    @Previewable @FocusState var isFocused: Bool
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())
    let cwd = "/Users/noughts/Developer/hypergravity"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.loadedSessions["s-queue-demo"] = SessionState(
        sessionId: "s-queue-demo",
        cwd: cwd,
        title: "Queue & Steer Demo",
        updatedAt: now,
        isRunning: true
    )
    store.activeSessionId = "s-queue-demo"
    store.queuedPromptsBySession["s-queue-demo"] = [
        QueuedPrompt(text: "あ、先に ContentView.swift のレイアウトだけ確認して"),
        QueuedPrompt(text: "終わったら変更内容のサマリーも書いてください")
    ]

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: true,
            errorMessage: nil,
            replySuggestionSource: nil,
            isFocused: $isFocused
        )
    }
    .frame(width: 680, height: 220)
}

#Preview("Composer Reply Suggestion") {
    @Previewable @FocusState var isFocused: Bool
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    let source = ReplySuggestionSource(
        messageId: "preview-agent-1",
        agentMessage: "テストを追加しました。このまま進めますか？",
        previousUserMessage: nil
    )
    let cache = ReplySuggestionCache()
    cache.store("はい、その方針で進めてテストも実行してください", for: source)

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: false,
            errorMessage: nil,
            replySuggestionSource: source,
            replySuggestionCache: cache,
            isFocused: $isFocused
        )
    }
    .frame(width: 680, height: 140)
}

#Preview("New Session Options (Worktree Base Branch)") {
    @Previewable @State var useWorktree = true
    @Previewable @State var selectedBaseRef: String? = nil
    @Previewable @State var selectedLongBaseRef: String? = "refs/remotes/origin/feat/worktree-base-branch-selector"

    let branches = GitWorktreeBaseBranches(
        defaultBranch: GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
        localBranches: [
            GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local),
            GitBranchOption(refName: "refs/heads/hypergravity/pine-harbor-0947", displayName: "hypergravity/pine-harbor-0947", kind: .local)
        ],
        remoteBranches: [
            GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            GitBranchOption(refName: "refs/remotes/origin/feat/worktree-base-branch-selector", displayName: "origin/feat/worktree-base-branch-selector", kind: .remote)
        ]
    )
    let configOptions = [
        ACPConfigOption(
            id: "model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "gemini-4-neon",
            options: [ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)]
        ),
        ACPConfigOption(
            id: "thought_level",
            name: "Thinking Level",
            category: "thought_level",
            type: "select",
            currentValue: "medium",
            options: [ACPConfigChoice(value: "medium", name: "Medium", description: nil)]
        )
    ]

    return VStack(spacing: 16) {
        NewSessionOptionsCard(
            useWorktree: $useWorktree,
            canCreateWorktree: true,
            selectedWorktreeBaseRef: $selectedBaseRef,
            worktreeBaseBranches: branches,
            configOptions: configOptions
        ) { _, _ in }
        .frame(width: 340)

        NewSessionOptionsCard(
            useWorktree: .constant(true),
            canCreateWorktree: true,
            selectedWorktreeBaseRef: $selectedLongBaseRef,
            worktreeBaseBranches: branches,
            configOptions: configOptions
        ) { _, _ in }
        .frame(width: 340)
    }
    .padding(24)
}

#Preview("New Session Creating") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.isCreatingSession = true

    return ContentView(store: store)
        .frame(width: 980, height: 640)
}
