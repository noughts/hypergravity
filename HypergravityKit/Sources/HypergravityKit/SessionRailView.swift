import AppKit
import SwiftUI

struct SessionRailView: View {
    let session: SessionState
    let repositoryName: String?
    let skipPermissionPrompts: Bool
    var pullRequests: [GitHubPullRequest] = []
    var onRefreshPullRequest: () -> Void = {}
    var canSendPrompt: Bool = true
    var onCreateAndMergePullRequest: () -> Void = {}
    var previewChanges: SessionChangesSummary? = nil
    var previewCost: SessionCostSummary? = nil
    var previewContextBreakdown: SessionContextBreakdown? = nil
    var previewDuration: SessionDurationSummary? = nil
    var previewBackgroundTasks: [BackgroundTaskInfo]? = nil
    var previewSubagentLastUpdatedAt: [String: Date]? = nil
    let onSelectConfigOption: (String, String) -> Void

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.locale) private var locale
    @State private var copiedSessionId = false
    @State private var isCommandsExpanded = false
    @State private var fetchedChanges: (identity: String, summary: SessionChangesSummary)?
    @State private var fetchedCost: (sessionId: String, summary: SessionCostSummary)?
    @State private var lastCostStamp: (sessionId: String, stamp: SessionCostPollStamp)?
    @State private var fetchedContextBreakdown: (sessionId: String, breakdown: SessionContextBreakdown)?
    @State private var lastContextBreakdownStamp: (sessionId: String, stamp: SessionContextBreakdownPollStamp)?
    @State private var fetchedDuration: (sessionId: String, summary: SessionDurationSummary)?
    @State private var fetchedBackgroundTasks: (sessionId: String, tasks: [BackgroundTaskInfo])?
    @State private var changesRefreshTrigger = 0
    @State private var appActivationTrigger = 0

    private var displayedConfigOptions: [ACPConfigOption] {
        visibleConfigOptions(session.configOptions, skipPermissionPrompts: skipPermissionPrompts)
    }

    private var displayedChanges: SessionChangesSummary {
        if let previewChanges {
            return previewChanges
        }
        if let fetchedChanges, fetchedChanges.identity == sessionWatchIdentity {
            return fetchedChanges.summary
        }
        return SessionChangesSummary(files: [])
    }

    private var displayedCostSummary: SessionCostSummary? {
        if let previewCost {
            return previewCost
        }
        if let fetchedCost, fetchedCost.sessionId == session.sessionId {
            return fetchedCost.summary
        }
        return nil
    }

    private var displayedContextBreakdown: SessionContextBreakdown? {
        if let previewContextBreakdown {
            return previewContextBreakdown
        }
        if let fetchedContextBreakdown, fetchedContextBreakdown.sessionId == session.sessionId {
            return fetchedContextBreakdown.breakdown
        }
        return nil
    }

    private var displayedDurationSummary: SessionDurationSummary? {
        if let previewDuration {
            return previewDuration
        }
        if let fetchedDuration, fetchedDuration.sessionId == session.sessionId {
            return fetchedDuration.summary
        }
        return nil
    }

    private var displayedBackgroundTasks: [BackgroundTaskInfo] {
        if let previewBackgroundTasks {
            return previewBackgroundTasks
        }
        if let fetchedBackgroundTasks, fetchedBackgroundTasks.sessionId == session.sessionId {
            return fetchedBackgroundTasks.tasks
        }
        return []
    }

    private var sessionWatchIdentity: String {
        "\(session.sessionId)|\(session.cwd)|\(session.gitBranch ?? "")"
    }

    private var completedToolCallCount: Int {
        session.timeline.count { item in
            if case .toolCall(let call, _) = item {
                return call.status == .completed
            }
            return false
        }
    }

    private var changesTaskID: String {
        "\(sessionWatchIdentity)|\(completedToolCallCount)|\(session.isRunning)|\(changesRefreshTrigger)|\(appActivationTrigger)"
    }

    private var costTaskID: String {
        "\(session.sessionId)|\(session.isRunning)|\(session.isActivelyRunning)|\(appActivationTrigger)"
    }

    private var contextBreakdownTaskID: String {
        "\(session.sessionId)|\(session.isRunning)|\(session.isActivelyRunning)|\(session.usage?.used ?? -1)|\(session.usage?.size ?? -1)|\(appActivationTrigger)"
    }

    private var durationTaskID: String {
        "\(session.sessionId)|\(session.isRunning)|\(session.updatedAt ?? "")|\(appActivationTrigger)"
    }

    private var backgroundTasksTaskID: String {
        "\(session.sessionId)|\(session.isRunning)|\(appActivationTrigger)"
    }

    private var activeSubagents: [AgySubagentInvocation] {
        activeTurnSubagents(in: session.timeline, isRunning: session.isRunning)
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

                if !pullRequests.isEmpty {
                    Divider()

                    SessionPullRequestSection(
                        pullRequests: pullRequests,
                        onRefresh: onRefreshPullRequest
                    )
                }

                if !activeSubagents.isEmpty {
                    Divider()

                    SessionSubagentsSection(
                        sessionId: session.sessionId,
                        subagents: activeSubagents,
                        previewLastUpdatedAt: previewSubagentLastUpdatedAt
                    )
                }

                if !displayedBackgroundTasks.isEmpty {
                    Divider()

                    SessionBackgroundTasksSection(
                        tasks: displayedBackgroundTasks
                    )
                }

                Divider()

                SessionContextSection(
                    usage: session.usage,
                    lastPromptUsage: session.lastPromptUsage,
                    breakdown: displayedContextBreakdown
                )

                Divider()

                SessionCostSection(
                    summary: displayedCostSummary,
                    fallbackCost: session.usage?.cost
                )

                Divider()

                SessionPerformanceSection(metrics: session.responseMetrics)

                Divider()

                SessionChangesSection(
                    summary: displayedChanges,
                    cwd: session.cwd,
                    isRunning: session.isRunning,
                    canSendPrompt: canSendPrompt,
                    onRefresh: { changesRefreshTrigger += 1 },
                    onCreateAndMergePullRequest: onCreateAndMergePullRequest
                )

                Divider()

                sessionMetadataSection
            }
            .padding(16)
            .font(.title3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: appearsActive) { _, isActive in
            guard isActive else { return }
            appActivationTrigger += 1
        }
        .task(id: changesTaskID) {
            guard previewChanges == nil else { return }
            let identity = sessionWatchIdentity
            let fetched = await fetchGitChanges(at: session.cwd)
            guard !Task.isCancelled else { return }
            fetchedChanges = (identity: identity, summary: fetched)
        }
        .task(id: costTaskID) {
            guard previewCost == nil else { return }
            let sessionId = session.sessionId
            let isRunning = session.isRunning
            let pollIntervalMs = session.isActivelyRunning ? 1500 : 5000
            var lastStamp = lastCostStamp?.sessionId == sessionId ? lastCostStamp?.stamp : nil
            while !Task.isCancelled {
                let currentStamp = lastStamp
                let worker = Task.detached(priority: .utility) {
                    aggregateSessionCostIfChanged(
                        sessionId: sessionId,
                        previousStamp: currentStamp
                    )
                }
                let updated = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                if let updated {
                    lastStamp = updated.stamp
                    lastCostStamp = (sessionId: sessionId, stamp: updated.stamp)
                    if let fetched = updated.summary {
                        if fetchedCost?.sessionId != sessionId || fetchedCost?.summary != fetched {
                            fetchedCost = (sessionId: sessionId, summary: fetched)
                        }
                    } else if fetchedCost?.sessionId != sessionId {
                        fetchedCost = nil
                    }
                }
                guard isRunning else { return }
                try? await Task.sleep(for: .milliseconds(pollIntervalMs))
            }
        }
        .task(id: contextBreakdownTaskID) {
            guard previewContextBreakdown == nil else { return }
            let sessionId = session.sessionId
            let isRunning = session.isRunning
            let pollIntervalMs = session.isActivelyRunning ? 1500 : 5000
            let reportedUsage = session.usage
            var lastStamp = lastContextBreakdownStamp?.sessionId == sessionId ? lastContextBreakdownStamp?.stamp : nil
            while !Task.isCancelled {
                let currentStamp = lastStamp
                let worker = Task.detached(priority: .utility) {
                    loadSessionContextBreakdownIfChanged(
                        sessionId: sessionId,
                        reportedUsage: reportedUsage,
                        previousStamp: currentStamp
                    )
                }
                let updated = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                if let updated {
                    lastStamp = updated.stamp
                    lastContextBreakdownStamp = (sessionId: sessionId, stamp: updated.stamp)
                    if let fetched = updated.breakdown {
                        if fetchedContextBreakdown?.sessionId != sessionId
                            || fetchedContextBreakdown?.breakdown != fetched {
                            fetchedContextBreakdown = (sessionId: sessionId, breakdown: fetched)
                        }
                    } else if fetchedContextBreakdown?.sessionId != sessionId {
                        fetchedContextBreakdown = nil
                    }
                }
                guard isRunning else { return }
                try? await Task.sleep(for: .milliseconds(pollIntervalMs))
            }
        }
        .task(id: durationTaskID) {
            guard previewDuration == nil else { return }
            let sessionId = session.sessionId
            let isRunning = session.isRunning
            while !Task.isCancelled {
                let worker = Task.detached(priority: .utility) {
                    loadSessionDuration(sessionId: sessionId)
                }
                let fetched = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                if let fetched {
                    fetchedDuration = (sessionId: sessionId, summary: fetched)
                    return
                } else if fetchedDuration?.sessionId != sessionId {
                    fetchedDuration = nil
                }
                guard isRunning else { return }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
        .task(id: backgroundTasksTaskID) {
            guard previewBackgroundTasks == nil else { return }
            let sessionId = session.sessionId
            let isRunning = session.isRunning
            var lastStamp: BackgroundTasksPollStamp?
            var hasActiveTasks = fetchedBackgroundTasks?.sessionId == sessionId
                && !(fetchedBackgroundTasks?.tasks.isEmpty ?? true)
            while !Task.isCancelled {
                let currentStamp = lastStamp
                let worker = Task.detached(priority: .utility) {
                    loadRunningBackgroundTasksIfChanged(
                        sessionId: sessionId,
                        previousStamp: currentStamp
                    )
                }
                let updated = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                if let updated {
                    lastStamp = updated.stamp
                    hasActiveTasks = !updated.tasks.isEmpty
                    if fetchedBackgroundTasks?.sessionId != sessionId
                        || fetchedBackgroundTasks?.tasks != updated.tasks {
                        fetchedBackgroundTasks = (sessionId: sessionId, tasks: updated.tasks)
                    }
                }
                guard isRunning || hasActiveTasks else { return }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    // MARK: - Environment

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Environment")

            VStack(alignment: .leading, spacing: 8) {
                railRow(systemImage: "laptopcomputer") {
                    Text(workspaceDisplayName)
                        .font(.title3.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                railRow(systemImage: "folder") {
                    Text(abbreviateHomePath(session.cwd))
                        .font(.title3.monospaced())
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
                            .font(.title3.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if session.isWorktree {
                            Text("Worktree")
                                .font(.body)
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
                            .font(.title3.monospaced())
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

                if let durationSummary = displayedDurationSummary {
                    railRow(systemImage: "hourglass") {
                        Text("Duration")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Group {
                            if session.isActivelyRunning {
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    Text(formatSessionDuration(durationSummary.duration(isRunning: true, now: context.date)))
                                }
                            } else {
                                Text(formatSessionDuration(durationSummary.duration))
                            }
                        }
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .help(
                        formatSessionDurationRange(
                            firstMessageAt: durationSummary.firstMessageAt,
                            lastMessageAt: durationSummary.lastMessageAt,
                            isRunning: session.isActivelyRunning,
                            locale: locale
                        )
                    )
                }

                if let updatedAt = session.updatedAt, let date = parseISO8601Date(updatedAt) {
                    railRow(systemImage: "clock") {
                        Text("Updated")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        TimelineView(.periodic(from: date, by: 60)) { _ in
                            Text(date.formatted(.relative(presentation: .named).locale(locale)))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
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
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 8)
                                Text("\(session.availableCommands.count)")
                                    .font(.title3.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: isCommandsExpanded ? "chevron.down" : "chevron.right")
                                    .font(.callout.weight(.medium))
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
                                            .font(.body.monospaced().weight(.medium))
                                        if !command.description.isEmpty {
                                            Text(command.description)
                                                .font(.callout)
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
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 110, alignment: .trailing)
                            Image(systemName: copiedSessionId ? "checkmark" : "doc.on.doc")
                                .font(.callout)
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
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func railRow<Content: View>(
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            content()
        }
    }

}

struct ConfigOptionRow: View {
    let option: ACPConfigOption
    let onSelect: (String) -> Void

    // borderlessButton の Menu ラベルは環境のフォントを継承しないため、明示的に引き継ぐ。
    @Environment(\.font) private var font

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: configOptionIcon(for: option))
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            Text(option.name)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if option.options.isEmpty {
                Text(currentConfigOptionLabel(option))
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
                        .font(font)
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

// MARK: - Pull Request Section

private enum PullRequestRepositoryLabelStyle {
    case none
    case repoOnly
    case ownerAndRepo
}

private struct SessionPullRequestSection: View {
    let pullRequests: [GitHubPullRequest]
    let onRefresh: () -> Void

    private var repositoryLabelStyle: PullRequestRepositoryLabelStyle {
        let refs = pullRequests.compactMap(\.ref)
        let distinctRepos = Set(refs.map(\.repository))
        guard distinctRepos.count > 1 else { return .none }
        let distinctOwners = Set(distinctRepos.map(\.owner))
        return distinctOwners.count > 1 ? .ownerAndRepo : .repoOnly
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pullRequests.count == 1, let pullRequest = pullRequests.first {
                HStack(spacing: 8) {
                    Text("Pull Request")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    PullRequestStatusBadge(status: pullRequest.status)
                }

                SessionPullRequestRow(
                    pullRequest: pullRequest,
                    showsStatusBadge: false,
                    repositoryLabelStyle: .none,
                    onRefresh: onRefresh
                )
            } else {
                let labelStyle = repositoryLabelStyle
                HStack(spacing: 8) {
                    Text("Pull Requests")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text("\(pullRequests.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(pullRequests.enumerated()), id: \.element.url) { index, pullRequest in
                        if index > 0 {
                            Divider()
                        }
                        SessionPullRequestRow(
                            pullRequest: pullRequest,
                            showsStatusBadge: true,
                            repositoryLabelStyle: labelStyle,
                            onRefresh: onRefresh
                        )
                    }
                }
            }
        }
    }
}

private struct SessionPullRequestRow: View {
    let pullRequest: GitHubPullRequest
    let showsStatusBadge: Bool
    let repositoryLabelStyle: PullRequestRepositoryLabelStyle
    let onRefresh: () -> Void

    private var identifierLabel: String {
        guard let repo = pullRequest.ref?.repository else {
            return "#\(pullRequest.number)"
        }
        switch repositoryLabelStyle {
        case .none:
            return "#\(pullRequest.number)"
        case .repoOnly:
            return "\(repo.name)#\(pullRequest.number)"
        case .ownerAndRepo:
            return "\(repo.owner)/\(repo.name)#\(pullRequest.number)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                NSWorkspace.shared.open(pullRequest.url)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: pullRequestStatusIcon(pullRequest.status))
                        .foregroundStyle(pullRequestStatusColor(pullRequest.status))
                        .frame(width: 16, alignment: .center)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(pullRequest.title)
                            .font(.title3)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Text(identifierLabel)
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if showsStatusBadge {
                                Spacer(minLength: 4)
                                PullRequestStatusBadge(status: pullRequest.status)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "arrow.up.right")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(pullRequest.url.absoluteString)
            .contextMenu {
                Button("Open in Browser") {
                    NSWorkspace.shared.open(pullRequest.url)
                }
                Button("Copy Pull Request URL") {
                    copyToPasteboard(pullRequest.url.absoluteString)
                }
                Divider()
                Button("Refresh") {
                    onRefresh()
                }
            }

            if pullRequest.hasMergeConflict {
                Button {
                    NSWorkspace.shared.open(pullRequest.url)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.red)
                        Text("Merge conflicts")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.red)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("This pull request has merge conflicts"))
            }

            if let checks = pullRequest.checks, checks.total > 0 {
                Button {
                    NSWorkspace.shared.open(pullRequest.url.appendingPathComponent("checks"))
                } label: {
                    PullRequestChecksView(checks: checks)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pullRequestChecksHelpText(checks))
            }
        }
    }
}

private struct PullRequestChecksView: View {
    let checks: PullRequestChecksSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if checks.isPending {
                    Image(systemName: "circle.dotted")
                        .font(.body)
                        .foregroundStyle(.orange)
                } else if checks.failed > 0 {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.green)
                }

                Text("Checks")
                    .font(.body)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if checks.failed > 0 {
                    Text("\(checks.failed) failed")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .foregroundStyle(.red)
                }

                Text("\(checks.completed)/\(checks.total)")
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            PullRequestChecksProgressBar(checks: checks)
        }
        .padding(.top, 2)
    }
}

private struct PullRequestChecksProgressBar: View {
    let checks: PullRequestChecksSummary

    var body: some View {
        let total = max(checks.total, 1)
        let passedFraction = Double(checks.passed) / Double(total)
        let failedFraction = Double(checks.failed) / Double(total)
        let skippedFraction = Double(checks.skipped) / Double(total)

        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))

                HStack(spacing: 0) {
                    if checks.passed > 0 {
                        Rectangle()
                            .fill(Color.green)
                            .frame(width: proxy.size.width * passedFraction)
                    }
                    if checks.failed > 0 {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: proxy.size.width * failedFraction)
                    }
                    if checks.skipped > 0 {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.45))
                            .frame(width: proxy.size.width * skippedFraction)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

private func pullRequestChecksHelpText(_ checks: PullRequestChecksSummary) -> String {
    var parts: [String] = []
    if checks.passed > 0 {
        parts.append(String(localized: "\(checks.passed) passed"))
    }
    if checks.failed > 0 {
        parts.append(String(localized: "\(checks.failed) failed"))
    }
    if checks.pending > 0 {
        parts.append(String(localized: "\(checks.pending) running"))
    }
    if checks.skipped > 0 {
        parts.append(String(localized: "\(checks.skipped) skipped"))
    }
    return parts.joined(separator: ", ")
}

struct PullRequestStatusBadge: View {
    let status: PullRequestStatus

    var body: some View {
        let color = pullRequestStatusColor(status)
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(pullRequestStatusLabel(status))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
        .fixedSize()
    }
}

func pullRequestStatusLabel(_ status: PullRequestStatus) -> String {
    switch status {
    case .draft:
        return String(localized: "Draft")
    case .open:
        return String(localized: "pr.status.open", defaultValue: "Open")
    case .inMergeQueue(let position):
        if let position {
            return String(localized: "Merge Queue #\(position)")
        }
        return String(localized: "Merge Queue")
    case .merged:
        return String(localized: "Merged")
    case .closed:
        return String(localized: "Closed")
    }
}

func pullRequestStatusIcon(_ status: PullRequestStatus) -> String {
    switch status {
    case .draft:
        return "pencil.circle"
    case .open:
        return "arrow.triangle.pull"
    case .inMergeQueue:
        return "clock.arrow.2.circlepath"
    case .merged:
        return "arrow.triangle.merge"
    case .closed:
        return "xmark.circle"
    }
}

func pullRequestStatusColor(_ status: PullRequestStatus) -> Color {
    switch status {
    case .draft:
        return .secondary
    case .open:
        return .green
    case .inMergeQueue:
        return .orange
    case .merged:
        return .purple
    case .closed:
        return .red
    }
}

// MARK: - Context Section

private struct SessionContextSection: View {
    let usage: ACPUsage?
    let lastPromptUsage: ACPPromptUsage?
    let breakdown: SessionContextBreakdown?

    @State private var isShowingBreakdownPopover = false
    @State private var isHoveringBreakdownTrigger = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let breakdown {
                Button {
                    isShowingBreakdownPopover.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        contextSummaryContent
                        ContextBreakdownBar(breakdown: breakdown)
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isHoveringBreakdownTrigger || isShowingBreakdownPopover
                                    ? Color.primary.opacity(0.06)
                                    : Color.clear
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-6)
                .onHover { hovering in
                    isHoveringBreakdownTrigger = hovering
                }
                .help(String(localized: "Estimated context breakdown from session transcript"))
                .popover(isPresented: $isShowingBreakdownPopover, arrowEdge: .leading) {
                    SessionContextBreakdownPopoverView(breakdown: breakdown)
                }
            } else {
                contextSummaryContent
            }

            if let displayedLastPromptUsage = lastPromptUsage ?? breakdown?.lastTurnUsage,
               let cachePercent = promptCacheHitPercent(displayedLastPromptUsage),
               let counts = promptCacheTokenCounts(displayedLastPromptUsage) {
                HStack(spacing: 8) {
                    Image(systemName: "memorychip")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, alignment: .center)
                    Text("Cache hit")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(cachePercent)%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.body)
                .help(
                    String(
                        localized: "Last turn: \(formatCompactCount(counts.cached)) / \(formatCompactCount(counts.totalInput)) input tokens cached"
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var contextSummaryContent: some View {
        HStack(spacing: 8) {
            Text("Context")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let usage, usage.size > 0 {
                let fraction = usageFraction(usage)
                Text("\(usagePercent(usage))%")
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.secondary)
                if breakdown == nil {
                    ContextUsageBar(fraction: fraction)
                }
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
            }
        }

        if let usage, usage.size > 0 {
            Text("\(formatTokenCountPair(usage)) tokens")
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            Text("No context usage reported yet")
                .font(.body)
                .foregroundStyle(.tertiary)
        }
    }
}

private struct SessionContextBreakdownPopoverView: View {
    let breakdown: SessionContextBreakdown

    private var summaryUsage: ACPUsage? {
        guard breakdown.contextWindowSize > 0 else { return nil }
        return ACPUsage(used: breakdown.totalUsedTokens, size: breakdown.contextWindowSize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let summaryUsage {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Context")
                            .font(.headline)
                        Spacer(minLength: 8)
                        Text("\(usagePercent(summaryUsage))%")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("\(formatTokenCountPair(summaryUsage)) tokens")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Context")
                    .font(.headline)
            }

            ContextBreakdownBar(breakdown: breakdown)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(breakdown.segments) { segment in
                    contextBreakdownRow(segment: segment)
                }
            }

            if breakdown.compactionCount > 0 {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, alignment: .center)
                    Text("Compactions")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(breakdown.compactionCount)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.callout)
            }

            Text("Estimated context breakdown from session transcript")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }

    private func contextBreakdownRow(segment: ContextBreakdownSegment) -> some View {
        let sharePercent = Int((breakdown.shareOfUsed(for: segment.category) * 100.0).rounded())
        return HStack(spacing: 8) {
            Circle()
                .fill(contextBreakdownCategoryColor(segment.category))
                .frame(width: 8, height: 8)
                .frame(width: 16, alignment: .center)
                .accessibilityHidden(true)
            Text(contextBreakdownCategoryLabel(segment.category))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("~\(formatCompactCount(segment.tokens))")
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(sharePercent)%")
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(minWidth: 32, alignment: .trailing)
                .lineLimit(1)
        }
        .font(.callout)
    }
}

private func contextBreakdownCategoryColor(_ category: ContextBreakdownCategory) -> Color {
    switch category {
    case .systemAndTools:
        return .purple
    case .toolCalls:
        return .orange
    case .agentResponses:
        return .blue
    case .userMessages:
        return .green
    }
}

private func contextBreakdownCategoryLabel(_ category: ContextBreakdownCategory) -> LocalizedStringKey {
    switch category {
    case .systemAndTools:
        return "System & tools"
    case .toolCalls:
        return "Tool calls"
    case .agentResponses:
        return "Agent responses"
    case .userMessages:
        return "User messages"
    }
}

private struct ContextBreakdownBar: View {
    let breakdown: SessionContextBreakdown

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let nonZeroSegments = breakdown.segments.filter { $0.tokens > 0 }
            let useWindowScale = breakdown.contextWindowSize > 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                HStack(spacing: 1) {
                    ForEach(nonZeroSegments) { segment in
                        let fraction = useWindowScale
                            ? breakdown.shareOfWindow(for: segment.category)
                            : breakdown.shareOfUsed(for: segment.category)
                        Rectangle()
                            .fill(contextBreakdownCategoryColor(segment.category))
                            .frame(width: max(totalWidth * fraction, 2))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: - Cost Section

private struct SessionCostSection: View {
    let summary: SessionCostSummary?
    let fallbackCost: ACPCost?
    @Environment(\.locale) private var locale

    private var displayedTotalCost: ACPCost? {
        summary?.totalCost ?? fallbackCost
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Cost")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let totalCost = displayedTotalCost {
                    Text(formatSessionCost(totalCost, locale: locale))
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                }
            }

            if let summary, summary.totalCost != nil, summary.subagentCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    costBreakdownRow(
                        systemImage: "person",
                        label: "Main",
                        cost: summary.mainCost
                    )
                    costBreakdownRow(
                        systemImage: "person.2",
                        label: "Subagents (\(summary.subagentCount))",
                        cost: summary.subagentsCost
                    )
                }
            } else if summary == nil, fallbackCost == nil {
                Text("No cost reported yet")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            }
        }
        .help(helpText)
    }

    private func costBreakdownRow(
        systemImage: String,
        label: LocalizedStringKey,
        cost: ACPCost
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(formatSessionCost(cost, locale: locale))
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var helpText: String {
        if let summary, summary.hasUnpricedModels {
            return String(localized: "Estimated from Gemini API pricing (some models have unknown rates)")
        }
        return String(localized: "Estimated session cost including subagents")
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

// MARK: - Performance Section

private struct SessionPerformanceSection: View {
    let metrics: SessionResponseMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Performance")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if metrics.responseCount > 1 {
                    Text("\(metrics.responseCount) responses")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if !metrics.hasAnyMetrics {
                    Text("—")
                        .foregroundStyle(.tertiary)
                }
            }

            if metrics.hasAnyMetrics {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "timer")
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .center)
                        Text("TTFT")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let ttft = metrics.averageTimeToFirstToken {
                            Text(formatTimeToFirstToken(ttft))
                                .font(.title3.monospacedDigit())
                                .lineLimit(1)
                        } else {
                            Text("—")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .help(ttftHelpText)

                    HStack(spacing: 8) {
                        Image(systemName: "speedometer")
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .center)
                        Text("Tokens/s")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let tps = metrics.averageTokensPerSecond {
                            Text(formatTokensPerSecond(tps, isEstimated: metrics.isTokensPerSecondEstimated))
                                .font(.title3.monospacedDigit())
                                .lineLimit(1)
                        } else {
                            Text("—")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .help(tpsHelpText)
                }
            } else {
                Text("No response metrics yet")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var ttftHelpText: String {
        if metrics.responseCount > 1,
           let latest = metrics.latestTimeToFirstToken {
            return String(localized: "Time to first token (latest: \(formatTimeToFirstToken(latest)))")
        }
        return String(localized: "Time to first token")
    }

    private var tpsHelpText: String {
        if metrics.responseCount > 1,
           let latest = metrics.latestTokensPerSecond {
            return String(localized: "Tokens per second (latest: \(formatTokensPerSecond(latest, isEstimated: metrics.isLatestTokensPerSecondEstimated)))")
        }
        return String(localized: "Tokens per second")
    }
}

// MARK: - Changes Section

private struct SessionChangesSection: View {
    let summary: SessionChangesSummary
    let cwd: String
    let isRunning: Bool
    let canSendPrompt: Bool
    let onRefresh: () -> Void
    let onCreateAndMergePullRequest: () -> Void

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Changes")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !summary.isEmpty {
                    Text("\(summary.files.count) files")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if summary.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "plus.forwardslash.minus")
                        .foregroundStyle(.tertiary)
                        .frame(width: 16, alignment: .center)
                    Text("No file changes yet")
                        .foregroundStyle(.tertiary)
                }
            } else {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.forwardslash.minus")
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .center)
                        DiffCountsLabel(
                            added: summary.totalAddedLines,
                            removed: summary.totalRemovedLines,
                            showZero: true
                        )
                        Spacer(minLength: 4)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(summary.files) { file in
                            SessionChangedFileRow(
                                file: file,
                                label: displayFileLabel(for: file, among: summary.files, cwd: cwd),
                                cwd: cwd,
                                onRefresh: onRefresh
                            )
                        }
                    }
                    .padding(.horizontal, -6)
                    .padding(.top, 2)
                }

                if !isRunning {
                    Button(action: onCreateAndMergePullRequest) {
                        Label("Create PR & Merge", systemImage: "arrow.triangle.merge")
                            .font(.body)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canSendPrompt)
                }
            }
        }
        .contextMenu {
            Button("Refresh") {
                onRefresh()
            }
        }
    }
}

private struct SessionChangedFileRow: View {
    let file: FileChangeSummary
    let label: String
    let cwd: String
    let onRefresh: () -> Void

    @State private var isShowingPopover = false
    @State private var isHovering = false

    var body: some View {
        Button {
            isShowingPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: file.isNewFile ? "doc.badge.plus" : "doc.text")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)
                Text(label)
                    .font(.body.monospaced())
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
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering || isShowingPopover ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(file.path)
        .contextMenu {
            Button("Copy Path") {
                copyToPasteboard(file.path)
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(file.path, inFileViewerRootedAtPath: "")
            }
            Divider()
            Button("Refresh") {
                onRefresh()
            }
        }
        .popover(isPresented: $isShowingPopover, arrowEdge: .leading) {
            FileChangeDiffPopoverView(file: file, cwd: cwd)
        }
    }
}

struct FileChangeDiffPopoverView: View {
    let file: FileChangeSummary
    let cwd: String
    var previewContent: FileDiffPreviewContent? = nil

    @State private var loadedContent: FileDiffPreviewContent?

    private static let popoverWidth: CGFloat = 560
    private static let popoverHeight: CGFloat = 440

    private var displayedContent: FileDiffPreviewContent? {
        previewContent ?? loadedContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(12)

            Divider()

            contentBody
        }
        .frame(width: Self.popoverWidth, height: Self.popoverHeight)
        .task(id: file) {
            guard previewContent == nil else { return }
            let fetched = await fetchGitFileDiff(for: file, at: cwd)
            guard !Task.isCancelled else { return }
            loadedContent = fetched
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: file.isNewFile ? "doc.badge.plus" : "doc.text")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text(file.fileName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                DiffCountsLabel(
                    added: file.addedLines,
                    removed: file.removedLines,
                    showZero: false,
                    font: .callout.monospacedDigit()
                )
            }

            Text(displayRelativePath(file.path, relativeTo: cwd))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch displayedContent {
        case nil:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            emptyMessage("No diff available")
        case .binary:
            emptyMessage("Binary file preview is not available")
        case .lines(let lines, let isTruncated):
            let digits = maxLineNumberDigits(in: lines)
            let language = syntaxLanguage(forPath: file.path)
            VStack(alignment: .leading, spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            FileDiffLineRow(
                                line: line,
                                lineNumberDigits: digits,
                                language: language
                            )
                        }
                    }
                    .frame(minWidth: Self.popoverWidth, alignment: .leading)
                    .padding(.vertical, 6)
                    .textSelection(.enabled)
                }

                if isTruncated {
                    Divider()
                    Text("Showing first \(lines.count) lines")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
        }
    }

    private func emptyMessage(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func maxLineNumberDigits(in lines: [FileDiffLine]) -> Int {
        let maxLine = lines.reduce(0) { currentMax, line in
            max(currentMax, max(line.oldLineNumber ?? 0, line.newLineNumber ?? 0))
        }
        return max(3, String(maxLine).count)
    }
}

private struct FileDiffLineRow: View {
    let line: FileDiffLine
    let lineNumberDigits: Int
    let language: SyntaxLanguage?

    var body: some View {
        Group {
            switch line.kind {
            case .hunkHeader:
                Text(line.text)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
            case .metadata:
                Text(line.text)
                    .foregroundStyle(.tertiary)
                    .italic()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 1)
            case .context, .addition, .deletion:
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("\(paddedLineNumber(line.oldLineNumber)) \(paddedLineNumber(line.newLineNumber))")
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 8)

                    Text(prefixCharacter)
                        .foregroundStyle(prefixColor)
                        .padding(.trailing, 4)

                    if let language, !line.text.isEmpty {
                        Text(cachedHighlightedCodeLine(line.text, language: language))
                            .foregroundStyle(.primary)
                    } else {
                        Text(line.text.isEmpty ? " " : line.text)
                            .foregroundStyle(.primary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 1)
            }
        }
        .font(.caption.monospaced())
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor)
    }

    private var prefixCharacter: String {
        switch line.kind {
        case .addition: "+"
        case .deletion: "-"
        case .context: " "
        case .hunkHeader, .metadata: ""
        }
    }

    private var prefixColor: Color {
        switch line.kind {
        case .addition: .green
        case .deletion: .red
        case .context, .hunkHeader, .metadata: .secondary
        }
    }

    private var backgroundColor: Color {
        switch line.kind {
        case .addition: Color.green.opacity(0.14)
        case .deletion: Color.red.opacity(0.14)
        case .hunkHeader: Color.accentColor.opacity(0.10)
        case .context, .metadata: Color.clear
        }
    }

    private func paddedLineNumber(_ number: Int?) -> String {
        guard let number else {
            return String(repeating: " ", count: lineNumberDigits)
        }
        let str = String(number)
        if str.count >= lineNumberDigits {
            return str
        }
        return String(repeating: " ", count: lineNumberDigits - str.count) + str
    }
}

struct DiffCountsLabel: View {
    let added: Int
    let removed: Int
    let showZero: Bool
    var font: Font = .title3.monospacedDigit()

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
        .font(font)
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

func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

// MARK: - Subagents Section

private struct SubagentPollingTaskID: Equatable {
    let sessionId: String
    let subagents: [AgySubagentInvocation]
}

private struct SessionSubagentsSection: View {
    let sessionId: String
    let subagents: [AgySubagentInvocation]
    var previewLastUpdatedAt: [String: Date]? = nil

    @State private var fetchedLastUpdatedAt: [String: Date] = [:]
    @State private var cachedURLs: (sessionId: String, urls: [String: URL])?

    private var displayedLastUpdatedAt: [String: Date] {
        previewLastUpdatedAt ?? fetchedLastUpdatedAt
    }

    private var pollingTaskID: SubagentPollingTaskID {
        SubagentPollingTaskID(sessionId: sessionId, subagents: subagents)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Subagents")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text("\(subagents.count)")
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(subagents) { subagent in
                    SessionSubagentRow(
                        sessionId: sessionId,
                        subagent: subagent,
                        allSubagents: subagents,
                        lastUpdatedAt: displayedLastUpdatedAt[subagent.id]
                    )
                }
            }
        }
        .task(id: pollingTaskID) {
            guard previewLastUpdatedAt == nil else { return }
            var knownURLs = cachedURLs?.sessionId == sessionId ? cachedURLs?.urls ?? [:] : [:]
            var parentStamp: SubagentTranscriptFileStamp?
            while !Task.isCancelled {
                let currentURLs = knownURLs
                let currentParentStamp = parentStamp
                let currentSubagents = subagents
                let currentSessionId = sessionId
                let result = await Task.detached(priority: .utility) {
                    loadSubagentLastUpdatedDatesFromDisk(
                        for: currentSubagents,
                        parentSessionId: currentSessionId,
                        knownURLs: currentURLs,
                        previousParentStamp: currentParentStamp
                    )
                }.value

                knownURLs = result.urls
                parentStamp = result.parentStamp
                cachedURLs = (sessionId: sessionId, urls: result.urls)
                if fetchedLastUpdatedAt != result.lastUpdatedAt {
                    fetchedLastUpdatedAt = result.lastUpdatedAt
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
}

private struct SessionSubagentRow: View {
    let sessionId: String
    let subagent: AgySubagentInvocation
    let allSubagents: [AgySubagentInvocation]
    let lastUpdatedAt: Date?

    @State private var isShowingPopover = false
    @State private var isHovering = false

    var body: some View {
        Button {
            isShowingPopover.toggle()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.2")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(subagent.displayName)
                        .font(.title3)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !subagent.detailLabel.isEmpty {
                        Text(subagent.detailLabel)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    SubagentActivityDot(lastUpdatedAt: lastUpdatedAt)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 5)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering || isShowingPopover ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(subagent.prompt)
        .popover(isPresented: $isShowingPopover, arrowEdge: .leading) {
            SubagentActivityPopoverView(
                sessionId: sessionId,
                subagent: subagent,
                allSubagents: allSubagents
            )
        }
    }
}

nonisolated struct SubagentActivityTimelineSchedule: TimelineSchedule, Equatable {
    let staleAt: Date

    func entries(from startDate: Date, mode: Mode) -> [Date] {
        staleAt > startDate ? [startDate, staleAt] : [startDate]
    }
}

private struct SubagentActivityDot: View {
    let lastUpdatedAt: Date?

    var body: some View {
        if let lastUpdatedAt {
            let staleAt = lastUpdatedAt.addingTimeInterval(subagentActivityStaleThreshold)
            TimelineView(SubagentActivityTimelineSchedule(staleAt: staleAt)) { context in
                SubagentActivityCircle(
                    freshness: subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: context.date)
                )
            }
        } else {
            SubagentActivityCircle(freshness: .unknown)
        }
    }
}

private struct SubagentActivityCircle: View {
    let freshness: SubagentActivityFreshness

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch freshness {
        case .active:
            return .green
        case .stale:
            return .orange
        case .unknown:
            return .secondary.opacity(0.35)
        }
    }
}

struct SubagentActivityPopoverView: View {
    let sessionId: String
    let subagent: AgySubagentInvocation
    let allSubagents: [AgySubagentInvocation]
    var previewSnapshot: SubagentTranscriptSnapshot? = nil

    @State private var snapshot: SubagentTranscriptSnapshot?
    @State private var hasLoadedOnce = false
    @Environment(\.locale) private var locale

    private var displayedSnapshot: SubagentTranscriptSnapshot? {
        previewSnapshot ?? snapshot
    }

    private var modelBadgeText: String? {
        if let model = displayedSnapshot?.model, !model.isEmpty {
            return model
        }
        return subagent.detailLabel.isEmpty ? nil : subagent.detailLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(12)

            Divider()

            contentBody
        }
        .frame(width: 420, height: 420)
        .task(id: subagent.id) {
            guard previewSnapshot == nil else { return }
            var resolvedURL: URL?
            var lastStamp: SubagentTranscriptFileStamp?
            while !Task.isCancelled {
                let currentURL = resolvedURL
                let currentStamp = lastStamp
                let pollResult = await Task.detached(priority: .utility) { () -> (URL?, (snapshot: SubagentTranscriptSnapshot, stamp: SubagentTranscriptFileStamp)?) in
                    let url = currentURL ?? resolveSubagentTranscriptURLFromDisk(
                        for: subagent,
                        among: allSubagents,
                        parentSessionId: sessionId
                    )
                    guard let url else {
                        return (nil, nil)
                    }
                    let updated = loadSubagentTranscriptSnapshotIfChanged(
                        at: url,
                        previousStamp: currentStamp
                    )
                    return (url, updated)
                }.value

                resolvedURL = pollResult.0
                if let updated = pollResult.1 {
                    snapshot = updated.snapshot
                    lastStamp = updated.stamp
                }
                hasLoadedOnce = true
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(subagent.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                if let count = displayedSnapshot?.totalStepCount, count > 0 {
                    Text("\(count) steps")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let modelBadgeText {
                Text(modelBadgeText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                lastUpdatedRow(now: context.date)
            }
        }
    }

    @ViewBuilder
    private func lastUpdatedRow(now: Date) -> some View {
        HStack(spacing: 6) {
            if let lastUpdatedAt = displayedSnapshot?.lastUpdatedAt {
                LastUpdatedStatusLabel(lastUpdatedAt: lastUpdatedAt, now: now, locale: locale)
            } else {
                ProgressView()
                    .controlSize(.mini)
                Text("Waiting for activity…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let steps = displayedSnapshot?.steps, !steps.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(steps) { step in
                            SubagentStepRow(step: step)
                                .id(step.id)
                        }
                    }
                    .padding(12)
                }
                .onAppear {
                    if let lastID = steps.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
                .onChange(of: steps.last?.id) { _, lastID in
                    if let lastID {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(placeholderMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
        }
    }

    private var placeholderMessage: LocalizedStringKey {
        if displayedSnapshot != nil {
            return "Subagent started. Waiting for first step…"
        }
        return hasLoadedOnce ? "Waiting for subagent log…" : "Loading subagent log…"
    }
}

private func formattedClockTime(_ date: Date, locale: Locale) -> String {
    date.formatted(
        Date.FormatStyle(locale: locale)
            .hour(.twoDigits(amPM: .omitted))
            .minute(.twoDigits)
            .second(.twoDigits)
    )
}

private struct LastUpdatedStatusLabel: View {
    let lastUpdatedAt: Date
    let now: Date
    let locale: Locale

    var body: some View {
        let freshness = subagentActivityFreshness(lastUpdatedAt: lastUpdatedAt, now: now)
        SubagentActivityCircle(freshness: freshness)

        Text("Last updated \(formattedClockTime(lastUpdatedAt, locale: locale)) (\(subagentLastUpdatedRelativeText(since: lastUpdatedAt, now: now, locale: locale)))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(freshness == .stale ? .orange : .secondary)
            .lineLimit(1)
    }
}

private struct SubagentStepRow: View {
    let step: SubagentTranscriptStep
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let title = step.thinkingTitle {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                } else if !step.toolCalls.isEmpty {
                    Text("Tool calls")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Response")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                if let createdAt = step.createdAt {
                    Text(formattedClockTime(createdAt, locale: locale))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            if let body = step.thinkingBody {
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !step.toolCalls.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(step.toolCalls) { call in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(call.name)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                            if let detail = call.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
            }

            if let message = step.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Background Tasks Section

private struct SessionBackgroundTasksSection: View {
    let tasks: [BackgroundTaskInfo]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Background Tasks")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text("\(tasks.count)")
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(tasks) { task in
                    SessionBackgroundTaskRow(task: task)
                }
            }
        }
    }
}

private struct SessionBackgroundTaskRow: View {
    let task: BackgroundTaskInfo

    @Environment(\.locale) private var locale
    @State private var isShowingPopover = false
    @State private var isHovering = false

    var body: some View {
        Button {
            isShowingPopover.toggle()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: backgroundTaskIconName(for: task.kind))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .font(.title3)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        Text(metadataLabel)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let startedAt = task.startedAt {
                            Spacer(minLength: 4)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(formatSessionDuration(context.date.timeIntervalSince(startedAt)))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 5)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering || isShowingPopover ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(task.detail ?? task.title)
        .popover(isPresented: $isShowingPopover, arrowEdge: .leading) {
            BackgroundTaskLogPopoverView(task: task)
        }
    }

    private var metadataLabel: String {
        if let badge = backgroundTaskKindBadge(for: task.kind, locale: locale) {
            return "\(task.shortId) · \(badge)"
        }
        return task.shortId
    }
}

struct BackgroundTaskLogPopoverView: View {
    let task: BackgroundTaskInfo
    var previewSnapshot: BackgroundTaskLogSnapshot? = nil

    @State private var snapshot: BackgroundTaskLogSnapshot?
    @Environment(\.locale) private var locale

    private var displayedSnapshot: BackgroundTaskLogSnapshot? {
        previewSnapshot ?? snapshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(12)

            Divider()

            contentBody
        }
        .frame(width: 460, height: 420)
        .task(id: task.id) {
            guard previewSnapshot == nil, let logURL = task.logFileURL else { return }
            var lastStamp: BackgroundTaskFileStamp?
            while !Task.isCancelled {
                let currentStamp = lastStamp
                let updated = await Task.detached(priority: .utility) {
                    loadBackgroundTaskLogSnapshotIfChanged(
                        at: logURL,
                        previousStamp: currentStamp
                    )
                }.value
                guard !Task.isCancelled else { return }
                if let updated {
                    snapshot = updated.snapshot
                    lastStamp = updated.stamp
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: backgroundTaskIconName(for: task.kind))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text(task.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(task.shortId)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            if let detail = task.detail, detail != task.title {
                Text(detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            }

            statusRow
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            if let lastUpdatedAt = displayedSnapshot?.lastUpdatedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    LastUpdatedStatusLabel(
                        lastUpdatedAt: lastUpdatedAt,
                        now: context.date,
                        locale: locale
                    )
                }
            } else if let startedAt = task.startedAt {
                ProgressView()
                    .controlSize(.mini)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Running (\(formatSessionDuration(context.date.timeIntervalSince(startedAt))))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                ProgressView()
                    .controlSize(.mini)
                Text("Waiting for output…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if let fileSize = displayedSnapshot?.fileSize, fileSize > 0 {
                Text(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let log = displayedSnapshot, !log.text.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if log.isTruncated {
                            Text("Showing latest log output")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }

                        Text(log.text)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)

                        Color.clear
                            .frame(height: 1)
                            .id("background-task-log-bottom")
                    }
                    .padding(12)
                }
                .onAppear {
                    proxy.scrollTo("background-task-log-bottom", anchor: .bottom)
                }
                .onChange(of: log.text.utf8.count) { _, _ in
                    proxy.scrollTo("background-task-log-bottom", anchor: .bottom)
                }
            }
        } else {
            VStack(spacing: 8) {
                if task.logFileURL != nil {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(placeholderMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
        }
    }

    private var placeholderMessage: LocalizedStringKey {
        if task.logFileURL == nil {
            return "No log file for this task."
        }
        return displayedSnapshot != nil ? "Waiting for output…" : "Loading task log…"
    }
}

private func backgroundTaskIconName(for kind: BackgroundTaskKind) -> String {
    switch kind {
    case .command: "terminal"
    case .daemon: "server.rack"
    case .timer: "timer"
    case .cron: "clock.arrow.2.circlepath"
    case .workflow: "flowchart"
    case .other: "gearshape"
    }
}

private func backgroundTaskKindBadge(
    for kind: BackgroundTaskKind,
    locale: Locale
) -> String? {
    switch kind {
    case .command: nil
    case .daemon: String(localized: "Daemon", locale: locale)
    case .timer: String(localized: "Timer", locale: locale)
    case .cron: String(localized: "Cron", locale: locale)
    case .workflow: String(localized: "Workflow", locale: locale)
    case .other(let name): name
    }
}

#Preview("Subagent Activity Popover") {
    let now = Date()
    let sampleInvocation = AgySubagentInvocation(
        id: "sub-1",
        role: "Codebase Researcher",
        typeName: "research",
        prompt: "Inspect SessionRailView and TimelineViews for subagent integration points.",
        model: "inherit",
        workspace: "inherit",
        status: .completed
    )
    let sampleSnapshot = SubagentTranscriptSnapshot(
        steps: [
            SubagentTranscriptStep(
                stepIndex: 1,
                createdAt: now.addingTimeInterval(-34),
                thinkingTitle: "Inspecting SessionRailView",
                thinkingBody: "Looking at how SessionSubagentsSection renders active turn subagents and where to attach a popover.",
                toolCalls: [
                    SubagentToolCallSummary(id: "1-0", name: "read_file", detail: "SessionRailView.swift"),
                    SubagentToolCallSummary(id: "1-1", name: "run_command", detail: "Search popover usage")
                ],
                message: nil
            ),
            SubagentTranscriptStep(
                stepIndex: 4,
                createdAt: now.addingTimeInterval(-8),
                thinkingTitle: "Checking transcript format",
                thinkingBody: "Verifying PLANNER_RESPONSE and GENERIC entries in transcript.jsonl.",
                toolCalls: [
                    SubagentToolCallSummary(id: "4-0", name: "read_file", detail: "SessionCost.swift")
                ],
                message: nil
            )
        ],
        totalStepCount: 6,
        lastUpdatedAt: now.addingTimeInterval(-8),
        model: "gemini-4-neon-medium"
    )
    SubagentActivityPopoverView(
        sessionId: "parent-session",
        subagent: sampleInvocation,
        allSubagents: [sampleInvocation],
        previewSnapshot: sampleSnapshot
    )
}

// MARK: - Previews

#Preview("Session Rail - Subagents") {
    let sampleSession = SessionState(
        sessionId: "0294816f-9d90-4ded-bc6b-f09088871e1c",
        cwd: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f",
        title: "Investigate subagent support",
        timeline: [
            .userMessage(id: "u1", text: "Check ACP subagent support and update tests."),
            .toolCall(
                ToolCallState(
                    toolCallId: "sub-1",
                    name: "invoke_subagent",
                    title: "Run invoke_subagent",
                    kind: "other",
                    status: .completed,
                    rawInput: .object([
                        "TypeName": .string("research"),
                        "Role": .string("Codebase Researcher"),
                        "Prompt": .string("Inspect SessionRailView and TimelineViews for subagent integration points.")
                    ]),
                    outputText: nil
                )
            ),
            .toolCall(
                ToolCallState(
                    toolCallId: "sub-2",
                    name: "invoke_subagent",
                    title: "Run invoke_subagent",
                    kind: "other",
                    status: .completed,
                    rawInput: .object([
                        "TypeName": .string("self"),
                        "Role": .string("Unit Test Author"),
                        "Model": .string("flash"),
                        "Workspace": .string("branch"),
                        "Prompt": .string("Add unit tests for agySubagentInvocation and activeTurnSubagents.")
                    ]),
                    outputText: nil
                )
            ),
            .toolCall(
                ToolCallState(
                    toolCallId: "sub-3",
                    name: "invoke_subagent",
                    title: "Run invoke_subagent",
                    kind: "other",
                    status: .completed,
                    rawInput: .object([
                        "TypeName": .string("research"),
                        "Role": .string("Altitude Reviewer"),
                        "Model": .string("flash"),
                        "Prompt": .string("Waiting for transcript log.")
                    ]),
                    outputText: nil
                )
            )
        ],
        usage: ACPUsage(used: 48_000, size: 1_048_576),
        isRunning: true,
        gitBranch: "feat/subagent-rail"
    )
    let now = Date()
    SessionRailView(
        session: sampleSession,
        repositoryName: "hypergravity",
        skipPermissionPrompts: false,
        previewChanges: SessionChangesSummary(files: []),
        previewSubagentLastUpdatedAt: [
            "sub-1": now.addingTimeInterval(-12),
            "sub-2": now.addingTimeInterval(-125)
        ],
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 640)
}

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
        lastPromptUsage: ACPPromptUsage(
            inputTokens: 28_000,
            outputTokens: 310,
            thoughtTokens: 120,
            cachedReadTokens: 140_000,
            cachedWriteTokens: 0,
            totalTokens: 168_310
        ),
        responseMetrics: SessionResponseMetrics(
            samples: [
                ResponseMetricsSample(timeToFirstToken: 1.42, outputTokens: 480, generationDuration: 4.5),
                ResponseMetricsSample(timeToFirstToken: 0.86, outputTokens: 310, generationDuration: 2.8)
            ]
        ),
        gitBranch: "hypergravity/brisk-summit-ab5f",
        isWorktree: true
    )

    SessionRailView(
        session: sampleSession,
        repositoryName: "hypergravity",
        skipPermissionPrompts: false,
        pullRequests: [
            GitHubPullRequest(
                number: 59,
                title: "Show live GitHub pull request status in session rail",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/59")!,
                status: .inMergeQueue(position: 2),
                headRefName: "hypergravity/brisk-summit-ab5f",
                checks: PullRequestChecksSummary(passed: 28, failed: 0, pending: 8, skipped: 1)
            )
        ],
        previewChanges: SessionChangesSummary(files: [
            FileChangeSummary(
                path: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/ContentView.swift",
                addedLines: 5,
                removedLines: 2,
                isNewFile: false
            ),
            FileChangeSummary(
                path: "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f/HypergravityKit/Sources/HypergravityKit/SessionRailView.swift",
                addedLines: 5,
                removedLines: 0,
                isNewFile: true
            )
        ]),
        previewCost: SessionCostSummary(
            mainCostUSD: 0.18,
            subagentsCostUSD: 0.06,
            subagentCount: 2,
            hasPricedSteps: true,
            hasUnpricedModels: false
        ),
        previewContextBreakdown: SessionContextBreakdown(
            totalUsedTokens: 168_000,
            contextWindowSize: 1_048_576,
            segments: [
                ContextBreakdownSegment(category: .systemAndTools, tokens: 18_400),
                ContextBreakdownSegment(category: .toolCalls, tokens: 121_500),
                ContextBreakdownSegment(category: .agentResponses, tokens: 24_200),
                ContextBreakdownSegment(category: .userMessages, tokens: 3_900),
            ],
            compactionCount: 0,
            lastTurnUsage: nil
        ),
        previewDuration: SessionDurationSummary(
            firstMessageAt: Date().addingTimeInterval(-1_215),
            lastMessageAt: Date().addingTimeInterval(-180)
        ),
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 1100)
}

#Preview("Pull Request Statuses") {
    VStack(alignment: .leading, spacing: 16) {
        SessionPullRequestSection(
            pullRequests: [
                GitHubPullRequest(
                    number: 61,
                    title: "WIP: Refactor session rail layout",
                    url: URL(string: "https://github.com/noughts/hypergravity/pull/61")!,
                    status: .draft,
                    headRefName: "hypergravity/draft"
                )
            ],
            onRefresh: {}
        )
        Divider()
        SessionPullRequestSection(
            pullRequests: [
                GitHubPullRequest(
                    number: 60,
                    title: "Add live PR status section",
                    url: URL(string: "https://github.com/noughts/hypergravity/pull/60")!,
                    status: .open,
                    mergeableState: .conflicting,
                    headRefName: "hypergravity/open",
                    checks: PullRequestChecksSummary(passed: 24, failed: 2, pending: 10, skipped: 1)
                )
            ],
            onRefresh: {}
        )
        Divider()
        SessionPullRequestSection(
            pullRequests: [
                GitHubPullRequest(
                    number: 59,
                    title: "Queue PR for merge",
                    url: URL(string: "https://github.com/noughts/hypergravity/pull/59")!,
                    status: .inMergeQueue(position: 1),
                    headRefName: "hypergravity/queue",
                    checks: PullRequestChecksSummary(passed: 36, failed: 0, pending: 0, skipped: 1)
                )
            ],
            onRefresh: {}
        )
        Divider()
        SessionPullRequestSection(
            pullRequests: [
                GitHubPullRequest(
                    number: 58,
                    title: "Enlarge session rail fonts by one step",
                    url: URL(string: "https://github.com/noughts/hypergravity/pull/58")!,
                    status: .merged,
                    headRefName: "hypergravity/merged"
                )
            ],
            onRefresh: {}
        )
        Divider()
        SessionPullRequestSection(
            pullRequests: [
                GitHubPullRequest(
                    number: 57,
                    title: "Closed experiment",
                    url: URL(string: "https://github.com/noughts/hypergravity/pull/57")!,
                    status: .closed,
                    headRefName: "hypergravity/closed"
                )
            ],
            onRefresh: {}
        )
    }
    .padding(16)
    .frame(width: 280)
}

#Preview("Multiple Pull Requests") {
    SessionPullRequestSection(
        pullRequests: [
            GitHubPullRequest(
                number: 102,
                title: "Display multiple pull requests in session rail",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/102")!,
                status: .open,
                headRefName: "hypergravity/multi-pr",
                checks: PullRequestChecksSummary(passed: 18, failed: 0, pending: 4, skipped: 0)
            ),
            GitHubPullRequest(
                number: 415,
                title: "Support multi-PR API response in companion repo",
                url: URL(string: "https://github.com/noughts/companion/pull/415")!,
                status: .draft,
                mergeableState: .conflicting,
                headRefName: "feat/multi-pr"
            ),
            GitHubPullRequest(
                number: 99,
                title: "Prepare PR reference parsing helpers",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/99")!,
                status: .merged,
                headRefName: "hypergravity/pr-refs"
            )
        ],
        onRefresh: {}
    )
    .padding(16)
    .frame(width: 280)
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
        previewChanges: SessionChangesSummary(files: []),
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 500)
}

#Preview("Context Breakdown Popover") {
    SessionContextBreakdownPopoverView(
        breakdown: SessionContextBreakdown(
            totalUsedTokens: 168_000,
            contextWindowSize: 1_048_576,
            segments: [
                ContextBreakdownSegment(category: .systemAndTools, tokens: 18_400),
                ContextBreakdownSegment(category: .toolCalls, tokens: 121_500),
                ContextBreakdownSegment(category: .agentResponses, tokens: 24_200),
                ContextBreakdownSegment(category: .userMessages, tokens: 3_900),
            ],
            compactionCount: 1,
            lastTurnUsage: nil
        )
    )
}

#Preview("Session Rail - Background Tasks") {
    let now = Date()
    let session = SessionState(
        sessionId: "sess-bg-001",
        cwd: "/Users/noughts/Developer/hypergravity",
        title: "Optimize Session Rail Resizing",
        isRunning: true,
        gitBranch: "hypergravity/silver-falcon-dc7e",
        isWorktree: true
    )

    SessionRailView(
        session: session,
        repositoryName: "hypergravity",
        skipPermissionPrompts: false,
        previewChanges: SessionChangesSummary(files: []),
        previewBackgroundTasks: [
            BackgroundTaskInfo(
                taskId: "sess-bg-001/task-164",
                kind: .command,
                title: "Profile resize benchmark with xctrace",
                detail: "xcrun xctrace record --template 'Time Profiler' --attach 6060 --time-limit 5s",
                startedAt: now.addingTimeInterval(-42),
                logFileURL: URL(fileURLWithPath: "/tmp/task-164.log")
            ),
            BackgroundTaskInfo(
                taskId: "sess-bg-001/task-165",
                kind: .daemon,
                title: "Dev server startup",
                detail: "npm run dev",
                startedAt: now.addingTimeInterval(-320),
                logFileURL: URL(fileURLWithPath: "/tmp/task-165.log")
            ),
            BackgroundTaskInfo(
                taskId: "sess-bg-001/task-166",
                kind: .cron,
                title: "Check CI status every 5 minutes",
                detail: "Cron: */5 * * * *, Prompt: Check CI status every 5 minutes",
                startedAt: now.addingTimeInterval(-125),
                logFileURL: nil
            )
        ],
        onSelectConfigOption: { _, _ in }
    )
    .frame(width: 280, height: 640)
}

#Preview("Background Task Log Popover") {
    let now = Date()
    let sampleTask = BackgroundTaskInfo(
        taskId: "sess-bg-001/task-164",
        kind: .command,
        title: "Profile resize benchmark with xctrace",
        detail: "xcrun xctrace record --template 'Time Profiler' --attach 6060 --time-limit 5s --output bench.trace",
        startedAt: now.addingTimeInterval(-42),
        logFileURL: URL(fileURLWithPath: "/tmp/task-164.log")
    )
    let sampleSnapshot = BackgroundTaskLogSnapshot(
        text: """
        Attaching xctrace to PID=6060
        Starting recording with the Time Profiler template.
        BENCH_INFO pid=6060 materializedNSTextViews=149
        BENCH_STEP 10/40 avg=18.2ms
        BENCH_STEP 20/40 avg=17.9ms
        """,
        isTruncated: false,
        lastUpdatedAt: now.addingTimeInterval(-3),
        fileSize: 1842
    )
    BackgroundTaskLogPopoverView(
        task: sampleTask,
        previewSnapshot: sampleSnapshot
    )
}

#Preview("Cost Section States") {
    VStack(alignment: .leading, spacing: 16) {
        SessionCostSection(
            summary: SessionCostSummary(
                mainCostUSD: 0.18,
                subagentsCostUSD: 0.06,
                subagentCount: 2,
                hasPricedSteps: true,
                hasUnpricedModels: false
            ),
            fallbackCost: nil
        )
        Divider()
        SessionCostSection(
            summary: SessionCostSummary(
                mainCostUSD: 0,
                subagentsCostUSD: 0,
                subagentCount: 1,
                hasPricedSteps: false,
                hasUnpricedModels: true
            ),
            fallbackCost: nil
        )
        Divider()
        SessionCostSection(
            summary: nil,
            fallbackCost: nil
        )
    }
    .padding(16)
    .frame(width: 280)
}

#Preview("Changes Section States") {
    let changes = SessionChangesSummary(files: [
        FileChangeSummary(path: "/repo/Sources/SessionRailView.swift", addedLines: 115, removedLines: 2, isNewFile: false)
    ])
    VStack(alignment: .leading, spacing: 16) {
        SessionChangesSection(
            summary: changes,
            cwd: "/repo",
            isRunning: false,
            canSendPrompt: true,
            onRefresh: {},
            onCreateAndMergePullRequest: {}
        )
        Divider()
        SessionChangesSection(
            summary: changes,
            cwd: "/repo",
            isRunning: true,
            canSendPrompt: true,
            onRefresh: {},
            onCreateAndMergePullRequest: {}
        )
        Divider()
        SessionChangesSection(
            summary: SessionChangesSummary(files: []),
            cwd: "/repo",
            isRunning: false,
            canSendPrompt: true,
            onRefresh: {},
            onCreateAndMergePullRequest: {}
        )
    }
    .padding(16)
    .font(.title3)
    .frame(width: 280)
}

#Preview("File Change Diff Popover") {
    let sampleFile = FileChangeSummary(
        path: "/repo/Sources/TerritoryMapLayers.swift",
        addedLines: 4,
        removedLines: 2,
        isNewFile: false
    )
    let sampleDiff = parseUnifiedDiff("""
    diff --git a/Sources/TerritoryMapLayers.swift b/Sources/TerritoryMapLayers.swift
    index 1111111..2222222 100644
    --- a/Sources/TerritoryMapLayers.swift
    +++ b/Sources/TerritoryMapLayers.swift
    @@ -18,7 +18,9 @@ struct TerritoryMapLayers {
         func opacity(for level: Int) -> Double {
    -        let base = 0.25
    -        return min(1.0, base * Double(level))
    +        let clampedLevel = max(0, level)
    +        let base = 0.22
    +        return min(0.88, base * Double(clampedLevel))
         }
     }
    """)
    FileChangeDiffPopoverView(
        file: sampleFile,
        cwd: "/repo",
        previewContent: sampleDiff
    )
}
