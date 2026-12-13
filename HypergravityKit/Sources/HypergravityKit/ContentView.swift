import AppKit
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

    @Bindable var store: HypergravityStore
    @State private var isComposerFocused = false
    @State private var selectedUtilityPage: SidebarUtilityPage?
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
            SidebarView(
                store: store,
                selectedUtilityPage: $selectedUtilityPage,
                isComposerFocused: $isComposerFocused
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(windowTitle)
                .toolbar {
                    if let summary = activeSessionSummary {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                if isActiveSessionArchived {
                                    store.unarchiveSession(summary)
                                } else {
                                    Task { await store.archiveSession(summary) }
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
                if store.isLoadingSession {
                    ProgressView("Loading session...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TimelineScrollView(
                        session: session,
                        groupToolCalls: store.groupToolCalls,
                        thoughtTranslationStrategy: store.thoughtTranslationStrategy
                    )
                    .id(session.sessionId)
                    .environment(\.openSession, OpenSessionAction(owner: store) { sessionId in
                        Task { await store.selectSession(id: sessionId) }
                    })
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
#endif
