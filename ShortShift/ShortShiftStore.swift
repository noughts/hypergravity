import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum ConnectionState: Equatable {
    case connecting
    case ready(serverName: String, serverVersion: String, promptCapabilities: ACPPromptCapabilities)
    case failed(String)
}

@MainActor
@Observable
final class ShortShiftStore {
    var connectionState: ConnectionState = .connecting
    var sessions: [ACPSessionSummary] = []
    var activeSession: SessionState?
    var selectedWorkspacePath: String
    var useWorktreeForNewSession: Bool {
        didSet {
            UserDefaults.standard.set(useWorktreeForNewSession, forKey: "ShortShift.useWorktreeForNewSession")
        }
    }
    var selectedWorkspaceGitInfo: GitWorkspaceInspection = .notGit
    var composerText: String = ""
    var composerImages: [ACPImageContent] = []
    var isLoadingSession: Bool = false
    var draftErrorMessage: String?

    private var client: ACPProcessClient?
    private var eventLoopTask: Task<Void, Never>?
    private var activePromptTask: Task<Void, Never>?
    private var workspaceInspectionTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private var cachedSlashCommands: [ACPSlashCommand] = []
    private var cachedConfigOptions: [ACPConfigOption] = []
    private var pendingConfigOverrides: [String: String] = [:]
    private var resolvedWorkspaceRoots: [String: String] = [:]
    private var minConfigEventSequence: [String: UInt64] = [:]

    init() {
        let savedPath = UserDefaults.standard.string(forKey: "ShortShift.selectedWorkspacePath")
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            self.selectedWorkspacePath = savedPath
        } else {
            self.selectedWorkspacePath = FileManager.default.homeDirectoryForCurrentUser.path
        }
        self.useWorktreeForNewSession = UserDefaults.standard.bool(forKey: "ShortShift.useWorktreeForNewSession")

        self.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.disconnect()
            }
        }

        refreshSelectedWorkspaceGitInfo()
    }

    var filteredSlashCommands: [ACPSlashCommand] {
        let commands = activeSession?.availableCommands ?? cachedSlashCommands
        return filterSlashCommands(commands, for: composerText)
    }

    var recentWorkspaces: [String] {
        recentWorkspaceDirectories(
            from: sessions,
            selectedPath: selectedWorkspacePath,
            resolvedRoots: resolvedWorkspaceRoots
        )
    }

    var canCreateWorktreeForSelectedWorkspace: Bool {
        selectedWorkspaceGitInfo.isGitRepository
    }

    var draftConfigOptions: [ACPConfigOption] {
        applyConfigOverrides(cachedConfigOptions, overrides: pendingConfigOverrides)
    }

    var supportsImagePrompt: Bool {
        if case .ready(_, _, let promptCapabilities) = connectionState {
            return promptCapabilities.image
        }
        return false
    }

    func connect() async {
        disconnect()
        connectionState = .connecting

        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            connectionState = .failed(ACPClientError.executableNotFound.localizedDescription)
            return
        }

        let newClient = ACPProcessClient(executablePath: agyPath)
        self.client = newClient

        do {
            try await newClient.start()
            startEventLoop(for: newClient)
            let initResult = try await newClient.initialize()
            connectionState = .ready(
                serverName: initResult.serverName,
                serverVersion: initResult.serverVersion,
                promptCapabilities: initResult.promptCapabilities
            )
            await refreshSessions()
            if activeSession == nil, let latest = sessions.first {
                await selectSession(latest)
            }
        } catch {
            connectionState = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        activePromptTask?.cancel()
        activePromptTask = nil
        eventLoopTask?.cancel()
        eventLoopTask = nil
        workspaceInspectionTask?.cancel()
        workspaceInspectionTask = nil
        minConfigEventSequence.removeAll()
        if let existing = client {
            Task { await existing.stop() }
        }
        client = nil
    }

    func refreshSessions() async {
        guard let client else { return }
        do {
            sessions = try await client.listSessions()
            await resolveSessionWorkspaceRoots(for: sessions)
        } catch {
            // Keep existing sessions if refresh transiently fails
        }
    }

    func startNewSessionDraft() {
        activeSession = nil
        draftErrorMessage = nil
        pendingConfigOverrides = [:]
        if let latestCwd = sessions.first?.cwd, !latestCwd.isEmpty,
           UserDefaults.standard.string(forKey: "ShortShift.selectedWorkspacePath") == nil {
            selectedWorkspacePath = resolvedWorkspaceRoots[latestCwd] ?? latestCwd
        }
        refreshSelectedWorkspaceGitInfo()
        Task { await refreshSessions() }
    }

    func selectWorkspaceDirectory(_ path: String) {
        selectedWorkspacePath = path
        draftErrorMessage = nil
        UserDefaults.standard.set(path, forKey: "ShortShift.selectedWorkspacePath")
        refreshSelectedWorkspaceGitInfo()
    }

    func createNewSession(cwd: String? = nil) async {
        guard let client else { return }
        let baseCwd = cwd ?? selectedWorkspacePath
        let desiredConfigOptions = draftConfigOptions
        draftErrorMessage = nil
        isLoadingSession = true
        defer { isLoadingSession = false }

        do {
            let targetCwd: String
            let gitBranch: String?
            let isWorktree: Bool

            let baseInspection = await inspectGitWorkspace(at: baseCwd)
            if cwd == nil && useWorktreeForNewSession && baseInspection.isGitRepository {
                let worktree = try await createGitWorktree(for: baseCwd, inspection: baseInspection)
                targetCwd = worktree.worktreePath
                gitBranch = worktree.branchName
                isWorktree = true
                resolvedWorkspaceRoots[worktree.worktreePath] = worktree.repositoryRoot
            } else {
                targetCwd = baseCwd
                gitBranch = baseInspection.currentBranch
                isWorktree = baseInspection.isLinkedWorktree
            }

            let created = try await client.newSession(cwd: targetCwd)
            var configOptions = created.configOptions

            for update in orderedConfigOptionUpdates(from: desiredConfigOptions) {
                guard shouldApplyConfigOptionUpdate(update, to: configOptions) else {
                    continue
                }
                if let updated = try? await client.setConfigOption(
                    sessionId: created.sessionId,
                    configId: update.configId,
                    value: update.value
                ), !updated.isEmpty {
                    configOptions = updated
                }
            }

            pendingConfigOverrides = [:]
            if !configOptions.isEmpty {
                cachedConfigOptions = configOptions
            }
            minConfigEventSequence[created.sessionId] = await client.currentEventSequence()

            activeSession = SessionState(
                sessionId: created.sessionId,
                cwd: targetCwd,
                title: "New Conversation",
                configOptions: configOptions,
                availableCommands: cachedSlashCommands,
                gitBranch: gitBranch,
                isWorktree: isWorktree
            )
            await refreshSessions()
        } catch {
            draftErrorMessage = error.localizedDescription
            if activeSession != nil {
                setSessionError(error.localizedDescription)
            }
        }
    }

    func selectSession(_ summary: ACPSessionSummary) async {
        guard let client else { return }
        if activeSession?.sessionId == summary.sessionId { return }

        isLoadingSession = true
        defer { isLoadingSession = false }

        let targetCwd = summary.cwd.isEmpty ? selectedWorkspacePath : summary.cwd
        activeSession = SessionState(
            sessionId: summary.sessionId,
            cwd: targetCwd,
            title: summary.displayTitle,
            availableCommands: cachedSlashCommands
        )

        async let gitInspectionTask = inspectGitWorkspace(at: targetCwd)

        do {
            let loaded = try await client.loadSession(sessionId: summary.sessionId, cwd: targetCwd)
            let gitInfo = await gitInspectionTask
            if !loaded.configOptions.isEmpty {
                cachedConfigOptions = loaded.configOptions
            }
            if let current = activeSession, current.sessionId == summary.sessionId {
                activeSession = SessionState(
                    sessionId: loaded.sessionId,
                    cwd: current.cwd,
                    title: current.title,
                    timeline: current.timeline,
                    configOptions: loaded.configOptions.isEmpty ? current.configOptions : loaded.configOptions,
                    availableCommands: current.availableCommands,
                    usage: current.usage,
                    pendingPermissions: current.pendingPermissions,
                    isRunning: false,
                    errorMessage: nil,
                    gitBranch: gitInfo.currentBranch,
                    isWorktree: gitInfo.isLinkedWorktree
                )
            }
        } catch {
            setSessionError(error.localizedDescription)
        }
    }

    func deleteSession(_ summary: ACPSessionSummary) async {
        guard let client else { return }
        do {
            try await client.deleteConversation(sessionId: summary.sessionId)
            sessions.removeAll { $0.sessionId == summary.sessionId }
            if activeSession?.sessionId == summary.sessionId {
                startNewSessionDraft()
            }
            if !summary.cwd.isEmpty {
                Task { await removeGitWorktreeIfClean(at: summary.cwd) }
            }
        } catch {
            setSessionError(error.localizedDescription)
        }
    }

    func sendCurrentPrompt() {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagesToSend = supportsImagePrompt ? composerImages : []
        guard (!trimmed.isEmpty || !imagesToSend.isEmpty), let client else { return }
        composerText = ""
        composerImages = []

        activePromptTask = Task { [weak self] in
            guard let self else { return }
            if self.activeSession == nil {
                await self.createNewSession()
            }
            guard let session = self.activeSession else {
                if self.composerText.isEmpty {
                    self.composerText = trimmed
                }
                if self.composerImages.isEmpty {
                    self.composerImages = imagesToSend
                }
                return
            }

            let userItem = TimelineItem.userMessage(
                id: "user-\(UUID().uuidString)",
                text: trimmed,
                images: imagesToSend
            )
            self.activeSession = SessionState(
                sessionId: session.sessionId,
                cwd: session.cwd,
                title: session.title,
                timeline: session.timeline + [userItem],
                configOptions: session.configOptions,
                availableCommands: session.availableCommands,
                usage: session.usage,
                pendingPermissions: session.pendingPermissions,
                isRunning: true,
                errorMessage: nil,
                gitBranch: session.gitBranch,
                isWorktree: session.isWorktree
            )

            do {
                try await client.sendPrompt(
                    sessionId: session.sessionId,
                    text: trimmed,
                    images: imagesToSend
                )
            } catch {
                self.appendError(error.localizedDescription)
            }

            if let current = self.activeSession, current.sessionId == session.sessionId {
                self.activeSession = SessionState(
                    sessionId: current.sessionId,
                    cwd: current.cwd,
                    title: current.title,
                    timeline: current.timeline,
                    configOptions: current.configOptions,
                    availableCommands: current.availableCommands,
                    usage: current.usage,
                    pendingPermissions: [],
                    isRunning: false,
                    errorMessage: current.errorMessage,
                    gitBranch: current.gitBranch,
                    isWorktree: current.isWorktree
                )
            }
            await self.refreshSessions()
        }
    }

    func cancelActiveTurn() {
        guard let client, let sessionId = activeSession?.sessionId else { return }
        Task {
            try? await client.cancelSession(sessionId: sessionId)
        }
    }

    func setConfigOption(configId: String, value: String) {
        guard let sessionId = activeSession?.sessionId else {
            pendingConfigOverrides[configId] = value
            return
        }
        guard let client else { return }
        Task {
            do {
                let updated = try await client.setConfigOption(
                    sessionId: sessionId,
                    configId: configId,
                    value: value
                )
                minConfigEventSequence[sessionId] = await client.currentEventSequence()
                if !updated.isEmpty {
                    cachedConfigOptions = updated
                }
                if !updated.isEmpty, let current = activeSession, current.sessionId == sessionId {
                    activeSession = applySessionUpdate(.configOptionUpdate(updated), to: current)
                }
            } catch {
                setSessionError(error.localizedDescription)
            }
        }
    }

    func respondToPermission(_ request: ACPPermissionRequest, optionId: String) {
        guard let client else { return }
        if let current = activeSession {
            let remaining = current.pendingPermissions.filter { $0.id != request.id }
            activeSession = SessionState(
                sessionId: current.sessionId,
                cwd: current.cwd,
                title: current.title,
                timeline: current.timeline,
                configOptions: current.configOptions,
                availableCommands: current.availableCommands,
                usage: current.usage,
                pendingPermissions: remaining,
                isRunning: current.isRunning,
                errorMessage: current.errorMessage,
                gitBranch: current.gitBranch,
                isWorktree: current.isWorktree
            )
        }
        Task {
            do {
                try await client.respondToPermission(requestID: request.requestID, optionId: optionId)
            } catch {
                setSessionError(error.localizedDescription)
            }
        }
    }

    func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Workspace"
        panel.directoryURL = URL(fileURLWithPath: selectedWorkspacePath)

        if panel.runModal() == .OK, let url = panel.url {
            selectWorkspaceDirectory(url.path)
            if activeSession != nil {
                startNewSessionDraft()
            }
        }
    }

    func applySlashCommand(_ command: ACPSlashCommand) {
        composerText = "/\(command.name) "
    }

    func addComposerImages(_ images: [ACPImageContent]) {
        guard supportsImagePrompt, !images.isEmpty else { return }
        composerImages.append(contentsOf: images)
    }

    func removeComposerImage(id: String) {
        composerImages.removeAll { $0.id == id }
    }

    func chooseImages() {
        guard supportsImagePrompt else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "Attach"

        if panel.runModal() == .OK {
            let loaded = panel.urls.compactMap { loadImageAttachment(fromFileURL: $0) }
            addComposerImages(loaded)
        }
    }

    @discardableResult
    func pasteImagesFromPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        guard supportsImagePrompt else { return false }
        let images = extractImagesFromPasteboard(pasteboard)
        guard !images.isEmpty else { return false }
        addComposerImages(images)
        return true
    }

    func handleDroppedImageProviders(_ providers: [NSItemProvider]) -> Bool {
        guard supportsImagePrompt, !providers.isEmpty else { return false }
        let hasSupported = providers.contains {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        guard hasSupported else { return false }

        Task { [weak self] in
            let loaded = await loadImagesFromItemProviders(providers)
            guard let self, !loaded.isEmpty else { return }
            self.addComposerImages(loaded)
        }
        return true
    }

    // MARK: - Event Handling

    private func startEventLoop(for client: ACPProcessClient) {
        eventLoopTask?.cancel()
        eventLoopTask = Task { [weak self] in
            for await envelope in client.events {
                guard let self else { return }
                self.handleEvent(envelope)
            }
        }
    }

    private func handleEvent(_ envelope: ACPEventEnvelope) {
        switch envelope.event {
        case .sessionUpdate(let sessionId, let update):
            if case .availableCommandsUpdate(let commands) = update, !commands.isEmpty {
                cachedSlashCommands = commands
            }
            guard let current = activeSession, current.sessionId == sessionId else { return }
            if let minSeq = minConfigEventSequence[sessionId], envelope.sequence <= minSeq {
                switch update {
                case .configOptionUpdate, .currentModeUpdate:
                    return
                default:
                    break
                }
            }
            activeSession = applySessionUpdate(update, to: current)
            if case .configOptionUpdate(let options) = update, !options.isEmpty {
                cachedConfigOptions = options
            }

            if case .sessionInfoUpdate(let newTitle) = update,
               let newTitle,
               let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
                let old = sessions[idx]
                sessions[idx] = ACPSessionSummary(
                    sessionId: old.sessionId,
                    cwd: old.cwd,
                    title: newTitle,
                    updatedAt: old.updatedAt
                )
            }

        case .permissionRequest(let request):
            guard let current = activeSession, current.sessionId == request.sessionId else { return }
            activeSession = SessionState(
                sessionId: current.sessionId,
                cwd: current.cwd,
                title: current.title,
                timeline: current.timeline,
                configOptions: current.configOptions,
                availableCommands: current.availableCommands,
                usage: current.usage,
                pendingPermissions: current.pendingPermissions + [request],
                isRunning: current.isRunning,
                errorMessage: current.errorMessage,
                gitBranch: current.gitBranch,
                isWorktree: current.isWorktree
            )

        case .terminated(let code, let stderr):
            let message = ACPClientError.processTerminated(code: code, stderr: stderr).localizedDescription
            connectionState = .failed(message)
            if let current = activeSession {
                activeSession = SessionState(
                    sessionId: current.sessionId,
                    cwd: current.cwd,
                    title: current.title,
                    timeline: current.timeline,
                    configOptions: current.configOptions,
                    availableCommands: current.availableCommands,
                    usage: current.usage,
                    pendingPermissions: [],
                    isRunning: false,
                    errorMessage: message,
                    gitBranch: current.gitBranch,
                    isWorktree: current.isWorktree
                )
            }
        }
    }

    private func refreshSelectedWorkspaceGitInfo() {
        let targetPath = selectedWorkspacePath
        workspaceInspectionTask?.cancel()
        workspaceInspectionTask = Task { [weak self] in
            let info = await inspectGitWorkspace(at: targetPath)
            guard !Task.isCancelled, let self, self.selectedWorkspacePath == targetPath else { return }
            self.selectedWorkspaceGitInfo = info
        }
    }

    private func resolveSessionWorkspaceRoots(for sessions: [ACPSessionSummary]) async {
        let unresolvedPaths = Array(Set(
            sessions
                .map { $0.cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && resolvedWorkspaceRoots[$0] == nil }
        ))
        guard !unresolvedPaths.isEmpty else { return }

        await withTaskGroup(of: (String, String?).self) { group in
            for path in unresolvedPaths {
                group.addTask {
                    let info = await inspectGitWorkspace(at: path)
                    let root = info.isLinkedWorktree ? info.mainRepositoryRoot : nil
                    return (path, root)
                }
            }
            for await (path, root) in group {
                resolvedWorkspaceRoots[path] = root ?? path
            }
        }
    }

    private func appendError(_ message: String) {
        guard let current = activeSession else { return }
        let errorItem = TimelineItem.error(id: "err-\(UUID().uuidString)", text: message)
        activeSession = SessionState(
            sessionId: current.sessionId,
            cwd: current.cwd,
            title: current.title,
            timeline: current.timeline + [errorItem],
            configOptions: current.configOptions,
            availableCommands: current.availableCommands,
            usage: current.usage,
            pendingPermissions: current.pendingPermissions,
            isRunning: false,
            errorMessage: message,
            gitBranch: current.gitBranch,
            isWorktree: current.isWorktree
        )
    }

    private func setSessionError(_ message: String) {
        guard let current = activeSession else {
            connectionState = .failed(message)
            return
        }
        activeSession = SessionState(
            sessionId: current.sessionId,
            cwd: current.cwd,
            title: current.title,
            timeline: current.timeline,
            configOptions: current.configOptions,
            availableCommands: current.availableCommands,
            usage: current.usage,
            pendingPermissions: current.pendingPermissions,
            isRunning: current.isRunning,
            errorMessage: message,
            gitBranch: current.gitBranch,
            isWorktree: current.isWorktree
        )
    }
}
