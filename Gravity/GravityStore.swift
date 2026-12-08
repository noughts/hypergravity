import AppKit
import Foundation
import Observation

enum ConnectionState: Equatable {
    case connecting
    case ready(serverName: String, serverVersion: String)
    case failed(String)
}

@MainActor
@Observable
final class GravityStore {
    var connectionState: ConnectionState = .connecting
    var sessions: [ACPSessionSummary] = []
    var activeSession: SessionState?
    var selectedWorkspacePath: String
    var composerText: String = ""
    var isLoadingSession: Bool = false

    private var client: ACPProcessClient?
    private var eventLoopTask: Task<Void, Never>?
    private var activePromptTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private var cachedSlashCommands: [ACPSlashCommand] = []

    init() {
        let savedPath = UserDefaults.standard.string(forKey: "Gravity.selectedWorkspacePath")
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            self.selectedWorkspacePath = savedPath
        } else {
            self.selectedWorkspacePath = FileManager.default.homeDirectoryForCurrentUser.path
        }

        self.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.disconnect()
            }
        }
    }

    var filteredSlashCommands: [ACPSlashCommand] {
        guard let activeSession else { return [] }
        return filterSlashCommands(activeSession.availableCommands, for: composerText)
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
                serverVersion: initResult.serverVersion
            )
            await refreshSessions()
            if activeSession == nil {
                if let latest = sessions.first {
                    await selectSession(latest)
                } else {
                    await createNewSession()
                }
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
        if let existing = client {
            Task { await existing.stop() }
        }
        client = nil
    }

    func refreshSessions() async {
        guard let client else { return }
        do {
            sessions = try await client.listSessions()
        } catch {
            // Keep existing sessions if refresh transiently fails
        }
    }

    func createNewSession(cwd: String? = nil) async {
        guard let client else { return }
        let targetCwd = cwd ?? selectedWorkspacePath
        isLoadingSession = true
        defer { isLoadingSession = false }

        do {
            let created = try await client.newSession(cwd: targetCwd)
            activeSession = SessionState(
                sessionId: created.sessionId,
                cwd: targetCwd,
                title: "New Conversation",
                configOptions: created.configOptions,
                availableCommands: cachedSlashCommands
            )
            await refreshSessions()
        } catch {
            setSessionError(error.localizedDescription)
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

        do {
            let loaded = try await client.loadSession(sessionId: summary.sessionId, cwd: targetCwd)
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
                    errorMessage: nil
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
                activeSession = nil
                await createNewSession()
            }
        } catch {
            setSessionError(error.localizedDescription)
        }
    }

    func sendCurrentPrompt() {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client else { return }
        composerText = ""

        activePromptTask = Task { [weak self] in
            guard let self else { return }
            if self.activeSession == nil {
                await self.createNewSession()
            }
            guard let session = self.activeSession else { return }

            let userItem = TimelineItem.userMessage(
                id: "user-\(UUID().uuidString)",
                text: trimmed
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
                errorMessage: nil
            )

            do {
                try await client.sendPrompt(sessionId: session.sessionId, text: trimmed)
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
                    errorMessage: current.errorMessage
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
        guard let client, let sessionId = activeSession?.sessionId else { return }
        Task {
            do {
                let updated = try await client.setConfigOption(
                    sessionId: sessionId,
                    configId: configId,
                    value: value
                )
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
                errorMessage: current.errorMessage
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
            selectedWorkspacePath = url.path
            UserDefaults.standard.set(url.path, forKey: "Gravity.selectedWorkspacePath")
            Task {
                await createNewSession(cwd: url.path)
            }
        }
    }

    func applySlashCommand(_ command: ACPSlashCommand) {
        composerText = "/\(command.name) "
    }

    // MARK: - Event Handling

    private func startEventLoop(for client: ACPProcessClient) {
        eventLoopTask?.cancel()
        eventLoopTask = Task { [weak self] in
            for await event in client.events {
                guard let self else { return }
                self.handleEvent(event)
            }
        }
    }

    private func handleEvent(_ event: ACPEvent) {
        switch event {
        case .sessionUpdate(let sessionId, let update):
            if case .availableCommandsUpdate(let commands) = update, !commands.isEmpty {
                cachedSlashCommands = commands
            }
            guard let current = activeSession, current.sessionId == sessionId else { return }
            activeSession = applySessionUpdate(update, to: current)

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
                errorMessage: current.errorMessage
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
                    errorMessage: message
                )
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
            errorMessage: message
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
            errorMessage: message
        )
    }
}
