import Foundation
import SwiftUI

nonisolated enum SidebarUtilityPage: Hashable, Sendable {
    case mcpServers
    case plugins
    case storage
}

struct ContentView: View {
    nonisolated private enum SessionInspectorTab: Hashable {
        case info
        case terminal
    }

    @Environment(\.appearsActive) private var appearsActive
    @Bindable var store: HypergravityStore
    let buildWorktreeName: String?
    @State private var isComposerFocused = false
    @State private var selectedUtilityPage: SidebarUtilityPage?
    /// 2 件以上を選んでいるときだけ保持する。1 件以下の選択は selectedUtilityPage と store の activeSession から導出する
    @State private var multiSelection: Set<SidebarSelection>
    @State private var prRefreshTrigger = 0
    @State private var inspectorTab: SessionInspectorTab = .info
    @State private var terminalManager = SessionTerminalManager()
    @State private var previewMarkdownFile: MarkdownPreviewFile?

    init(
        store: HypergravityStore,
        initialMultiSelection: Set<SidebarSelection> = [],
        buildWorktreeName: String? = nil
    ) {
        self.store = store
        self.buildWorktreeName = buildWorktreeName
        self._multiSelection = State(initialValue: initialMultiSelection)
    }

    private var shouldPollPullRequests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] == nil && env["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
    }

    private var pullRequestPollKey: String {
        let cwds = Set(store.pullRequestQueryTargets.map(\.cwd))
        let refs = store.pullRequestRefTargets.map(\.identityKey).sorted()
        return "\(cwds.sorted().joined(separator: "\n"))|\(refs.joined(separator: ","))|\(prRefreshTrigger)"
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
        let refKeys = store.allowedPullRequestRefs(for: session)
            .map(\.identityKey)
            .joined(separator: ",")
        return "\(session.sessionId)|\(session.cwd)|\(session.gitBranch ?? "")|\(completedToolCallCount)|\(refKeys)"
    }

    private var selectedSessionCount: Int? {
        guard multiSelection.count > 1 else { return nil }
        return multiSelectedSessionCount(in: multiSelection, sessions: store.sessions)
    }

    private func canShowSessionRail(hasMultipleSessionsSelected: Bool) -> Bool {
        store.activeSession != nil && selectedUtilityPage == nil && !hasMultipleSessionsSelected
    }

    private func activeSessionSummary(hasMultipleSessionsSelected: Bool) -> ACPSessionSummary? {
        guard selectedUtilityPage == nil, !hasMultipleSessionsSelected, let session = store.activeSession else {
            return nil
        }
        return store.sessions.first { $0.sessionId == session.sessionId }
            ?? ACPSessionSummary(
                sessionId: session.sessionId,
                cwd: session.cwd,
                title: session.title,
                updatedAt: session.updatedAt
            )
    }

    private func isSessionArchived(_ summary: ACPSessionSummary) -> Bool {
        store.archivedSessionIds.contains(summary.sessionId)
    }

    var body: some View {
        let multiSelectedCount = selectedSessionCount
        let hasMultipleSessionsSelected = multiSelectedCount != nil
        let isSessionDetailObscured = selectedUtilityPage != nil || hasMultipleSessionsSelected
        let canShowRail = canShowSessionRail(hasMultipleSessionsSelected: hasMultipleSessionsSelected)
        let isShowingRail = canShowRail && store.showSessionRail
        let railPresented = Binding(
            get: { isShowingRail },
            set: { newValue in
                if canShowRail {
                    store.showSessionRail = newValue
                }
            }
        )
        let activeSummary = activeSessionSummary(hasMultipleSessionsSelected: hasMultipleSessionsSelected)
        let title = windowNavigationTitle(
            selectedUtilityPage: selectedUtilityPage,
            isConnected: store.isConnected,
            activeSessionTitle: store.activeSession?.title,
            hasMultipleSessionsSelected: hasMultipleSessionsSelected
        )

        NavigationSplitView {
            SidebarView(
                store: store,
                selectedUtilityPage: $selectedUtilityPage,
                multiSelection: $multiSelection,
                isComposerFocused: $isComposerFocused
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail(multiSelectedCount: multiSelectedCount)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(title)
                .toolbar {
                    if let worktreeName = buildWorktreeName {
                        ToolbarItem(placement: .navigation) {
                            Text(verbatim: "DEV")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange, in: Capsule())
                                .help(worktreeName)
                                .accessibilityLabel("DEV (\(worktreeName))")
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                    if let summary = activeSummary {
                        if store.supportsForkSession {
                            ToolbarItem(placement: .primaryAction) {
                                Button {
                                    Task { await store.forkSession(summary) }
                                } label: {
                                    Label("Fork Conversation", systemImage: "arrow.triangle.branch")
                                }
                                .disabled(store.isCreatingSession)
                                .help(LocalizedStringKey("Fork Conversation"))
                            }
                            ToolbarSpacer(.fixed, placement: .primaryAction)
                        }
                        let isArchived = isSessionArchived(summary)
                        let archiveTitle: LocalizedStringKey = isArchived ? "Unarchive Conversation" : "Archive Conversation"
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                if isArchived {
                                    store.unarchiveSession(summary)
                                } else {
                                    Task { await store.archiveSession(summary) }
                                }
                            } label: {
                                Label(
                                    archiveTitle,
                                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
                                )
                            }
                            .help(archiveTitle)
                        }
                    }
                }
        }
        .inspector(isPresented: railPresented) {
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
                                pullRequests: store.pullRequests(for: session),
                                onRefreshPullRequest: {
                                    Task {
                                        await store.refreshPullRequest(
                                            forCwd: session.cwd,
                                            fallbackBranch: session.gitBranch,
                                            timeline: session.timeline
                                        )
                                    }
                                },
                                canSendPrompt: store.isConnected,
                                onCreateAndMergePullRequest: {
                                    store.sendPrompt(
                                        String(localized: "Create a PR and merge it."),
                                        to: session.sessionId
                                    )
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
                    let railTitle: LocalizedStringKey = store.showSessionRail ? "Hide Session Rail" : "Show Session Rail"
                    Button {
                        store.showSessionRail.toggle()
                    } label: {
                        Label(railTitle, systemImage: "sidebar.right")
                    }
                    .help(railTitle)
                    .disabled(!canShowRail)
                }
            }
        }
        .transaction(value: isShowingRail) { transaction in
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
            guard shouldPollPullRequests,
                  !store.pullRequestQueryTargets.isEmpty || !store.pullRequestRefTargets.isEmpty else {
                return
            }
            while !Task.isCancelled {
                await store.refreshPullRequests()
                guard !Task.isCancelled else { return }
                let interval = pullRequestPollIntervalSeconds(
                    for: store.pullRequestsByCwd,
                    pullRequestsByRef: store.pullRequestsByRef
                )
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        .task(id: activeSessionPullRequestRefreshKey) {
            guard shouldPollPullRequests,
                  !activeSessionPullRequestRefreshKey.isEmpty,
                  let session = store.activeSession else {
                return
            }
            await store.refreshPullRequest(
                forCwd: session.cwd,
                fallbackBranch: session.gitBranch,
                timeline: session.timeline
            )
        }
        .onChange(of: appearsActive) { _, isActive in
            guard isActive, shouldPollPullRequests else { return }
            prRefreshTrigger += 1
            Task { await store.refreshQuotaUsage() }
        }
        .environment(\.thoughtTranslationCache, store.thoughtTranslation.cache)
        .environment(\.sessionTerminalManager, terminalManager)
        .environment(\.openSession, OpenSessionAction(owner: store) { sessionId in
            Task { await store.selectSession(id: sessionId) }
        })
        .environment(\.openMarkdownPreview, OpenMarkdownPreviewAction(owner: store) { fileURL in
            previewMarkdownFile = MarkdownPreviewFile(url: fileURL)
        })
        .sheet(item: $previewMarkdownFile) { file in
            MarkdownPreviewSheetView(url: file.url)
                .font(.title2)
        }
        .background(ThoughtTranslationHostView(coordinator: store.thoughtTranslation))
        .onAppear {
            store.isSessionDetailObscured = isSessionDetailObscured
            terminalManager.onRunRequest = { command in
                guard let session = store.activeSession else { return }
                store.showSessionRail = true
                inspectorTab = .terminal
                terminalManager.run(command: command, sessionId: session.sessionId, cwd: session.cwd)
            }
        }
        .onChange(of: isSessionDetailObscured) { _, obscured in
            store.isSessionDetailObscured = obscured
        }
        .onDisappear {
            terminalManager.onRunRequest = nil
            terminalManager.terminateAll()
        }
    }

    // MARK: - Detail

    private func detail(multiSelectedCount: Int?) -> some View {
        VStack(spacing: 0) {
            if let multiSelectedCount {
                multipleSessionsSelectedView(count: multiSelectedCount)
            } else if let selectedUtilityPage {
                switch selectedUtilityPage {
                case .mcpServers:
                    MCPServersView()
                case .plugins:
                    PluginsView()
                case .storage:
                    ConversationStorageView(
                        activeSessions: store.activeSessions,
                        archivedSessions: store.archivedSessions
                    ) { deletedIds in
                        await store.syncAfterConversationStorageChange(deletedIds: deletedIds)
                    }
                }
            } else if case .failed(let message) = store.connectionState {
                connectionErrorView(message: message)
            } else if case .connecting = store.connectionState {
                ProgressView("Starting Antigravity CLI...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = store.activeSession {
                if store.isLoadingSession {
                    ProgressView("Loading session...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TimelineScrollView(
                        session: session,
                        showThoughts: store.showThoughts,
                        showFileDiffs: store.showFileDiffs,
                        thoughtTranslationStrategy: store.thoughtTranslationStrategy
                    )
                    .id(session.sessionId)
                }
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
                if let steps = pinnedChecklist(in: session.timeline, isRunning: session.isActivelyRunning) {
                    ChecklistView(steps: steps, initiallyExpanded: true)
                        .timelineCard()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                ComposerAreaView(
                    store: store,
                    workspacePath: session.cwd.isEmpty ? store.selectedWorkspacePath : session.cwd,
                    isRunning: session.isActivelyRunning,
                    errorMessage: store.activeErrorMessage,
                    replySuggestionSource: replySuggestionSource(
                        in: session.timeline,
                        isRunning: session.isActivelyRunning
                    ),
                    isFocused: $isComposerFocused
                )
                .id(session.sessionId)
                .zIndex(10)
            } else {
                NewSessionView(store: store, isComposerFocused: $isComposerFocused)
            }
        }
    }

    private func multipleSessionsSelectedView(count: Int) -> some View {
        ContentUnavailableView {
            Label("Multiple Sessions Selected", systemImage: "rectangle.stack")
        } description: {
            Text("\(count) sessions selected")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
}

/// 複数選択に含まれる既存セッションが 2 件以上のとき、その件数を返す。
nonisolated func multiSelectedSessionCount(
    in selection: Set<SidebarSelection>,
    sessions: [ACPSessionSummary]
) -> Int? {
    guard selection.count > 1 else { return nil }
    let count = sessions.count { selection.contains(.session($0.sessionId)) }
    return count > 1 ? count : nil
}

/// ウィンドウのタイトルバーに表示するタイトルを決定する。
nonisolated func windowNavigationTitle(
    selectedUtilityPage: SidebarUtilityPage?,
    isConnected: Bool,
    activeSessionTitle: String?,
    hasMultipleSessionsSelected: Bool = false
) -> String {
    if hasMultipleSessionsSelected {
        return String(localized: "Multiple Sessions Selected")
    }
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

#if DEBUG
private func makePreviewStore(
    session: SessionState,
    isLoading: Bool = false
) -> HypergravityStore {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.30",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.sessions = [
        ACPSessionSummary(
            sessionId: session.sessionId,
            cwd: session.cwd,
            title: session.title,
            updatedAt: session.updatedAt
        )
    ]
    store.loadedSessions[session.sessionId] = session
    if isLoading {
        store.loadingSessionIds.insert(session.sessionId)
    }
    store.activeSessionId = session.sessionId
    return store
}

#Preview("Main Window with Session Rail") {
    let sessionId = "0294816f-9d90-4ded-bc6b-f09088871e1c"
    let cwd = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"
    let store = makePreviewStore(
        session: SessionState(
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
    )

    ContentView(store: store)
        .font(.title2)
        .frame(width: 1200, height: 740)
}

#Preview("Narrow Window with Session Rail") {
    let sessionId = "0294816f-9d90-4ded-bc6b-f09088871e1c"
    let cwd = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"
    let store = makePreviewStore(
        session: SessionState(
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
    )

    ContentView(store: store)
        .font(.title2)
        .frame(width: 760, height: 740)
}

#Preview("Loading Session") {
    let store = makePreviewStore(
        session: SessionState(
            sessionId: "loading-session-preview",
            cwd: "/Users/noughts/.hypergravity/worktrees/kandinsky-video-sr/fern-pebble-7215",
            title: "Apple Silicon MLX Video Super Resolution Optimization",
            updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-10800))
        ),
        isLoading: true
    )

    ContentView(store: store)
        .frame(width: 1200, height: 740)
}

#Preview("Multiple Sessions Selected") {
    let now = ISO8601DateFormatter().string(from: Date())
    let cwd = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"
    let store = makePreviewStore(
        session: SessionState(
            sessionId: "s-1",
            cwd: cwd,
            title: "Casual Informal Greeting",
            updatedAt: now
        )
    )
    store.sessions.append(
        ACPSessionSummary(
            sessionId: "s-2",
            cwd: cwd,
            title: "Apple Intelligence の Private Cloud利用",
            updatedAt: now
        )
    )

    return ContentView(
        store: store,
        initialMultiSelection: [.session("s-1"), .session("s-2")]
    )
    .frame(width: 1200, height: 740)
}
#endif
