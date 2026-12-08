import Foundation

nonisolated enum TimelineItem: Identifiable, Equatable, Sendable {
    case userMessage(id: String, text: String, timestamp: Date? = nil)
    case agentMessage(id: String, text: String, timestamp: Date? = nil)
    case agentThought(id: String, text: String, timestamp: Date? = nil)
    case toolCall(ToolCallState, timestamp: Date? = nil)
    case plan(id: String, entries: [PlanEntry], timestamp: Date? = nil)
    case error(id: String, text: String, timestamp: Date? = nil)

    var id: String {
        switch self {
        case .userMessage(let id, _, _): return id
        case .agentMessage(let id, _, _): return id
        case .agentThought(let id, _, _): return id
        case .toolCall(let state, _): return "tool-\(state.toolCallId)"
        case .plan(let id, _, _): return id
        case .error(let id, _, _): return id
        }
    }

    var timestamp: Date? {
        switch self {
        case .userMessage(_, _, let timestamp),
             .agentMessage(_, _, let timestamp),
             .agentThought(_, _, let timestamp),
             .toolCall(_, let timestamp),
             .plan(_, _, let timestamp),
             .error(_, _, let timestamp):
            return timestamp
        }
    }
}

nonisolated struct SessionState: Equatable, Sendable {
    let sessionId: String
    let cwd: String
    let title: String
    let timeline: [TimelineItem]
    let configOptions: [ACPConfigOption]
    let availableCommands: [ACPSlashCommand]
    let usage: ACPUsage?
    let pendingPermissions: [ACPPermissionRequest]
    let isRunning: Bool
    let errorMessage: String?
    let gitBranch: String?
    let isWorktree: Bool

    init(
        sessionId: String,
        cwd: String,
        title: String = "New Conversation",
        timeline: [TimelineItem] = [],
        configOptions: [ACPConfigOption] = [],
        availableCommands: [ACPSlashCommand] = [],
        usage: ACPUsage? = nil,
        pendingPermissions: [ACPPermissionRequest] = [],
        isRunning: Bool = false,
        errorMessage: String? = nil,
        gitBranch: String? = nil,
        isWorktree: Bool = false
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.title = title
        self.timeline = timeline
        self.configOptions = configOptions
        self.availableCommands = availableCommands
        self.usage = usage
        self.pendingPermissions = pendingPermissions
        self.isRunning = isRunning
        self.errorMessage = errorMessage
        self.gitBranch = gitBranch
        self.isWorktree = isWorktree
    }
}

nonisolated func applySessionUpdate(
    _ update: ACPSessionUpdate,
    to state: SessionState,
    receivedAt: Date? = nil
) -> SessionState {
    var timeline = state.timeline
    var title = state.title
    var configOptions = state.configOptions
    var availableCommands = state.availableCommands
    var usage = state.usage

    switch update {
    case .userMessageChunk(let chunk):
        guard !chunk.isEmpty else { return state }
        if case .userMessage(let id, let existing, let timestamp) = timeline.last {
            timeline[timeline.count - 1] = .userMessage(id: id, text: existing + chunk, timestamp: timestamp)
        } else {
            timeline.append(.userMessage(id: "user-\(timeline.count)", text: chunk, timestamp: receivedAt))
        }

    case .agentMessageChunk(let chunk):
        guard !chunk.isEmpty else { return state }
        if case .agentMessage(let id, let existing, let timestamp) = timeline.last {
            timeline[timeline.count - 1] = .agentMessage(id: id, text: existing + chunk, timestamp: timestamp)
        } else {
            timeline.append(.agentMessage(id: "agent-\(timeline.count)", text: chunk, timestamp: receivedAt))
        }

    case .agentThoughtChunk(let chunk):
        guard !chunk.isEmpty else { return state }
        if case .agentThought(let id, let existing, let timestamp) = timeline.last {
            timeline[timeline.count - 1] = .agentThought(id: id, text: existing + chunk, timestamp: timestamp)
        } else {
            timeline.append(.agentThought(id: "thought-\(timeline.count)", text: chunk, timestamp: receivedAt))
        }

    case .toolCall(let incoming), .toolCallUpdate(let incoming):
        if let index = timeline.firstIndex(where: { item in
            if case .toolCall(let existing, _) = item {
                return existing.toolCallId == incoming.toolCallId
            }
            return false
        }) {
            if case .toolCall(let existing, let existingTimestamp) = timeline[index] {
                let merged = ToolCallState(
                    toolCallId: incoming.toolCallId,
                    name: incoming.name.isEmpty ? existing.name : incoming.name,
                    title: incoming.title.isEmpty ? existing.title : incoming.title,
                    kind: incoming.kind ?? existing.kind,
                    status: incoming.status,
                    inputText: incoming.inputText ?? existing.inputText,
                    outputText: incoming.outputText ?? existing.outputText
                )
                timeline[index] = .toolCall(merged, timestamp: existingTimestamp ?? receivedAt)
            }
        } else {
            timeline.append(.toolCall(incoming, timestamp: receivedAt))
        }

    case .configOptionUpdate(let options):
        if !options.isEmpty {
            configOptions = options
        }

    case .availableCommandsUpdate(let commands):
        availableCommands = commands

    case .usageUpdate(let newUsage):
        usage = newUsage

    case .sessionInfoUpdate(let newTitle):
        if let newTitle, !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = newTitle
        }

    case .currentModeUpdate(let modeId):
        configOptions = configOptions.map { option in
            guard option.id == "mode" else { return option }
            return ACPConfigOption(
                id: option.id,
                name: option.name,
                category: option.category,
                type: option.type,
                currentValue: modeId,
                options: option.options
            )
        }

    case .plan(let entries):
        guard !entries.isEmpty else { return state }
        if let index = timeline.lastIndex(where: {
            if case .plan = $0 { return true }
            return false
        }) {
            let existingTimestamp = timeline[index].timestamp
            timeline[index] = .plan(id: timeline[index].id, entries: entries, timestamp: existingTimestamp ?? receivedAt)
        } else {
            timeline.append(.plan(id: "plan-\(timeline.count)", entries: entries, timestamp: receivedAt))
        }

    case .ignored:
        return state
    }

    return SessionState(
        sessionId: state.sessionId,
        cwd: state.cwd,
        title: title,
        timeline: timeline,
        configOptions: configOptions,
        availableCommands: availableCommands,
        usage: usage,
        pendingPermissions: state.pendingPermissions,
        isRunning: state.isRunning,
        errorMessage: state.errorMessage,
        gitBranch: state.gitBranch,
        isWorktree: state.isWorktree
    )
}

nonisolated func formatTimelineTimestamp(
    _ date: Date,
    calendar: Calendar = .current
) -> String {
    let components = calendar.dateComponents([.hour, .minute, .second], from: date)
    let hour = components.hour ?? 0
    let minute = components.minute ?? 0
    let second = components.second ?? 0
    return String(format: "%02d:%02d:%02d", hour, minute, second)
}

nonisolated func resolveAgyExecutablePath(
    environment: [String: String],
    homeDirectory: String,
    isExecutable: (String) -> Bool
) -> String? {
    var candidates: [String] = []
    if let override = environment["AGY_PATH"], !override.isEmpty {
        candidates.append(override)
    }
    candidates.append("\(homeDirectory)/.local/bin/agy")
    candidates.append("/opt/homebrew/bin/agy")
    candidates.append("/usr/local/bin/agy")

    if let pathEnv = environment["PATH"] {
        for dir in pathEnv.split(separator: ":") {
            candidates.append("\(dir)/agy")
        }
    }

    var seen = Set<String>()
    for candidate in candidates where seen.insert(candidate).inserted {
        if isExecutable(candidate) {
            return candidate
        }
    }
    return nil
}

nonisolated func filterSlashCommands(
    _ commands: [ACPSlashCommand],
    for input: String
) -> [ACPSlashCommand] {
    guard input.hasPrefix("/") else { return [] }
    let query = String(input.dropFirst())
    if query.contains(" ") || query.contains("\n") {
        return []
    }
    if query.isEmpty {
        return Array(commands.prefix(8))
    }
    let lowered = query.lowercased()
    return Array(
        commands
            .filter { $0.name.lowercased().contains(lowered) || $0.description.lowercased().contains(lowered) }
            .prefix(8)
    )
}

nonisolated func formatTokenUsage(_ usage: ACPUsage) -> String {
    guard usage.size > 0 else { return "" }
    let percent = Int((Double(usage.used) / Double(usage.size) * 100.0).rounded())
    return "\(formatCompactCount(usage.used)) / \(formatCompactCount(usage.size)) (\(percent)%)"
}

private nonisolated func formatCompactCount(_ count: Int) -> String {
    if count >= 1_000_000 {
        return String(format: "%.1fM", Double(count) / 1_000_000.0)
    }
    if count >= 1_000 {
        return String(format: "%.1fk", Double(count) / 1_000.0)
    }
    return "\(count)"
}

nonisolated func recentWorkspaceDirectories(
    from sessions: [ACPSessionSummary],
    selectedPath: String,
    resolvedRoots: [String: String] = [:]
) -> [String] {
    var result: [String] = []
    var seen = Set<String>()

    for session in sessions {
        let rawPath = session.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { continue }
        let path = resolvedRoots[rawPath] ?? rawPath
        if !path.isEmpty && seen.insert(path).inserted {
            result.append(path)
        }
    }

    let trimmedSelected = selectedPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedSelected.isEmpty && seen.insert(trimmedSelected).inserted {
        result.insert(trimmedSelected, at: 0)
    }

    return result
}

nonisolated func applyConfigOverrides(
    _ options: [ACPConfigOption],
    overrides: [String: String]
) -> [ACPConfigOption] {
    guard !overrides.isEmpty else { return options }
    return options.map { option in
        guard let overrideValue = overrides[option.id] else { return option }
        return ACPConfigOption(
            id: option.id,
            name: option.name,
            category: option.category,
            type: option.type,
            currentValue: overrideValue,
            options: option.options
        )
    }
}
