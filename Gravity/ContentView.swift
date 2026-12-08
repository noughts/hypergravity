import SwiftUI

struct ContentView: View {
    @Bindable var store: GravityStore
    @FocusState private var isComposerFocused: Bool

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail
        }
        .task {
            await store.connect()
            isComposerFocused = true
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    Task { await store.createNewSession() }
                } label: {
                    Label("New Conversation", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!isReady)

                Button {
                    store.chooseWorkspaceFolder()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(URL(fileURLWithPath: store.selectedWorkspacePath).lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(store.selectedWorkspacePath)
            }
            .padding(12)

            Divider()

            List(selection: Binding(
                get: { store.activeSession?.sessionId },
                set: { selectedId in
                    guard let selectedId,
                          let summary = store.sessions.first(where: { $0.sessionId == selectedId }) else {
                        return
                    }
                    Task { await store.selectSession(summary) }
                }
            )) {
                Section("Conversations") {
                    ForEach(store.sessions) { session in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.displayTitle)
                                .font(.callout)
                                .lineLimit(1)
                            if !session.cwd.isEmpty {
                                Text(session.folderName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(session.sessionId)
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await store.deleteSession(session) }
                            } label: {
                                Label("Delete Conversation", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            connectionFooter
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

    private var connectionFooter: some View {
        HStack(spacing: 6) {
            switch store.connectionState {
            case .connecting:
                ProgressView()
                    .controlSize(.small)
                Text("Connecting to agy...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .ready(_, let version):
                Circle()
                    .fill(.green)
                    .frame(width: 7, height: 7)
                Text(version.isEmpty ? "agy connected" : "agy \(version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed:
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                Text("Disconnected")
                    .font(.caption)
                    .foregroundStyle(.red)
                Spacer()
                Button("Retry") {
                    Task { await store.connect() }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            if case .failed(let message) = store.connectionState {
                connectionErrorView(message: message)
            } else if let session = store.activeSession {
                sessionHeader(session: session)
                Divider()
                timelineView(session: session)
                if !session.pendingPermissions.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(session.pendingPermissions) { request in
                            PermissionRequestCardView(request: request) { optionId in
                                store.respondToPermission(request, optionId: optionId)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                Divider()
                composerArea(session: session)
            } else {
                ProgressView("Starting Antigravity CLI...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func sessionHeader(session: SessionState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(session.cwd)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if let usage = session.usage, usage.size > 0 {
                Text(formatTokenUsage(usage))
                    .font(.caption.monospacedDigit())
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
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.timeline.isEmpty {
                        emptyConversationPlaceholder(cwd: session.cwd)
                    } else {
                        ForEach(session.timeline) { item in
                            TimelineItemView(item: item)
                                .id(item.id)
                        }
                    }

                    if session.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Thinking...")
                                .font(.caption)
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
            .onChange(of: session.timeline.count) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
            .onChange(of: session.timeline.last) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
    }

    private func emptyConversationPlaceholder(cwd: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("Antigravity CLI")
                .font(.title3.weight(.semibold))
            Text("Working directory: \(cwd)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Type a prompt below or start with / for CLI commands.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    private func composerArea(session: SessionState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage = session.errorMessage {
                Text(errorMessage)
                    .font(.caption)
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
                                        .font(.caption.monospaced().weight(.semibold))
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.caption2)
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

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask Antigravity... (⏎ to send, ⇧⏎ for newline)", text: $store.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isComposerFocused)
                    .padding(10)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .onSubmit {
                        if !session.isRunning {
                            store.sendCurrentPrompt()
                        }
                    }

                if session.isRunning {
                    Button {
                        store.cancelActiveTurn()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 24))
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
                            .font(.system(size: 24))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                    .disabled(!canSend)
                    .accessibilityLabel("Send Prompt")
                    .help("Send Prompt")
                }
            }

            if !session.configOptions.isEmpty {
                HStack(spacing: 12) {
                    ForEach(session.configOptions) { option in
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
                                .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var isReady: Bool {
        if case .ready = store.connectionState { return true }
        return false
    }

    private var canSend: Bool {
        isReady && !store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func currentOptionLabel(_ option: ACPConfigOption) -> String {
        option.options.first(where: { $0.value == option.currentValue })?.name ?? option.currentValue
    }
}
