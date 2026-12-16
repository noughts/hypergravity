import AppKit
import SwiftUI

struct ConversationStorageView: View {
    let activeSessions: [ACPSessionSummary]
    let archivedSessions: [ACPSessionSummary]
    let onStorageDidChange: @Sendable (Set<String>) async -> Void

    @State private var plan: UnusedCleanupPlan?
    @State private var includeDirtyWorktrees = false
    @State private var isLoading = false
    @State private var isDeleting = false
    @State private var isConfirmingDelete = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private let autoLoad: Bool

    init(
        activeSessions: [ACPSessionSummary] = [],
        archivedSessions: [ACPSessionSummary] = [],
        onStorageDidChange: @escaping @Sendable (Set<String>) async -> Void = { _ in },
        initialPlan: UnusedCleanupPlan? = nil,
        initialIncludeDirtyWorktrees: Bool = false,
        initialStatusMessage: String? = nil,
        autoLoad: Bool = true
    ) {
        self.activeSessions = activeSessions
        self.archivedSessions = archivedSessions
        self.onStorageDidChange = onStorageDidChange
        _plan = State(initialValue: initialPlan)
        _includeDirtyWorktrees = State(initialValue: initialIncludeDirtyWorktrees)
        _statusMessage = State(initialValue: initialStatusMessage)
        self.autoLoad = autoLoad
    }

    private var isBusy: Bool {
        isLoading || isDeleting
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
                    content
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .task {
            guard autoLoad else { return }
            await reload()
        }
        .confirmationDialog(
            "Delete Selected Unused Data?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let plan else { return }
                Task { await executeCleanup(plan) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let plan {
                Text(confirmationMessage(for: plan))
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Storage")
                    .font(.largeTitle.weight(.bold))

                Text("Unused worktrees in \(abbreviateHomePath(defaultWorktreesBaseDirectory())) and archived sessions.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                revealWorktreesFolder()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Reveal Worktrees Folder in Finder")

            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh")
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
                .padding(.top, 1)

            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading && plan == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Scanning unused worktrees and archived sessions...")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 64)
        } else if let plan {
            if plan.isEmpty {
                ContentUnavailableView(
                    "All Clean",
                    systemImage: "checkmark.circle",
                    description: Text("No unused worktrees or archived sessions were found.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                summaryCard(for: plan)

                if !plan.worktrees.isEmpty {
                    worktreesSection(for: plan)
                }

                if !plan.archivedSessions.isEmpty {
                    archivedSessionsSection(for: plan)
                }
            }
        }
    }

    // MARK: - Summary Card

    private func summaryCard(for plan: UnusedCleanupPlan) -> some View {
        let selectedWorktreeCount = plan.selectedWorktreeCount(includeDirty: includeDirtyWorktrees)
        let selectedWorktreeBytes = plan.selectedWorktreeBytes(includeDirty: includeDirtyWorktrees)
        let dirtyCount = plan.dirtyWorktreeCount
        let dirtyBytes = plan.dirtyWorktreeBytes
        let hasDeletable = plan.hasDeletableTargets(includeDirty: includeDirtyWorktrees)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reclaimable Storage")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if !plan.worktrees.isEmpty {
                        Text(formatStorageByteCount(selectedWorktreeBytes))
                            .font(.largeTitle.weight(.bold))
                            .monospacedDigit()
                    } else {
                        Text("\(plan.archivedSessions.count) archived sessions")
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                    }

                    Text(selectionSummaryText(plan: plan, selectedWorktreeCount: selectedWorktreeCount))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if dirtyCount > 0 && !includeDirtyWorktrees {
                        Text("\(dirtyCount) with uncommitted changes (\(formatStorageByteCount(dirtyBytes))) will be skipped")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .monospacedDigit()
                    }
                }

                Spacer(minLength: 12)

                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    if isDeleting {
                        Label("Deleting...", systemImage: "trash")
                    } else {
                        Label("Delete Unused Data", systemImage: "trash")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(isBusy || !hasDeletable)
            }

            if dirtyCount > 0 {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $includeDirtyWorktrees) {
                        Text("Include worktrees with uncommitted changes (\(dirtyCount) · \(formatStorageByteCount(dirtyBytes)))")
                            .font(.callout)
                            .monospacedDigit()
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isBusy)

                    if includeDirtyWorktrees {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            Text("Uncommitted changes and untracked files in those worktrees will be permanently lost.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    // MARK: - Sections

    private func sectionCard<Item: Identifiable, Row: View>(
        title: LocalizedStringKey,
        trailing: String,
        items: [Item],
        @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        let lastId = items.last?.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.headline)
                    .monospacedDigit()

                Spacer()

                Text(trailing)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    row(item)
                    if item.id != lastId {
                        Divider()
                            .padding(.leading, 14)
                    }
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )
        }
    }

    private func worktreesSection(for plan: UnusedCleanupPlan) -> some View {
        sectionCard(
            title: "Unused Worktrees (\(plan.worktrees.count))",
            trailing: formatStorageByteCount(plan.totalWorktreeBytes),
            items: plan.worktrees,
            row: worktreeRow
        )
    }

    private func worktreeRow(_ worktree: ManagedWorktreeCandidate) -> some View {
        let willSkip = worktree.status.requiresForceRemoval && !includeDirtyWorktrees

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(worktree.repositorySlug.isEmpty ? worktree.worktreeName : "\(worktree.repositorySlug)/\(worktree.worktreeName)")
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    badge(worktree.reason == .archivedSession ? "Archived" : "Unused")

                    if worktree.status == .dirty {
                        badge("Uncommitted changes", tint: .orange)
                    } else if worktree.status == .invalid {
                        badge("Invalid", tint: .orange)
                    }
                }

                if let branch = worktree.branchName, !branch.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2)
                        Text(branch)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 12)

            Text(formatStorageByteCount(worktree.sizeBytes))
                .font(.body.weight(.medium))
                .foregroundStyle(willSkip ? .secondary : .primary)
                .monospacedDigit()

            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path)
            } label: {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .opacity(willSkip ? 0.5 : 1)
    }

    // MARK: - Archived Sessions Section

    private func archivedSessionsSection(for plan: UnusedCleanupPlan) -> some View {
        sectionCard(
            title: "Archived Sessions",
            trailing: "\(plan.archivedSessions.count)",
            items: plan.archivedSessions,
            row: archivedSessionRow
        )
    }

    private func archivedSessionRow(_ item: UnusedSessionCleanupItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.isUntitled ? String(localized: "Untitled session") : item.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(item.isUntitled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let modifiedText = item.modifiedText {
                    Text(modifiedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 12)

            if let sizeText = item.sizeText {
                Text(sizeText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func badge(_ label: LocalizedStringKey, tint: Color? = nil) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (tint ?? Color.primary).opacity(tint == nil ? 0.08 : 0.12),
                in: Capsule()
            )
    }

    // MARK: - Text Helpers

    private func selectionSummaryText(plan: UnusedCleanupPlan, selectedWorktreeCount: Int) -> String {
        var parts: [String] = []
        if !plan.worktrees.isEmpty {
            parts.append(String(localized: "\(selectedWorktreeCount) of \(plan.worktrees.count) unused worktrees"))
        }
        if plan.archivedSessions.count == 1 {
            parts.append(String(localized: "1 archived session"))
        } else if plan.archivedSessions.count > 1 {
            parts.append(String(localized: "\(plan.archivedSessions.count) archived sessions"))
        }
        return parts.joined(separator: " · ")
    }

    private func confirmationMessage(for plan: UnusedCleanupPlan) -> String {
        let worktreeCount = plan.selectedWorktreeCount(includeDirty: includeDirtyWorktrees)
        let worktreeBytes = plan.selectedWorktreeBytes(includeDirty: includeDirtyWorktrees)
        var lines: [String] = []

        var targetParts: [String] = []
        if worktreeCount == 1 {
            targetParts.append(String(localized: "1 unused worktree (\(formatStorageByteCount(worktreeBytes)))"))
        } else if worktreeCount > 1 {
            targetParts.append(String(localized: "\(worktreeCount) unused worktrees (\(formatStorageByteCount(worktreeBytes)))"))
        }
        if plan.archivedSessions.count == 1 {
            targetParts.append(String(localized: "1 archived session"))
        } else if plan.archivedSessions.count > 1 {
            targetParts.append(String(localized: "\(plan.archivedSessions.count) archived sessions"))
        }

        if targetParts.count == 2 {
            lines.append(String(localized: "This will permanently delete \(targetParts[0]) and \(targetParts[1])."))
        } else if let onlyTarget = targetParts.first {
            lines.append(String(localized: "This will permanently delete \(onlyTarget)."))
        }
        if includeDirtyWorktrees && plan.dirtyWorktreeCount > 0 {
            lines.append(String(localized: "Uncommitted changes and untracked files in those worktrees will be permanently lost."))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Actions

    private func revealWorktreesFolder() {
        let baseDirectory = defaultWorktreesBaseDirectory()
        let url = URL(fileURLWithPath: baseDirectory, isDirectory: true)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
        } else {
            let parent = url.deletingLastPathComponent()
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: parent.path)
        }
    }

    private func reload(excludingArchivedSessionIds excludedIds: Set<String> = []) async {
        isLoading = true
        defer { isLoading = false }

        let remainingArchivedSessions = excludedIds.isEmpty
            ? archivedSessions
            : archivedSessions.filter { !excludedIds.contains($0.sessionId) }

        async let worktreesTask = inspectUnusedManagedWorktrees(
            activeSessionCwds: activeSessions.map(\.cwd),
            archivedSessionCwds: remainingArchivedSessions.map(\.cwd)
        )

        let snapshot: ConversationStorageSnapshot?
        if !remainingArchivedSessions.isEmpty, let agyPath = try? resolveDefaultAgyExecutablePath() {
            snapshot = try? await fetchConversationStorage(executablePath: agyPath)
        } else {
            snapshot = nil
        }

        let sessionItems = buildUnusedSessionCleanupItems(
            archivedSessions: remainingArchivedSessions,
            snapshot: snapshot
        )
        let worktrees = await worktreesTask

        plan = UnusedCleanupPlan(
            archivedSessions: sessionItems,
            worktrees: worktrees
        )
        if worktrees.allSatisfy({ !$0.status.requiresForceRemoval }) {
            includeDirtyWorktrees = false
        }
        errorMessage = nil
    }

    private func executeCleanup(_ plan: UnusedCleanupPlan) async {
        isDeleting = true
        defer { isDeleting = false }

        do {
            let diskSessionIds = plan.archivedSessions.filter(\.existsOnDisk).map(\.id)
            var reclaimedSizeText: String?

            if !diskSessionIds.isEmpty {
                let agyPath = try resolveDefaultAgyExecutablePath()
                reclaimedSizeText = try await deleteArchivedConversations(
                    ids: diskSessionIds,
                    executablePath: agyPath
                )
            }

            let worktreeSummary = await removeManagedWorktrees(
                plan.worktrees,
                includeDirty: includeDirtyWorktrees
            )

            statusMessage = formatUnusedCleanupSummary(
                deletedSessionCount: plan.archivedSessions.count,
                reclaimedSizeText: reclaimedSizeText,
                worktreeSummary: worktreeSummary
            )
            errorMessage = nil

            let deletedIds = Set(plan.archivedSessions.map(\.id))
            async let syncTask: Void = onStorageDidChange(deletedIds)
            async let reloadTask: Void = reload(excludingArchivedSessionIds: deletedIds)
            _ = await (syncTask, reloadTask)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Previews

#Preview("Storage - Unused Worktrees & Archived Sessions") {
    ConversationStorageView(
        initialPlan: UnusedCleanupPlan(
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
                    title: "",
                    sizeText: "416.0 KB",
                    modifiedText: "2026-12-08 23:33",
                    existsOnDisk: true
                )
            ],
            worktrees: [
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/wanderland/misty-ridge-5678",
                    repositorySlug: "wanderland",
                    worktreeName: "misty-ridge-5678",
                    branchName: "hypergravity/misty-ridge-5678",
                    mainRepositoryRoot: "/Users/example/src/wanderland",
                    status: .dirty,
                    reason: .orphaned,
                    sizeBytes: 3_420_000_000
                ),
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/hypergravity/calm-cedar-1234",
                    repositorySlug: "hypergravity",
                    worktreeName: "calm-cedar-1234",
                    branchName: "hypergravity/calm-cedar-1234",
                    mainRepositoryRoot: "/Users/example/src/hypergravity",
                    status: .clean,
                    reason: .archivedSession,
                    sizeBytes: 1_840_000_000
                ),
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/hypergravity/brisk-summit-9910",
                    repositorySlug: "hypergravity",
                    worktreeName: "brisk-summit-9910",
                    branchName: "hypergravity/brisk-summit-9910",
                    mainRepositoryRoot: "/Users/example/src/hypergravity",
                    status: .clean,
                    reason: .orphaned,
                    sizeBytes: 620_000_000
                )
            ]
        ),
        autoLoad: false
    )
    .frame(width: 900, height: 680)
}

#Preview("Storage - Include Dirty Checked") {
    ConversationStorageView(
        initialPlan: UnusedCleanupPlan(
            archivedSessions: [],
            worktrees: [
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/wanderland/misty-ridge-5678",
                    repositorySlug: "wanderland",
                    worktreeName: "misty-ridge-5678",
                    branchName: "hypergravity/misty-ridge-5678",
                    mainRepositoryRoot: "/Users/example/src/wanderland",
                    status: .dirty,
                    reason: .orphaned,
                    sizeBytes: 3_420_000_000
                ),
                ManagedWorktreeCandidate(
                    path: "/Users/example/.hypergravity/worktrees/hypergravity/calm-cedar-1234",
                    repositorySlug: "hypergravity",
                    worktreeName: "calm-cedar-1234",
                    branchName: "hypergravity/calm-cedar-1234",
                    mainRepositoryRoot: "/Users/example/src/hypergravity",
                    status: .clean,
                    reason: .archivedSession,
                    sizeBytes: 1_840_000_000
                )
            ]
        ),
        initialIncludeDirtyWorktrees: true,
        autoLoad: false
    )
    .frame(width: 900, height: 560)
}

#Preview("Storage - All Clean") {
    ConversationStorageView(
        initialPlan: UnusedCleanupPlan(archivedSessions: [], worktrees: []),
        initialStatusMessage: formatUnusedCleanupSummary(
            deletedSessionCount: 2,
            reclaimedSizeText: "12.9 MB",
            worktreeSummary: WorktreeRemovalSummary(
                removedCount: 3,
                removedBytes: 5_880_000_000,
                skippedDirtyCount: 0,
                failedCount: 0
            )
        ),
        autoLoad: false
    )
    .frame(width: 900, height: 520)
}
