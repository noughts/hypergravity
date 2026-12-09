import AppKit
import SwiftUI

struct SessionRailView: View {
    let session: SessionState
    let repositoryName: String?
    let skipPermissionPrompts: Bool
    let onSelectConfigOption: (String, String) -> Void

    @State private var copiedSessionId = false
    @State private var isCommandsExpanded = false

    private var displayedConfigOptions: [ACPConfigOption] {
        visibleConfigOptions(session.configOptions, skipPermissionPrompts: skipPermissionPrompts)
    }

    private var workspaceDisplayName: String {
        if let repositoryName, !repositoryName.isEmpty {
            return repositoryName
        }
        let folder = URL(fileURLWithPath: session.cwd).lastPathComponent
        return folder.isEmpty ? session.cwd : folder
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                environmentSection

                Divider()

                SessionContextSection(usage: session.usage)

                Divider()

                SessionChangesSection(
                    diffs: completedToolDiffs(from: session.timeline),
                    cwd: session.cwd
                )

                Divider()

                sessionMetadataSection
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Environment

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Environment")

            VStack(alignment: .leading, spacing: 8) {
                railRow(systemImage: "laptopcomputer") {
                    Text(workspaceDisplayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                railRow(systemImage: "folder") {
                    Text(abbreviateHomePath(session.cwd))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(session.cwd)
                .contextMenu {
                    Button("Copy Path") {
                        copyToPasteboard(session.cwd)
                    }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd)
                    }
                }

                if let branch = session.gitBranch {
                    railRow(systemImage: "arrow.triangle.branch") {
                        Text(branch)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if session.isWorktree {
                            Text("Worktree")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                    .help(
                        session.isWorktree
                            ? LocalizedStringKey("Git worktree branch: \(branch)")
                            : LocalizedStringKey("Git branch: \(branch)")
                    )
                }

                ForEach(session.additionalDirectories, id: \.self) { directory in
                    railRow(systemImage: "folder.badge.plus") {
                        Text(abbreviateHomePath(directory))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(directory)
                    .contextMenu {
                        Button("Copy Path") {
                            copyToPasteboard(directory)
                        }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Session Metadata (ACP)

    private var sessionMetadataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Session")

            VStack(alignment: .leading, spacing: 8) {
                ForEach(displayedConfigOptions) { option in
                    ConfigOptionRow(option: option) { value in
                        onSelectConfigOption(option.id, value)
                    }
                }

                if let updatedAt = session.updatedAt, let date = parseISO8601Date(updatedAt) {
                    railRow(systemImage: "clock") {
                        Text("Updated")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(date, format: .relative(presentation: .named))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(date.formatted(date: .abbreviated, time: .shortened))
                    }
                }

                if !session.availableCommands.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            isCommandsExpanded.toggle()
                        } label: {
                            railRow(systemImage: "command") {
                                Text("Commands")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 8)
                                Text("\(session.availableCommands.count)")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: isCommandsExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isCommandsExpanded {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(session.availableCommands) { command in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("/\(command.name)")
                                            .font(.subheadline.monospaced().weight(.medium))
                                        if !command.description.isEmpty {
                                            Text(command.description)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 24)
                            .padding(.top, 2)
                        }
                    }
                }

                railRow(systemImage: "number") {
                    Text("Session ID")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        copyToPasteboard(session.sessionId)
                        copiedSessionId = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedSessionId = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(session.sessionId)
                                .font(.subheadline.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 110, alignment: .trailing)
                            Image(systemName: copiedSessionId ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(copiedSessionId ? .green : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(session.sessionId)
                    .accessibilityLabel("Copy Session ID")
                }
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func railRow<Content: View>(
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            content()
        }
    }

}

struct ConfigOptionRow: View {
    let option: ACPConfigOption
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: configOptionIcon(for: option))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            Text(option.name)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if option.options.isEmpty {
                Text(currentConfigOptionLabel(option))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Menu {
                    ForEach(option.options) { choice in
                        Button {
                            onSelect(choice.value)
                        } label: {
                            if choice.value == option.currentValue {
                                Label(choice.name, systemImage: "checkmark")
                            } else {
                                Text(choice.name)
                            }
                        }
                    }
                } label: {
                    Text(currentConfigOptionLabel(option))
                        .font(.callout)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }
}

nonisolated func configOptionIcon(for option: ACPConfigOption) -> String {
    switch option.category ?? option.id {
    case "model": return "cpu"
    case "thought_level": return "brain"
    case "mode": return "slider.horizontal.3"
    case "speed": return "bolt"
    default: return "gearshape"
    }
}

nonisolated func currentConfigOptionLabel(_ option: ACPConfigOption) -> String {
    option.options.first(where: { $0.value == option.currentValue })?.name ?? option.currentValue
}

// MARK: - Context Section

private struct SessionContextSection: View {
    let usage: ACPUsage?
    @Environment(\.locale) private var locale

    private var hasUsage: Bool {
        if let usage, usage.size > 0 { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Context")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let usage, usage.size > 0 {
                    let fraction = usageFraction(usage)
                    Text("\(usagePercent(usage))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ContextUsageBar(fraction: fraction)
                } else {
                    Text("—")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }

            if let usage, usage.size > 0 {
                HStack(spacing: 8) {
                    Text("\(formatTokenCountPair(usage)) tokens")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if let cost = usage.cost {
                        Text(formatSessionCost(cost, locale: locale))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No context usage reported yet")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct ContextUsageBar: View {
    let fraction: Double

    private var barColor: Color {
        if fraction >= 0.9 { return .red }
        if fraction >= 0.75 { return .orange }
        return .accentColor
    }

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.12))
            GeometryReader { proxy in
                Capsule()
                    .fill(barColor)
                    .frame(width: clamped > 0 ? max(proxy.size.width * clamped, 4) : 0)
            }
        }
        .frame(width: 44, height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: - Changes Section

private struct SessionChangesSection: View {
    let diffs: [ACPFileDiff]
    let cwd: String

    @State private var isExpanded = true

    var body: some View {
        let summary = summarizeSessionChanges(from: diffs)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Changes")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !summary.isEmpty {
                    Text("\(summary.files.count) files")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if summary.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "plus.forwardslash.minus")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .frame(width: 16, alignment: .center)
                    Text("No file changes yet")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.forwardslash.minus")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .center)
                        DiffCountsLabel(
                            added: summary.totalAddedLines,
                            removed: summary.totalRemovedLines,
                            showZero: true
                        )
                        Spacer(minLength: 4)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.files) { file in
                            HStack(spacing: 6) {
                                Image(systemName: file.isNewFile ? "doc.badge.plus" : "doc.text")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, alignment: .center)
                                Text(displayFileLabel(for: file, among: summary.files, cwd: cwd))
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 6)
                                DiffCountsLabel(
                                    added: file.addedLines,
                                    removed: file.removedLines,
                                    showZero: false
                                )
                            }
                            .help(file.path)
                            .contextMenu {
                                Button("Copy Path") {
                                    copyToPasteboard(file.path)
                                }
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.selectFile(file.path, inFileViewerRootedAtPath: "")
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}

private struct DiffCountsLabel: View {
    let added: Int
    let removed: Int
    let showZero: Bool

    var body: some View {
        HStack(spacing: 4) {
            if showZero || added > 0 {
                Text("+\(added)")
                    .foregroundStyle(.green)
            }
            if showZero || removed > 0 {
                Text("-\(removed)")
                    .foregroundStyle(.red)
            }
        }
        .font(.callout.monospacedDigit().weight(.medium))
        .fixedSize()
    }
}

// MARK: - Pure Path Formatting & Pasteboard

nonisolated func displayRelativePath(_ path: String, relativeTo cwd: String) -> String {
    let normalizedPath = normalizeWorkspacePath(path)
    let normalizedCwd = normalizeWorkspacePath(cwd)
    guard !normalizedCwd.isEmpty else { return normalizedPath }
    if normalizedPath == normalizedCwd {
        return URL(fileURLWithPath: normalizedPath).lastPathComponent
    }
    let prefix = normalizedCwd.hasSuffix("/") ? normalizedCwd : normalizedCwd + "/"
    if normalizedPath.hasPrefix(prefix) {
        return String(normalizedPath.dropFirst(prefix.count))
    }
    return URL(fileURLWithPath: normalizedPath).lastPathComponent
}

nonisolated func displayFileLabel(
    for file: FileChangeSummary,
    among files: [FileChangeSummary],
    cwd: String
) -> String {
    let hasDuplicateFileName = files.count(where: { $0.fileName == file.fileName }) > 1
    if hasDuplicateFileName {
        return displayRelativePath(file.path, relativeTo: cwd)
    }
    return file.fileName
}

private func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

// MARK: - Previews

#Preview("Session Rail - Active") {
    let sampleSession = SessionState(
        sessionId: "0294816f-9d90-4ded-bc6b-f09088871e1c",
        cwd: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f",
        additionalDirectories: ["/Users/noughts/Developer/shared-docs"],
        title: "Add session rail",
        updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-180)),
        timeline: [
            .toolCall(
                ToolCallState(
                    toolCallId: "t1",
                    name: "edit_file",
                    title: "Edit ContentView.swift",
                    kind: "edit",
                    status: .completed,
                    locations: ["/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/ContentView.swift"],
                    diffs: [
                        ACPFileDiff(
                            path: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/ContentView.swift",
                            oldText: "line1\nline2\nline3\nline4\nline5\nline6\n",
                            newText: "line1\nchanged2\naddedA\naddedB\nline4\nchanged5\naddedC\n"
                        )
                    ],
                    inputText: nil,
                    outputText: nil
                )
            ),
            .toolCall(
                ToolCallState(
                    toolCallId: "t2",
                    name: "write_file",
                    title: "Create SessionRailView.swift",
                    kind: "edit",
                    status: .completed,
                    locations: ["/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/SessionRailView.swift"],
                    diffs: [
                        ACPFileDiff(
                            path: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/SessionRailView.swift",
                            oldText: nil,
                            newText: "import SwiftUI\n\nstruct SessionRailView: View {\n    var body: some View { EmptyView() }\n}\n"
                        )
                    ],
                    inputText: nil,
                    outputText: nil
                )
            )
        ],
        configOptions: [
            ACPConfigOption(
                id: "model",
                name: "Model",
                category: "model",
                type: "select",
                currentValue: "gemini-3-pro",
                options: [
                    ACPConfigChoice(value: "gemini-3-pro", name: "Gemini 3 Pro", description: nil),
                    ACPConfigChoice(value: "gemini-3-flash", name: "Gemini 3 Flash", description: nil)
                ]
            ),
            ACPConfigOption(
                id: "thought_level",
                name: "Thinking",
                category: "thought_level",
                type: "select",
                currentValue: "high",
                options: [
                    ACPConfigChoice(value: "low", name: "Low", description: nil),
                    ACPConfigChoice(value: "high", name: "High", description: nil)
                ]
            )
        ],
        availableCommands: [
            ACPSlashCommand(name: "compact", description: "Compact conversation history"),
            ACPSlashCommand(name: "plan", description: "Create an implementation plan")
        ],
        usage: ACPUsage(used: 168_000, size: 1_048_576, cost: ACPCost(amount: 0.24, currency: "USD")),
        gitBranch: "hypergravity/brisk-summit-ab5f",
        isWorktree: true
    )

    SessionRailView(
        session: sampleSession,
        repositoryName: "hypergravity",
        skipPermissionPrompts: false,
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 640)
    .font(.title3)
}

#Preview("Session Rail - Empty") {
    let emptySession = SessionState(
        sessionId: "sess-empty-001",
        cwd: "/Users/noughts/Developer/hypergravity",
        title: "New Conversation",
        gitBranch: "main",
        isWorktree: false
    )

    SessionRailView(
        session: emptySession,
        repositoryName: nil,
        skipPermissionPrompts: false,
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 500)
    .font(.title3)
}
