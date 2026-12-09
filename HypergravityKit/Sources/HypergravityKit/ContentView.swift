import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    nonisolated private enum SidebarSelection: Hashable {
        case mcpServers
        case session(String)
    }

    @Bindable var store: HypergravityStore
    @FocusState private var isComposerFocused: Bool
    @State private var isImageDropTargeted = false
    @State private var isShowingMCPServers = false
    /// 2 件以上を選んでいるときだけ保持する。1 件以下の選択は isShowingMCPServers と store の activeSession から導出する
    @State private var multiSelection: Set<SidebarSelection> = []
    @State private var sessionsPendingDeletion: [ACPSessionSummary] = []
    @State private var keyDownMonitor: Any?

    private var canShowSessionRail: Bool {
        store.activeSession != nil && !isShowingMCPServers
    }

    private var isShowingSessionRail: Bool {
        canShowSessionRail && store.showSessionRail
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            HStack(spacing: 0) {
                detail
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

                if isShowingSessionRail, let session = store.activeSession {
                    Divider()
                    SessionRailView(
                        session: session,
                        repositoryName: store.repositoryName(for: session.cwd),
                        skipPermissionPrompts: store.skipPermissionPrompts
                    ) { configId, value in
                        store.setConfigOption(configId: configId, value: value)
                    }
                    .frame(width: 280)
                }
            }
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
        .task {
            // Xcode のユニットテストホストや Preview 実行時は agy を起動しない
            let env = ProcessInfo.processInfo.environment
            if env["XCTestConfigurationFilePath"] == nil && env["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
                await store.connect()
            }
            isComposerFocused = true
        }
        .onAppear {
            installPasteMonitor()
        }
        .onDisappear {
            removePasteMonitor()
        }
    }

    // MARK: - Sidebar

    private var sidebarSelection: Binding<Set<SidebarSelection>> {
        Binding(
            get: {
                if multiSelection.count > 1 {
                    return multiSelection
                }
                if isShowingMCPServers {
                    return [.mcpServers]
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
                case .mcpServers:
                    isShowingMCPServers = true
                case .session(let selectedId):
                    isShowingMCPServers = false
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

    private func deleteSessions(_ summaries: [ACPSessionSummary]) {
        multiSelection = []
        Task {
            for summary in summaries {
                await store.deleteSession(summary)
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    isShowingMCPServers = false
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
                    .font(.body)
                    .padding(.vertical, 2)
                    .tag(SidebarSelection.mcpServers)

                Section("Conversations") {
                    ForEach(store.sessions) { session in
                        let loadedState = store.loadedSessions[session.sessionId]
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.displayTitle)
                                    .font(.body)
                                    .lineLimit(1)
                                if !session.cwd.isEmpty {
                                    Text(session.folderName)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            if let loadedState {
                                if !loadedState.pendingPermissions.isEmpty {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.callout)
                                        .foregroundStyle(.orange)
                                        .help("Permission required")
                                } else if !loadedState.pendingElicitations.isEmpty {
                                    Image(systemName: "questionmark.bubble.fill")
                                        .font(.callout)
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
                }
            }
            .listStyle(.sidebar)
            // セッションの作成・再接続など store 側で表示中のセッションが変わったら複数選択を解く
            .onChange(of: store.activeSessionId) {
                multiSelection = []
            }
            .contextMenu(forSelectionType: SidebarSelection.self) { selection in
                let targets = sessions(in: selection)
                if !targets.isEmpty {
                    Button(role: .destructive) {
                        sessionsPendingDeletion = targets
                    } label: {
                        if targets.count == 1 {
                            Label("Delete Conversation", systemImage: "trash")
                        } else {
                            Label("Delete \(targets.count) Conversations", systemImage: "trash")
                        }
                    }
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
                    Task { await store.refreshSessions() }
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
                .font(.callout)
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
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .ready(_, let version, _, _):
                Circle()
                    .fill(.green)
                    .frame(width: 7, height: 7)
                if version.isEmpty {
                    Text("agy connected")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "agy \(version)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            case .failed:
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                Text("Disconnected")
                    .font(.callout)
                    .foregroundStyle(.red)
                Spacer()
                Button("Retry") {
                    Task { await store.connect() }
                }
                .buttonStyle(.link)
                .font(.callout)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            if isShowingMCPServers {
                MCPServersView()
            } else if case .failed(let message) = store.connectionState {
                connectionErrorView(message: message)
            } else if case .connecting = store.connectionState {
                ProgressView("Starting Antigravity CLI...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = store.activeSession {
                sessionHeader(session: session)
                Divider()
                timelineView(session: session)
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
                Divider()
                composerArea(
                    configOptions: session.configOptions,
                    isRunning: session.isRunning,
                    errorMessage: session.errorMessage,
                    showWorkspacePicker: false
                )
            } else {
                newSessionView
            }
        }
    }

    private var newSessionView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New Session")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if store.isLoadingSession {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            VStack {
                Spacer()

                VStack(alignment: .leading, spacing: 0) {
                    ViewThatFits(in: .vertical) {
                        workspaceListContent
                        ScrollView {
                            workspaceListContent
                        }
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
                                .font(.body)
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
                .padding(.horizontal, 16)
                .padding(.vertical, 16)

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            composerArea(
                configOptions: store.draftConfigOptions,
                isRunning: false,
                errorMessage: store.draftErrorMessage,
                showWorkspacePicker: true
            )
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
                    .font(.caption.weight(.semibold))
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
                        .font(.caption.weight(.semibold))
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
                            .font(.body.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(abbreviateHomePath(path))
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.callout.weight(.semibold))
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
                    .font(.callout)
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

    private func sessionHeader(session: SessionState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(session.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    if let branch = session.gitBranch {
                        Label(branch, systemImage: "arrow.triangle.branch")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(session.isWorktree ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (session.isWorktree ? Color.accentColor : Color.primary).opacity(0.08),
                                in: Capsule()
                            )
                            .lineLimit(1)
                            .help(
                                session.isWorktree
                                    ? LocalizedStringKey("Git worktree branch: \(branch)")
                                    : LocalizedStringKey("Git branch: \(branch)")
                            )
                    }
                }
                Text(abbreviateHomePath(session.cwd))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(session.cwd)
            }

            Spacer(minLength: 0)

            if !store.showSessionRail, let usage = session.usage, usage.size > 0 {
                Text(formatTokenUsage(usage))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }

            if store.isLoadingSession {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func timelineView(session: SessionState) -> some View {
        let entries = groupTimelineItems(session.timeline, groupToolCalls: store.groupToolCalls)
        return ScrollViewReader { proxy in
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
                                    thoughtTranslationStrategy: store.thoughtTranslationStrategy,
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
            .onChange(of: session.timeline.last) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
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

    private func composerArea(
        configOptions: [ACPConfigOption],
        isRunning: Bool,
        errorMessage: String?,
        showWorkspacePicker: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            if !store.filteredSlashCommands.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.filteredSlashCommands) { cmd in
                            Button {
                                store.applySlashCommand(cmd)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("/\(cmd.name)")
                                        .font(.callout.monospaced().weight(.semibold))
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .frame(maxWidth: 220, alignment: .leading)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !store.composerImages.isEmpty {
                composerImagesStrip
            }

            HStack(alignment: .bottom, spacing: 8) {
                if store.supportsImagePrompt {
                    Button {
                        store.chooseImages()
                    } label: {
                        Image(systemName: "photo.badge.plus")
                            .font(.title)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(isRunning)
                    .accessibilityLabel("Attach Images")
                    .help("Attach Images (or paste / drag & drop)")
                }

                let placeholderKey: LocalizedStringKey = store.supportsImagePrompt
                    ? "Ask anything or paste images... (⏎ to send, ⇧⏎ for newline)"
                    : "Ask anything... (⏎ to send, ⇧⏎ for newline)"

                ZStack(alignment: .topLeading) {
                    if store.composerText.isEmpty {
                        Text(placeholderKey)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $store.composerText, axis: .vertical)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .lineLimit(1...8)
                        .focused($isComposerFocused)
                        .accessibilityLabel(Text(placeholderKey))
                        .onSubmit {
                            if !isRunning && canSend {
                                store.sendCurrentPrompt()
                            }
                        }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isImageDropTargeted && store.supportsImagePrompt
                                ? Color.accentColor
                                : Color.primary.opacity(0.12),
                            lineWidth: isImageDropTargeted && store.supportsImagePrompt ? 2 : 1
                        )
                )

                if isRunning {
                    Button {
                        store.cancelActiveTurn()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop Generation")
                    .help("Stop Generation")
                } else {
                    Button {
                        store.sendCurrentPrompt()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.largeTitle)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                    .disabled(!canSend)
                    .accessibilityLabel("Send Prompt")
                    .help("Send Prompt")
                }
            }

            let displayedConfigOptions = visibleConfigOptions(
                configOptions,
                skipPermissionPrompts: store.skipPermissionPrompts
            )

            if showWorkspacePicker || !displayedConfigOptions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if showWorkspacePicker {
                            Button {
                                store.chooseWorkspaceFolder()
                            } label: {
                                Label(
                                    URL(fileURLWithPath: store.selectedWorkspacePath).lastPathComponent,
                                    systemImage: "folder"
                                )
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(store.selectedWorkspacePath)

                            Toggle(isOn: $store.useWorktreeForNewSession) {
                                Text("Worktree")
                                    .font(.callout)
                                    .foregroundStyle(store.canCreateWorktreeForSelectedWorkspace ? .secondary : .tertiary)
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!store.canCreateWorktreeForSelectedWorkspace)
                            .help(
                                store.canCreateWorktreeForSelectedWorkspace
                                    ? LocalizedStringKey("Create an isolated Git worktree for this session")
                                    : LocalizedStringKey("Select a Git repository to create a worktree")
                            )
                        }

                        ForEach(displayedConfigOptions) { option in
                            Menu {
                                ForEach(option.options) { choice in
                                    Button {
                                        store.setConfigOption(configId: option.id, value: choice.value)
                                    } label: {
                                        if choice.value == option.currentValue {
                                            Label(choice.name, systemImage: "checkmark")
                                        } else {
                                            Text(choice.name)
                                        }
                                    }
                                }
                            } label: {
                                Text("\(option.name): \(currentOptionLabel(option))")
                                    .font(.callout)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            isImageDropTargeted && store.supportsImagePrompt
                ? Color.accentColor.opacity(0.06)
                : Color.clear
        )
        .onDrop(of: [.fileURL, .image], isTargeted: $isImageDropTargeted) { providers in
            store.handleDroppedImageProviders(providers)
        }
    }

    private var composerImagesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.composerImages) { image in
                    ZStack(alignment: .topTrailing) {
                        if let nsImage = NSImage(data: image.data) {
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

                        Button {
                            store.removeComposerImage(id: image.id)
                        } label: {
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
                }
            }
        }
    }

    private func installPasteMonitor() {
        removePasteMonitor()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  isComposerFocused,
                  store.supportsImagePrompt else {
                return event
            }
            if store.pasteImagesFromPasteboard() {
                return nil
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

    private var isReady: Bool {
        store.isConnected
    }

    private var canSend: Bool {
        canSendPrompt(
            isReady: isReady,
            text: store.composerText,
            images: store.supportsImagePrompt ? store.composerImages : []
        )
    }

    private func currentOptionLabel(_ option: ACPConfigOption) -> String {
        option.options.first(where: { $0.value == option.currentValue })?.name ?? option.currentValue
    }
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
                    inputText: nil,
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
        .font(.title3)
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
        .font(.title3)
        .frame(width: 760, height: 740)
}
