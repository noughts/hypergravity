import AppKit
import SwiftUI

struct ConversationStorageView: View {
    let onStorageDidChange: @Sendable (Set<String>) async -> Void

    @State private var snapshot: ConversationStorageSnapshot?
    @State private var backupInfo: ConversationActionPreview?
    @State private var sortOrder: ConversationSortOrder = .size
    @State private var searchText = ""
    @State private var cleanFilter = ConversationCleanFilter()
    @State private var isCleanSectionExpanded = false
    @State private var isLoading = false
    @State private var isPreparingAction = false
    @State private var isExecutingAction = false
    @State private var pendingPreview: ConversationActionPreview?
    @State private var isShowingRestoreByIDSheet = false
    @State private var restoreByIDInput = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var reloadToken = 0

    private let autoLoad: Bool

    init(
        onStorageDidChange: @escaping @Sendable (Set<String>) async -> Void = { _ in },
        initialSnapshot: ConversationStorageSnapshot? = nil,
        initialBackupInfo: ConversationActionPreview? = nil,
        autoLoad: Bool = true
    ) {
        self.onStorageDidChange = onStorageDidChange
        _snapshot = State(initialValue: initialSnapshot)
        _backupInfo = State(initialValue: initialBackupInfo)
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
                    cleanCriteriaCard
                    searchAndSortBar
                    listContent
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .task(id: "\(sortOrder.rawValue)-\(reloadToken)") {
            guard autoLoad else { return }
            await reload()
        }
        .sheet(item: previewSheetBinding) { item in
            ConversationActionPreviewSheet(
                preview: item.preview,
                isExecuting: isExecutingAction,
                onCancel: {
                    guard !isExecutingAction else { return }
                    pendingPreview = nil
                },
                onConfirm: {
                    Task { await executeConfirmedPreview(item.preview) }
                }
            )
        }
        .sheet(isPresented: $isShowingRestoreByIDSheet) {
            RestoreBackupByIDSheet(
                conversationID: $restoreByIDInput,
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

    private var previewSheetBinding: Binding<IdentifiablePreview?> {
        Binding(
            get: { pendingPreview.map(IdentifiablePreview.init) },
            set: { newValue in
                if newValue == nil, !isExecutingAction {
                    pendingPreview = nil
                }
            }
        )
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
                reloadToken += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help("Reload Conversation Storage")
            .accessibilityLabel(Text("Reload Conversation Storage"))

            Menu {
                Button {
                    restoreByIDInput = ""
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

    // MARK: - Bulk Clean Criteria

    private var cleanCriteriaCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                isCleanSectionExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isCleanSectionExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label("Clean by Criteria", systemImage: "trash")
                        .font(.headline)
                    Spacer()
                    if cleanFilter.hasAnyCriteria {
                        Text("Filter Active")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isCleanSectionExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Specify one or more conditions. A dry-run preview is always shown before deleting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Older than")
                                .font(.body)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                TextField("e.g. 30d, 2w, 24h", text: $cleanFilter.olderThan)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 180)
                                ForEach(["7d", "30d", "90d"], id: \.self) { preset in
                                    Button(preset) {
                                        cleanFilter.olderThan = preset
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                        GridRow {
                            Text("Min size")
                                .font(.body)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                TextField("e.g. 50MB, 1GB", text: $cleanFilter.minSize)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 180)
                                ForEach(["10MB", "50MB", "100MB"], id: \.self) { preset in
                                    Button(preset) {
                                        cleanFilter.minSize = preset
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                        GridRow {
                            Text("Keep recent")
                                .font(.body)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Stepper(
                                    value: $cleanFilter.keepRecent,
                                    in: 0...500
                                ) {
                                    Text("\(cleanFilter.keepRecent)")
                                        .font(.body)
                                        .monospacedDigit()
                                }
                                .fixedSize()
                                Text("Always keep the most recently modified conversations")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    HStack {
                        if cleanFilter.hasAnyCriteria {
                            Button("Reset") {
                                cleanFilter = ConversationCleanFilter()
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBusy)
                        }
                        Spacer()
                        Button {
                            Task { await requestPreview(.clean(filter: cleanFilter, ids: [])) }
                        } label: {
                            Label("Preview Clean...", systemImage: "eye")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!cleanFilter.hasAnyCriteria || isBusy)
                    }
                }
                .padding(.top, 4)
            }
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
        } else if filteredConversations.isEmpty {
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(filteredConversations.enumerated()), id: \.element.id) { index, item in
                    conversationRow(item)
                    if index < filteredConversations.count - 1 {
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

    private func conversationRow(_ item: SavedConversationItem) -> some View {
        let hasBackup = backupIds.contains(item.id.lowercased())
        return HStack(alignment: .center, spacing: 12) {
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
                        await requestPreview(.clean(filter: ConversationCleanFilter(), ids: [item.id]))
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
                            await requestPreview(.clean(filter: ConversationCleanFilter(), ids: [item.id]))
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

    private func reload() async {
        isLoading = true
        defer { isLoading = false }

        guard let agyPath = try? resolveDefaultAgyExecutablePath() else {
            errorMessage = ConversationStorageError.executableNotFound.localizedDescription
            return
        }

        do {
            async let fetchedSnapshot = fetchConversationStorage(executablePath: agyPath, sort: sortOrder)
            async let fetchedBackupInfo = fetchPrecompactBackupInfo(executablePath: agyPath)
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

        guard let agyPath = try? resolveDefaultAgyExecutablePath() else {
            errorMessage = ConversationStorageError.executableNotFound.localizedDescription
            return
        }

        do {
            let preview = try await previewConversationStorageAction(action, executablePath: agyPath)
            pendingPreview = preview
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeConfirmedPreview(_ preview: ConversationActionPreview) async {
        isExecutingAction = true
        defer { isExecutingAction = false }

        guard let agyPath = try? resolveDefaultAgyExecutablePath() else {
            errorMessage = ConversationStorageError.executableNotFound.localizedDescription
            pendingPreview = nil
            return
        }

        do {
            let result = try await executeConversationStorageAction(preview.action, executablePath: agyPath)
            pendingPreview = nil
            statusMessage = result.output.isEmpty ? String(localized: "Completed successfully.") : result.output
            errorMessage = nil

            let deletedIds: Set<String>
            if case .clean(_, let explicitIds) = preview.action {
                deletedIds = Set(preview.items.map(\.id)).union(explicitIds)
            } else {
                deletedIds = []
            }

            await reload()
            await onStorageDidChange(deletedIds)
        } catch {
            pendingPreview = nil
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Preview Confirmation Sheet

private struct IdentifiablePreview: Identifiable {
    let id = UUID()
    let preview: ConversationActionPreview
}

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
                                        if item.title.isEmpty || item.title == "(untitled)" {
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
                if preview.action.isDestructive {
                    Button(confirmButtonTitle, role: .destructive, action: onConfirm)
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!preview.hasMatches || isExecuting)
                } else {
                    Button(confirmButtonTitle, action: onConfirm)
                        .buttonStyle(.borderedProminent)
                        .disabled(!preview.hasMatches || isExecuting)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

private struct RestoreBackupByIDSheet: View {
    @Binding var conversationID: String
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
        autoLoad: false
    )
    .frame(width: 860, height: 640)
}

#Preview("Clean Dry-Run Confirmation") {
    ConversationActionPreviewSheet(
        preview: ConversationActionPreview(
            action: .clean(filter: ConversationCleanFilter(olderThan: "30d", minSize: "10MB", keepRecent: 5), ids: []),
            summaryLine: "Matched 2 conversation(s) to delete (22.5 MB on disk):",
            matchedCount: 2,
            matchedSizeText: "22.5 MB",
            items: [
                ConversationActionPreviewItem(
                    id: "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6",
                    sizeText: "12.5 MB",
                    modifiedText: "2026-12-10",
                    role: "main",
                    title: "ACPとagyのセッションアーカイブ"
                ),
                ConversationActionPreviewItem(
                    id: "f6865158-a9c9-4797-9b47-32cd0b22fa4e",
                    sizeText: "10.0 MB",
                    modifiedText: "2026-12-10",
                    role: "main",
                    title: "SwiftUI OnScrollGeometryChange Warning Fix"
                )
            ],
            notes: [],
            rawOutput: "",
            hasMatches: true
        ),
        isExecuting: false,
        onCancel: {},
        onConfirm: {}
    )
}
