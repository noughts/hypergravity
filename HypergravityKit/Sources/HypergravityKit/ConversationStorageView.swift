import AppKit
import SwiftUI

struct ConversationStorageView: View {
    let activeSessions: [ACPSessionSummary]
    let archivedSessions: [ACPSessionSummary]
    let onStorageDidChange: @Sendable (Set<String>) async -> Void

    @State private var snapshot: ConversationStorageSnapshot?
    @State private var backupInfo: ConversationActionPreview?
    @State private var sortOrder: ConversationSortOrder = .size
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var isPreparingAction = false
    @State private var isExecutingAction = false
    @State private var pendingPreview: ConversationActionPreview?
    @State private var pendingUnusedCleanup: UnusedCleanupPlan?
    @State private var isShowingRestoreByIDSheet = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private let autoLoad: Bool

    init(
        activeSessions: [ACPSessionSummary] = [],
        archivedSessions: [ACPSessionSummary] = [],
        onStorageDidChange: @escaping @Sendable (Set<String>) async -> Void = { _ in },
        initialSnapshot: ConversationStorageSnapshot? = nil,
        initialBackupInfo: ConversationActionPreview? = nil,
        initialStatusMessage: String? = nil,
        autoLoad: Bool = true
    ) {
        self.activeSessions = activeSessions
        self.archivedSessions = archivedSessions
        self.onStorageDidChange = onStorageDidChange
        _snapshot = State(initialValue: initialSnapshot)
        _backupInfo = State(initialValue: initialBackupInfo)
        _statusMessage = State(initialValue: initialStatusMessage)
        self.autoLoad = autoLoad
    }

    private var isBusy: Bool {
        isLoading || isPreparingAction || isExecutingAction
    }

    private var backupIds: Set<String> {
        guard let backupInfo, backupInfo.hasMatches else { return [] }
        return extractConversationIDs(from: backupInfo.rawOutput)
    }

    private var filteredConversations: [SavedConversationItem] {
        guard let snapshot else { return [] }
        return filteredSavedConversations(snapshot.conversations, query: searchText)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if let errorMessage {
                        messageBanner(
                            text: errorMessage,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .red
                        ) {
                            self.errorMessage = nil
                        }
                    }
                    if let statusMessage {
                        messageBanner(
                            text: statusMessage,
                            systemImage: "checkmark.circle.fill",
                            tint: .green
                        ) {
                            self.statusMessage = nil
                        }
                    }
                    if let backupInfo, backupInfo.hasMatches {
                        backupBanner(backupInfo)
                    }
                    unusedCleanupCard
                    searchAndSortBar
                    listContent
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .task(id: sortOrder) {
            guard autoLoad else { return }
            await reload()
        }
        .sheet(item: $pendingPreview) { preview in
            ConversationActionPreviewSheet(
                preview: preview,
                isExecuting: isExecutingAction,
                onCancel: {
                    guard !isExecutingAction else { return }
                    pendingPreview = nil
                },
                onConfirm: {
                    Task { await executeConfirmedPreview(preview) }
                }
            )
            .interactiveDismissDisabled(isExecutingAction)
        }
        .sheet(item: $pendingUnusedCleanup) { plan in
            UnusedCleanupPreviewSheet(
                plan: plan,
                isExecuting: isExecutingAction,
                onCancel: {
                    guard !isExecutingAction else { return }
                    pendingUnusedCleanup = nil
                },
                onConfirm: { includeDirtyWorktrees in
                    Task {
                        await executeUnusedCleanup(plan, includeDirtyWorktrees: includeDirtyWorktrees)
                    }
                }
            )
            .interactiveDismissDisabled(isExecutingAction)
        }
        .sheet(isPresented: $isShowingRestoreByIDSheet) {
            RestoreBackupByIDSheet(
                isSubmitting: isPreparingAction,
                onCancel: {
                    isShowingRestoreByIDSheet = false
                },
                onPreview: { id in
                    isShowingRestoreByIDSheet = false
                    Task { await requestPreview(.undoCompact(ids: [id])) }
                }
            )
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Storage")
                    .font(.largeTitle.weight(.bold))

                if let snapshot {
                    Text("\(snapshot.totalCount) saved conversations · \(snapshot.totalSizeText)")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if isLoading {
                    Text("Loading saved conversations...")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if isPreparingAction {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                Task { await requestPreview(.compact(ids: [])) }
            } label: {
                Label("Compact Idle", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
            .help("Preview idle conversations eligible for compaction")

            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help("Reload Conversation Storage")
            .accessibilityLabel(Text("Reload Conversation Storage"))

            Menu {
                Button {
                    isShowingRestoreByIDSheet = true
                } label: {
                    Label("Restore Backup by ID", systemImage: "arrow.uturn.backward")
                }

                Divider()

                Button(role: .destructive) {
                    Task { await requestPreview(.deleteBackups(ids: [])) }
                } label: {
                    Label("Delete All Backups...", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(isBusy)
        }
    }

    // MARK: - Banners

    private func messageBanner(
        text: String,
        systemImage: String,
        tint: Color,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(12)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 1)
        )
    }

    private func backupBanner(_ info: ConversationActionPreview) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pre-compact Backups Available")
                    .font(.headline)
                Text(info.summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Delete Backups", role: .destructive) {
                Task { await requestPreview(.deleteBackups(ids: [])) }
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    // MARK: - Unused Sessions & Worktrees Cleanup

    private var unusedCleanupCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "trash")
                .font(.title3)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text("Clean Up Unused Sessions & Worktrees")
                    .font(.headline)
                Text("Delete archived sessions and worktrees no longer used by any active session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Button {
                Task { await prepareUnusedCleanup() }
            } label: {
                Text("Review & Clean Up...")
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
        .padding(14)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    // MARK: - Search & Sort

    private var searchAndSortBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search conversations", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.body)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )

            Picker("Sort", selection: $sortOrder) {
                Text("Largest").tag(ConversationSortOrder.size)
                Text("Oldest").tag(ConversationSortOrder.age)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            .disabled(isBusy)
        }
    }

    // MARK: - List Content

    @ViewBuilder
    private var listContent: some View {
        if snapshot == nil && isLoading {
            HStack {
                Spacer()
                ProgressView("Loading saved conversations...")
                Spacer()
            }
            .padding(.vertical, 48)
        } else if let snapshot, snapshot.conversations.isEmpty {
            ContentUnavailableView(
                "No Saved Conversations",
                systemImage: "internaldrive",
                description: Text("Saved agy conversations will appear here.")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            let conversations = filteredConversations
            let currentBackupIds = backupIds
            if conversations.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(conversations) { item in
                        conversationRow(item, hasBackup: currentBackupIds.contains(item.id.lowercased()))
                        if item.id != conversations.last?.id {
                            Divider()
                                .padding(.leading, 14)
                        }
                    }
                }
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
            }
        }
    }

    private func conversationRow(_ item: SavedConversationItem, hasBackup: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if item.isUntitled {
                        Text("Untitled")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(item.title)
                            .font(.headline)
                            .lineLimit(1)
                    }

                    statusBadge(item.status, isRunning: item.isRunning)

                    if hasBackup {
                        Text("Backup")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    Text(item.id)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    Text(item.modifiedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 8)

            Text(item.sizeText)
                .font(.body.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.primary)

            HStack(spacing: 4) {
                if hasBackup {
                    Button {
                        Task { await requestPreview(.undoCompact(ids: [item.id])) }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
                    .help("Restore from pre-compact backup")
                    .accessibilityLabel(Text("Restore Backup"))
                }

                Button {
                    Task { await requestPreview(.compact(ids: [item.id])) }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
                .buttonStyle(.borderless)
                .disabled(isBusy || item.isRunning)
                .help("Preview compact for this conversation")
                .accessibilityLabel(Text("Compact"))

                Button(role: .destructive) {
                    Task {
                        await requestPreview(.clean(ids: [item.id]))
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)
                .help("Preview delete for this conversation")
                .accessibilityLabel(Text("Delete"))

                Menu {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.id, forType: .string)
                    } label: {
                        Label("Copy ID", systemImage: "doc.on.doc")
                    }

                    Button {
                        Task { await requestPreview(.compact(ids: [item.id])) }
                    } label: {
                        Label("Compact", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .disabled(item.isRunning)

                    Button {
                        Task { await requestPreview(.undoCompact(ids: [item.id])) }
                    } label: {
                        Label("Restore Backup", systemImage: "arrow.uturn.backward")
                    }

                    Button(role: .destructive) {
                        Task { await requestPreview(.deleteBackups(ids: [item.id])) }
                    } label: {
                        Label("Delete Backup", systemImage: "archivebox")
                    }

                    Divider()

                    Button(role: .destructive) {
                        Task {
                            await requestPreview(.clean(ids: [item.id]))
                        }
                    } label: {
                        Label("Delete Conversation", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func statusBadge(_ status: String, isRunning: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isRunning ? Color.green : Color.secondary.opacity(0.6))
                .frame(width: 6, height: 6)
            Text(status)
                .font(.caption2.weight(.medium))
                .foregroundStyle(isRunning ? .primary : .secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            (isRunning ? Color.green : Color.primary).opacity(0.08),
            in: Capsule()
        )
    }

    // MARK: - Actions

    private func reload(agyPath: String? = nil) async {
        isLoading = true
        defer { isLoading = false }

        do {
            let executablePath = try agyPath ?? resolveDefaultAgyExecutablePath()
            async let fetchedSnapshot = fetchConversationStorage(executablePath: executablePath, sort: sortOrder)
            async let fetchedBackupInfo = fetchPrecompactBackupInfo(executablePath: executablePath)
            snapshot = try await fetchedSnapshot
            backupInfo = await fetchedBackupInfo
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func requestPreview(_ action: ConversationStorageAction) async {
        isPreparingAction = true
        errorMessage = nil
        defer { isPreparingAction = false }

        do {
            let agyPath = try resolveDefaultAgyExecutablePath()
            pendingPreview = try await previewConversationStorageAction(action, executablePath: agyPath)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeConfirmedPreview(_ preview: ConversationActionPreview) async {
        isExecutingAction = true
        defer { isExecutingAction = false }

        do {
            let agyPath = try resolveDefaultAgyExecutablePath()
            let result = try await executeConversationStorageAction(
                preview.action,
                previewItems: preview.items,
                executablePath: agyPath
            )
            pendingPreview = nil
            statusMessage = formatConversationActionResult(result)
            errorMessage = nil

            let deletedIds: Set<String>
            if case .clean(let explicitIds) = preview.action {
                deletedIds = Set(preview.items.map(\.id)).union(explicitIds)
            } else {
                deletedIds = []
            }

            async let reloadTask: Void = reload(agyPath: agyPath)
            async let syncTask: Void = onStorageDidChange(deletedIds)
            _ = await (reloadTask, syncTask)
        } catch {
            pendingPreview = nil
            errorMessage = error.localizedDescription
        }
    }

    private func prepareUnusedCleanup() async {
        isPreparingAction = true
        errorMessage = nil
        defer { isPreparingAction = false }

        do {
            async let worktreesTask = inspectUnusedManagedWorktrees(
                activeSessionCwds: activeSessions.map(\.cwd),
                archivedSessionCwds: archivedSessions.map(\.cwd)
            )

            let currentSnapshot: ConversationStorageSnapshot?
            if let snapshot {
                currentSnapshot = snapshot
            } else {
                let agyPath = try resolveDefaultAgyExecutablePath()
                let fetched = try await fetchConversationStorage(executablePath: agyPath, sort: sortOrder)
                self.snapshot = fetched
                currentSnapshot = fetched
            }

            let sessionItems = buildUnusedSessionCleanupItems(
                archivedSessions: archivedSessions,
                snapshot: currentSnapshot
            )
            let worktrees = await worktreesTask

            pendingUnusedCleanup = UnusedCleanupPlan(
                archivedSessions: sessionItems,
                worktrees: worktrees
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeUnusedCleanup(
        _ plan: UnusedCleanupPlan,
        includeDirtyWorktrees: Bool
    ) async {
        isExecutingAction = true
        defer { isExecutingAction = false }

        do {
            let agyPath = try resolveDefaultAgyExecutablePath()
            let diskSessionIds = plan.archivedSessions.filter(\.existsOnDisk).map(\.id)
            var reclaimedSizeText: String?

            if !diskSessionIds.isEmpty {
                let result = try await executeConversationStorageAction(
                    .clean(ids: diskSessionIds),
                    executablePath: agyPath
                )
                if case .deletedConversations(_, let sizeText, _, _) = result {
                    reclaimedSizeText = sizeText
                }
            }

            let worktreeSummary = await removeManagedWorktrees(
                plan.worktrees,
                includeDirty: includeDirtyWorktrees
            )

            pendingUnusedCleanup = nil
            statusMessage = formatUnusedCleanupSummary(
                deletedSessionCount: plan.archivedSessions.count,
                reclaimedSizeText: reclaimedSizeText,
                worktreeSummary: worktreeSummary
            )
            errorMessage = nil

            let deletedIds = Set(plan.archivedSessions.map(\.id))
            async let reloadTask: Void = reload(agyPath: agyPath)
            async let syncTask: Void = onStorageDidChange(deletedIds)
            _ = await (reloadTask, syncTask)
        } catch {
            pendingUnusedCleanup = nil
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Preview Confirmation Sheet

struct ConversationActionPreviewSheet: View {
    let preview: ConversationActionPreview
    let isExecuting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var titleText: LocalizedStringKey {
        switch preview.action {
        case .compact:
            return "Confirm Compact"
        case .undoCompact:
            return "Confirm Restore Backup"
        case .deleteBackups:
            return "Confirm Delete Backups"
        case .clean:
            return "Confirm Clean"
        }
    }

    private var confirmButtonTitle: LocalizedStringKey {
        switch preview.action {
        case .compact:
            return "Compact"
        case .undoCompact:
            return "Restore"
        case .deleteBackups:
            return "Delete Backups"
        case .clean:
            return "Delete"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: preview.action.isDestructive ? "exclamationmark.triangle.fill" : "arrow.down.right.and.arrow.up.left")
                    .font(.title2)
                    .foregroundStyle(preview.action.isDestructive ? .red : .accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.title2.weight(.semibold))
                    if !preview.summaryLine.isEmpty {
                        Text(preview.summaryLine)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !preview.items.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(preview.items.enumerated()), id: \.element.id) { index, item in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if item.isUntitled {
                                            Text("Untitled")
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        } else {
                                            Text(item.title)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                        }
                                        if let role = item.role, !role.isEmpty {
                                            Text(role)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.primary.opacity(0.08), in: Capsule())
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text(item.id)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("·")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                        Text(item.modifiedText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(item.sizeText)
                                    .font(.body.weight(.medium))
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            if index < preview.items.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
                .frame(maxHeight: 280)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
            } else if !preview.rawOutput.isEmpty {
                ScrollView {
                    Text(preview.rawOutput)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxHeight: 200)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }

            if !preview.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(preview.notes, id: \.self) { note in
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if preview.action.isDestructive && preview.hasMatches {
                Text("This can't be undone.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if isExecuting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Running agy...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .disabled(isExecuting)
                Button(confirmButtonTitle, role: preview.action.isDestructive ? .destructive : nil, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(preview.action.isDestructive ? .red : nil)
                    .disabled(!preview.hasMatches || isExecuting)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

private struct RestoreBackupByIDSheet: View {
    @State private var conversationID = ""
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onPreview: (String) -> Void

    private var trimmedID: String {
        conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore Backup by ID")
                .font(.title2.weight(.semibold))

            Text("Enter the conversation ID to restore from its pre-compact backup.")
                .font(.body)
                .foregroundStyle(.secondary)

            TextField("Conversation ID (UUID)", text: $conversationID)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .disabled(isSubmitting)
                Button("Preview Restore...") {
                    onPreview(trimmedID)
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedID.isEmpty || isSubmitting)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Unused Cleanup Confirmation Sheet

struct UnusedCleanupPreviewSheet: View {
    let plan: UnusedCleanupPlan
    let isExecuting: Bool
    let onCancel: () -> Void
    let onConfirm: (Bool) -> Void

    @State private var includeDirtyWorktrees = false

    private var selectedWorktreeCount: Int {
        plan.selectedWorktreeCount(includeDirty: includeDirtyWorktrees)
    }

    private var canDelete: Bool {
        plan.hasDeletableTargets(includeDirty: includeDirtyWorktrees)
    }

    var body: some View {
        let dirtyCount = plan.dirtyWorktreeCount
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: plan.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(plan.isEmpty ? .green : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean Up Unused Sessions & Worktrees")
                        .font(.title2.weight(.semibold))
                    if plan.isEmpty {
                        Text("No archived sessions or unused worktrees were found.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(plan.archivedSessions.count) archived sessions · \(selectedWorktreeCount) of \(plan.worktrees.count) unused worktrees will be deleted")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }

            if !plan.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !plan.archivedSessions.isEmpty {
                            archivedSessionsSection
                        }
                        if !plan.worktrees.isEmpty {
                            worktreesSection
                        }
                    }
                }
                .frame(minHeight: 280, idealHeight: 360, maxHeight: 440)
            }

            if dirtyCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $includeDirtyWorktrees) {
                        Text("Force delete worktrees with uncommitted changes (\(dirtyCount))")
                            .font(.body)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isExecuting)

                    if includeDirtyWorktrees {
                        Text("Uncommitted changes and untracked files in those worktrees will be permanently lost.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }

            if canDelete {
                Text("This can't be undone.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if isExecuting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Cleaning up...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if plan.isEmpty {
                    Button("Close", role: .cancel, action: onCancel)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .disabled(isExecuting)
                    Button("Delete", role: .destructive) {
                        onConfirm(includeDirtyWorktrees)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(!canDelete || isExecuting)
                }
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func cleanupSection<Item: Identifiable, Row: View>(
        title: LocalizedStringKey,
        items: [Item],
        @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .monospacedDigit()

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(item)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    if index < items.count - 1 {
                        Divider()
                    }
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
        }
    }

    private var archivedSessionsSection: some View {
        cleanupSection(
            title: "Archived Sessions (\(plan.archivedSessions.count))",
            items: plan.archivedSessions
        ) { item in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if item.isUntitled {
                        Text("Untitled")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(item.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(item.id)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let modified = item.modifiedText, !modified.isEmpty {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text(modified)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                Spacer(minLength: 8)
                if let size = item.sizeText {
                    Text(size)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                }
            }
        }
    }

    private var worktreesSection: some View {
        cleanupSection(
            title: "Unused Worktrees (\(plan.worktrees.count))",
            items: plan.worktrees
        ) { worktree in
            let willSkip = worktree.status.requiresForceRemoval && !includeDirtyWorktrees
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(worktree.repositorySlug.isEmpty ? worktree.worktreeName : "\(worktree.repositorySlug)/\(worktree.worktreeName)")
                            .font(.body.weight(.medium))
                            .lineLimit(1)

                        worktreeBadge(worktree.reason == .archivedSession ? "Archived" : "Unused")

                        if worktree.status == .dirty {
                            worktreeBadge("Uncommitted changes", tint: .orange)
                        } else if worktree.status == .invalid {
                            worktreeBadge("Invalid", tint: .orange)
                        }
                    }

                    if let branch = worktree.branchName, !branch.isEmpty {
                        Text(branch)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if willSkip {
                    Text("Skip")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .opacity(willSkip ? 0.55 : 1)
        }
    }

    private func worktreeBadge(_ label: LocalizedStringKey, tint: Color? = nil) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                (tint.map { $0.opacity(0.14) } ?? Color.primary.opacity(0.08)),
                in: Capsule()
            )
    }
}

// MARK: - Previews

#Preview("Conversation Storage") {
    ConversationStorageView(
        initialSnapshot: ConversationStorageSnapshot(
            totalCount: 3,
            totalSizeText: "36.0 MB",
            conversations: [
                SavedConversationItem(
                    id: "b6870b3b-0222-421b-9cc6-b15e5ad81786",
                    sizeText: "13.5 MB",
                    modifiedText: "2026-12-11 02:37",
                    status: "running",
                    title: "Agy Projects GUI Wrapper"
                ),
                SavedConversationItem(
                    id: "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6",
                    sizeText: "12.5 MB",
                    modifiedText: "2026-12-10 05:40",
                    status: "idle",
                    title: "ACPとagyのセッションアーカイブ"
                ),
                SavedConversationItem(
                    id: "7276771e-85bb-4ed1-85e3-1cb9ba5bda34",
                    sizeText: "416.0 KB",
                    modifiedText: "2026-12-08 23:33",
                    status: "idle",
                    title: "(untitled)"
                )
            ]
        ),
        initialBackupInfo: ConversationActionPreview(
            action: .deleteBackups(ids: []),
            summaryLine: "Found 1 pre-compact backup (12.5 MB on disk):",
            matchedCount: 1,
            matchedSizeText: "12.5 MB",
            items: [],
            notes: [],
            rawOutput: "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6",
            hasMatches: true
        ),
        initialStatusMessage: formatConversationActionResult(
            .deletedConversations(
                count: 1,
                reclaimedSizeText: "7.9 MB",
                singleTitle: "token/sec表示されない原因の調査",
                notes: []
            )
        ),
        autoLoad: false
    )
    .frame(width: 860, height: 640)
}

#Preview("Unused Cleanup Confirmation") {
    UnusedCleanupPreviewSheet(
        plan: UnusedCleanupPlan(
            archivedSessions: [
                UnusedSessionCleanupItem(
                    id: "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6",
                    title: "ACPとagyのセッションアーカイブ",
                    sizeText: "12.5 MB",
                    modifiedText: "2026-12-10 05:40",
                    existsOnDisk: true
                ),
                UnusedSessionCleanupItem(
                    id: "f6865158-a9c9-4797-9b47-32cd0b22fa4e",
                    title: "SwiftUI OnScrollGeometryChange Warning Fix",
                    sizeText: "10.0 MB",
                    modifiedText: "2026-12-10 01:20",
                    existsOnDisk: true
                )
            ],
            worktrees: [
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/hypergravity/calm-cedar-1234",
                    repositorySlug: "hypergravity",
                    worktreeName: "calm-cedar-1234",
                    branchName: "hypergravity/calm-cedar-1234",
                    mainRepositoryRoot: "/Users/example/hypergravity",
                    status: .clean,
                    reason: .archivedSession
                ),
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/hypergravity/misty-ridge-5678",
                    repositorySlug: "hypergravity",
                    worktreeName: "misty-ridge-5678",
                    branchName: "hypergravity/misty-ridge-5678",
                    mainRepositoryRoot: "/Users/example/hypergravity",
                    status: .dirty,
                    reason: .orphaned
                )
            ]
        ),
        isExecuting: false,
        onCancel: {},
        onConfirm: { _ in }
    )
}
