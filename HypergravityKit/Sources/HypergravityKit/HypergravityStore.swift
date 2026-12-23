import AppKit
import Foundation
import Observation
import os
import UniformTypeIdentifiers

/// 入力欄のドラフト状態（テキストと添付画像）。
nonisolated struct ComposerDraft: Equatable, Sendable {
    var text: String
    var images: [ACPImageContent]

    init(text: String = "", images: [ACPImageContent] = []) {
        self.text = text
        self.images = images
    }

    var isEmpty: Bool {
        text.isEmpty && images.isEmpty
    }
}

/// 入力欄ドラフトを保持する対象画面の識別子。
nonisolated enum ComposerDraftKey: Hashable, Sendable {
    case newSession
    case session(String)

    init(sessionId: String?) {
        if let sessionId {
            self = .session(sessionId)
        } else {
            self = .newSession
        }
    }
}

/// ターン完了まで手元で保留しているプロンプト 1 件。
nonisolated struct QueuedPrompt: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let images: [ACPImageContent]

    init(id: UUID = UUID(), text: String, images: [ACPImageContent] = []) {
        self.id = id
        self.text = text
        self.images = images
    }
}

enum ConnectionState: Equatable {
    case connecting
    case ready(
        serverName: String,
        serverVersion: String,
        promptCapabilities: ACPPromptCapabilities,
        sessionCapabilities: ACPSessionCapabilities = ACPSessionCapabilities()
    )
    case failed(String)
}

@MainActor
@Observable
final class HypergravityStore {
    var connectionState: ConnectionState = .connecting
    var sessions: [ACPSessionSummary] = []
    var loadedSessions: [String: SessionState] = [:]
    var activeSessionId: String? {
        didSet {
            if !isSessionDetailObscured, let activeSessionId {
                markSessionRead(activeSessionId)
            }
        }
    }
    var unreadSessionIds: Set<String> = []
    /// ユーティリティ画面や複数選択などでセッション詳細が隠れているときは true。
    var isSessionDetailObscured: Bool = false {
        didSet {
            if !isSessionDetailObscured, let activeSessionId {
                markSessionRead(activeSessionId)
            }
        }
    }
    var loadingSessionIds: Set<String> = []
    var selectedWorkspacePath: String
    var favoriteWorkspaces: [String] {
        didSet {
            userDefaults.set(favoriteWorkspaces, forKey: "Hypergravity.favoriteWorkspaces")
        }
    }
    var useWorktreeForNewSession: Bool {
        didSet {
            userDefaults.set(useWorktreeForNewSession, forKey: "Hypergravity.useWorktreeForNewSession")
            if useWorktreeForNewSession && !oldValue {
                prefetchSelectedWorktreeRemote()
            }
        }
    }
    var showThoughts: Bool {
        didSet {
            userDefaults.set(showThoughts, forKey: "Hypergravity.showThoughts")
        }
    }
    var showFileDiffs: Bool {
        didSet {
            userDefaults.set(showFileDiffs, forKey: "Hypergravity.showFileDiffs")
        }
    }
    var showSessionRail: Bool {
        didSet {
            userDefaults.set(showSessionRail, forKey: "Hypergravity.showSessionRail")
        }
    }
    var thoughtTranslationStrategy: ThoughtTranslationStrategy {
        didSet {
            userDefaults.set(thoughtTranslationStrategy.rawValue, forKey: "Hypergravity.thoughtTranslationStrategy")
        }
    }
    var sendKeyBehavior: SendKeyBehavior {
        didSet {
            userDefaults.set(sendKeyBehavior.rawValue, forKey: "Hypergravity.sendKeyBehavior")
        }
    }
    /// アプリ起動中はシステムのアイドルスリープを抑止する（ディスプレイのスリープは許可）
    var preventSleepWhileRunning: Bool {
        didSet {
            guard preventSleepWhileRunning != oldValue else { return }
            userDefaults.set(preventSleepWhileRunning, forKey: "Hypergravity.preventSleepWhileRunning")
            updateSleepPreventionActivity()
        }
    }
    /// agy を --dangerously-skip-permissions 付きで起動する。起動フラグなので変更時は agy を再起動する
    var skipPermissionPrompts: Bool {
        didSet {
            guard skipPermissionPrompts != oldValue else { return }
            userDefaults.set(skipPermissionPrompts, forKey: "Hypergravity.skipPermissionPrompts")
            Task { await connect() }
        }
    }
    var defaultModel: String? {
        didSet {
            guard defaultModel != oldValue else { return }
            if let defaultModel, !defaultModel.isEmpty {
                userDefaults.set(defaultModel, forKey: "Hypergravity.defaultModel")
            } else {
                userDefaults.removeObject(forKey: "Hypergravity.defaultModel")
            }
            let targetOptions = configOptionsForModel(
                defaultModel,
                agentDefaultConfigOptions: agentDefaultConfigOptions,
                configOptionsByModel: configOptionsByModel
            )
            let reconciled = reconciledThoughtLevel(defaultThoughtLevel, forModelConfigOptions: targetOptions)
            if reconciled != defaultThoughtLevel {
                defaultThoughtLevel = reconciled
            }
            if targetOptions == nil, client != nil {
                Task { await loadModelConfigOptionsIfNeeded() }
            }
        }
    }
    var defaultThoughtLevel: String? {
        didSet {
            guard defaultThoughtLevel != oldValue else { return }
            if let defaultThoughtLevel, !defaultThoughtLevel.isEmpty {
                userDefaults.set(defaultThoughtLevel, forKey: "Hypergravity.defaultThoughtLevel")
            } else {
                userDefaults.removeObject(forKey: "Hypergravity.defaultThoughtLevel")
            }
        }
    }
    var archivedSessionIds: Set<String> {
        didSet {
            guard archivedSessionIds != oldValue else { return }
            if archivedSessionIds.isEmpty {
                userDefaults.removeObject(forKey: "Hypergravity.archivedSessionIds")
            } else {
                userDefaults.set(Array(archivedSessionIds).sorted(), forKey: "Hypergravity.archivedSessionIds")
            }
        }
    }
    private struct SelectedWorkspaceGitSnapshot {
        let path: String
        let info: GitWorkspaceInspection
        var branches: GitWorktreeBaseBranches
    }

    var queuedPromptsBySession: [String: [QueuedPrompt]] = [:]
    private var selectedWorkspaceGitSnapshot: SelectedWorkspaceGitSnapshot?
    var selectedWorkspaceGitInfo: GitWorkspaceInspection {
        selectedWorkspaceGitSnapshot?.path == selectedWorkspacePath
            ? (selectedWorkspaceGitSnapshot?.info ?? .notGit)
            : .notGit
    }
    var selectedWorkspaceBranches: GitWorktreeBaseBranches {
        selectedWorkspaceGitSnapshot?.path == selectedWorkspacePath
            ? (selectedWorkspaceGitSnapshot?.branches ?? .empty)
            : .empty
    }
    var selectedWorktreeBaseRef: String? {
        didSet {
            guard selectedWorktreeBaseRef != oldValue,
                  let refName = selectedWorktreeBaseRef, !refName.isEmpty,
                  let repoRoot = selectedWorkspaceGitInfo.canonicalRepositoryRoot
            else { return }
            saveWorktreeBaseRef(refName, for: repoRoot)
            prefetchSelectedWorktreeRemote()
        }
    }
    private var worktreeFetchRemoteByDirectory: [String: Bool]
    var fetchRemoteForWorktree: Bool {
        get {
            worktreeFetchRemoteByDirectory[normalizeWorkspacePath(selectedWorkspacePath)] ?? true
        }
        set {
            let key = normalizeWorkspacePath(selectedWorkspacePath)
            guard (worktreeFetchRemoteByDirectory[key] ?? true) != newValue else { return }
            worktreeFetchRemoteByDirectory[key] = newValue
            userDefaults.set(worktreeFetchRemoteByDirectory, forKey: Self.worktreeFetchRemoteByDirectoryKey)
            prefetchSelectedWorktreeRemote()
        }
    }
    var pullRequestsByCwd: [String: GitHubPullRequest] = [:]
    var pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest] = [:]
    var repositoriesByCwd: [String: Set<GitHubRepositoryRef>] = [:]
    var quotaUsage: QuotaUsage?
    var composerDrafts: [ComposerDraftKey: ComposerDraft] = [:]
    var transientErrorMessage: String?
    var isCreatingSession: Bool = false
    let thoughtTranslation = ThoughtTranslationCoordinator()

    static let sleepPreventionReason = "Prevent sleep while Hypergravity is running"

    private let userDefaults: UserDefaults
    @ObservationIgnored private var sleepPreventionActivity: NSObjectProtocol?
    private var client: ACPProcessClient?
    private var eventLoopTask: Task<Void, Never>?
    private var eventFlushTask: Task<Void, Never>?
    private let pendingEventBuffer = OSAllocatedUnfairLock(initialState: [ACPEventEnvelope]())
    private static let eventFlushInterval: Duration = .milliseconds(33)
    @ObservationIgnored private var loadingSessionStates: [String: SessionState] = [:]
    private var activePromptTasks: [String: Task<Void, Never>] = [:]
    /// ステア（実行中の追加 `session/prompt`）時に、`agy acp` が直前のリクエストへ即座に `end_turn` を返すため、
    /// 最新のプロンプト世代だけが完了処理・`isRunning = false`・次キュー送信を行うように識別する。
    private var activePromptTokens: [String: UUID] = [:]
    /// まだ `client.sendPrompt` が返っていないプロンプト世代。
    /// ステア送信がエラーで拒否されたときに、直前の実行中ターンが生存しているかを判定するために使う。
    private var inFlightPromptTokens: Set<UUID> = []
    private var workspaceInspectionTask: Task<Void, Never>?
    private var remotePrefetchTask: Task<Void, Never>?
    private let remotePrefetcher = GitRemotePrefetcher()
    private var modelConfigOptionsTask: Task<Void, Never>?
    private var sessionsRefreshTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private var cachedSlashCommands: [ACPSlashCommand] = []
    private var cachedConfigOptions: [ACPConfigOption] = []
    private var agentDefaultConfigOptions: [ACPConfigOption] = []
    private var configOptionsByModel: [String: [ACPConfigOption]] = [:]
    private var pendingConfigOverrides: [String: String] = [:]
    private var resolvedWorkspaceRoots: [String: String] = [:]
    private var minConfigEventSequence: [String: UInt64] = [:]
    /// agy keeps closed sessions in its `session/list` response until the ACP process restarts,
    /// even after `agy conversations clean` removed them from disk. Hide them from the list.
    private var deletedSessionIds: Set<String> = []
    /// `session/new` 直後は `agy` が最初のプロンプト受信まで `session/list` に含めないため、
    /// `session/list` に現れるまでの間だけ作成したセッション ID を新しい順で保持する。
    private var pendingSessionListIds: [String] = []
    private var pendingURLActions: [HypergravityURLAction] = []
    private var sessionsRefreshGeneration: UInt64 = 0
    private var pullRequestRefreshGeneration: UInt64 = 0
    private var quotaRefreshGeneration: UInt64 = 0
    private var pullRequestAutoFixRecordsByURL: [URL: PullRequestAutoFixRecord] = [:]
    private var autoFixTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var networkMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var lastNetworkPathSnapshot: NetworkPathSnapshot?
    @ObservationIgnored private var networkRecoveryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastLiveUpdateSequence: [String: UInt64] = [:]
    private static let networkRecoveryGracePeriod: Duration = .seconds(10)

    var activeSession: SessionState? {
        activeSessionId.flatMap { loadedSessions[$0] }
    }

    var displayedSessionId: String? {
        isSessionDetailObscured ? nil : activeSessionId
    }

    func markSessionRead(_ sessionId: String) {
        guard unreadSessionIds.contains(sessionId) else { return }
        unreadSessionIds.remove(sessionId)
    }

    func recordPromptCompletion(for sessionId: String, didCompleteResponse: Bool) {
        if shouldMarkSessionUnread(
            sessionId: sessionId,
            displayedSessionId: displayedSessionId,
            didCompleteResponse: didCompleteResponse
        ) {
            unreadSessionIds.insert(sessionId)
        }
    }

    var activeComposerDraftKey: ComposerDraftKey {
        ComposerDraftKey(sessionId: activeSessionId)
    }

    var composerText: String {
        get { composerDrafts[activeComposerDraftKey]?.text ?? "" }
        set { updateComposerDraft(for: activeComposerDraftKey) { $0.text = newValue } }
    }

    var composerImages: [ACPImageContent] {
        get { composerDrafts[activeComposerDraftKey]?.images ?? [] }
        set { updateComposerDraft(for: activeComposerDraftKey) { $0.images = newValue } }
    }

    private func updateComposerDraft(
        for key: ComposerDraftKey,
        _ mutate: (inout ComposerDraft) -> Void
    ) {
        let current = composerDrafts[key] ?? ComposerDraft()
        var next = current
        mutate(&next)
        guard next != current else { return }
        if next.isEmpty {
            composerDrafts.removeValue(forKey: key)
        } else {
            composerDrafts[key] = next
        }
    }

    var activeQueuedPrompts: [QueuedPrompt] {
        activeSessionId.flatMap { queuedPromptsBySession[$0] } ?? []
    }

    var activeErrorMessage: String? {
        activeSession?.errorMessage ?? transientErrorMessage
    }

    var activeSessions: [ACPSessionSummary] {
        partitionSessionsByArchive(sessions, archivedIds: archivedSessionIds).active
    }

    var groupedActiveSessions: [SessionProjectGroup] {
        HypergravityKit.groupSessionsByProject(activeSessions, resolvedRoots: resolvedWorkspaceRoots)
    }

    var archivedSessions: [ACPSessionSummary] {
        sortSessionsByNewest(
            partitionSessionsByArchive(sessions, archivedIds: archivedSessionIds).archived
        )
    }

    var mergedActiveSessions: [ACPSessionSummary] {
        HypergravityKit.mergedActiveSessions(
            from: activeSessions,
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            loadedSessions: loadedSessions,
            repositoriesByCwd: repositoriesByCwd
        )
    }

    var hasMergedActiveSessions: Bool {
        guard !pullRequestsByCwd.isEmpty || !pullRequestsByRef.isEmpty else { return false }
        return sessions.contains { session in
            guard !archivedSessionIds.contains(session.sessionId) else { return false }
            return isSessionAllPullRequestsMerged(
                session,
                pullRequestsByCwd: pullRequestsByCwd,
                pullRequestsByRef: pullRequestsByRef,
                loadedSessions: loadedSessions,
                repositoriesByCwd: repositoriesByCwd
            )
        }
    }

    var isLoadingSession: Bool {
        activeSessionId.map { loadingSessionIds.contains($0) } ?? false
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let savedPath = userDefaults.string(forKey: "Hypergravity.selectedWorkspacePath")
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            self.selectedWorkspacePath = normalizeWorkspacePath(savedPath)
        } else {
            self.selectedWorkspacePath = normalizeWorkspacePath(FileManager.default.homeDirectoryForCurrentUser.path)
        }
        self.favoriteWorkspaces = normalizedFavoriteWorkspaces(
            userDefaults.stringArray(forKey: "Hypergravity.favoriteWorkspaces") ?? []
        )
        self.useWorktreeForNewSession = userDefaults.bool(forKey: "Hypergravity.useWorktreeForNewSession")
        self.worktreeFetchRemoteByDirectory = (userDefaults.dictionary(forKey: Self.worktreeFetchRemoteByDirectoryKey) as? [String: Bool]) ?? [:]
        self.showThoughts = (userDefaults.object(forKey: "Hypergravity.showThoughts") as? Bool) ?? true
        self.showFileDiffs = (userDefaults.object(forKey: "Hypergravity.showFileDiffs") as? Bool) ?? true
        if let savedShowSessionRail = userDefaults.object(forKey: "Hypergravity.showSessionRail") as? Bool {
            self.showSessionRail = savedShowSessionRail
        } else {
            self.showSessionRail = true
        }
        self.thoughtTranslationStrategy = userDefaults.string(forKey: "Hypergravity.thoughtTranslationStrategy")
            .flatMap(ThoughtTranslationStrategy.init(rawValue:)) ?? .highFidelity
        self.sendKeyBehavior = userDefaults.string(forKey: "Hypergravity.sendKeyBehavior")
            .flatMap(SendKeyBehavior.init(rawValue:)) ?? .returnKey
        self.preventSleepWhileRunning = userDefaults.bool(forKey: "Hypergravity.preventSleepWhileRunning")
        self.skipPermissionPrompts = userDefaults.bool(forKey: "Hypergravity.skipPermissionPrompts")
        let savedDefaultModel = userDefaults.string(forKey: "Hypergravity.defaultModel")
        self.defaultModel = (savedDefaultModel?.isEmpty == false) ? savedDefaultModel : nil
        let savedDefaultThoughtLevel = userDefaults.string(forKey: "Hypergravity.defaultThoughtLevel")
        self.defaultThoughtLevel = (savedDefaultThoughtLevel?.isEmpty == false) ? savedDefaultThoughtLevel : nil
        self.archivedSessionIds = Set(userDefaults.stringArray(forKey: "Hypergravity.archivedSessionIds") ?? [])

        updateSleepPreventionActivity()

        self.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endSleepPreventionActivity()
                self?.disconnect()
            }
        }

        refreshSelectedWorkspaceGitInfo()
    }

    var filteredSlashCommands: [ACPSlashCommand] {
        guard composerText.hasPrefix("/") else { return [] }
        let commands = activeSession?.availableCommands ?? cachedSlashCommands
        return filterSlashCommands(commands, for: composerText)
    }

    var recentWorkspaces: [String] {
        recentWorkspaceDirectories(
            from: sessions,
            selectedPath: selectedWorkspacePath,
            resolvedRoots: resolvedWorkspaceRoots,
            excluding: Set(favoriteWorkspaces)
        )
    }

    var canCreateWorktreeForSelectedWorkspace: Bool {
        // ワークスペース切り替え直後の非同期 Git 検査中にオプションカードが一瞬縮んで
        // ガタつくのを防ぐため、新しい検査が完了するまでは直前の判定を維持する。
        selectedWorkspaceGitSnapshot?.info.isGitRepository ?? false
    }

    private var referenceConfigOptions: [ACPConfigOption] {
        if let activeOptions = activeSession?.configOptions, !activeOptions.isEmpty {
            return activeOptions
        }
        if !agentDefaultConfigOptions.isEmpty {
            return agentDefaultConfigOptions
        }
        return cachedConfigOptions
    }

    var isConnected: Bool {
        if case .ready = connectionState {
            return true
        }
        return false
    }

    var availableModelConfigOption: ACPConfigOption? {
        configOption(matchingCategory: "model", in: referenceConfigOptions)
    }

    var availableThoughtLevelConfigOption: ACPConfigOption? {
        if let options = configOptionsForModel(
            defaultModel,
            agentDefaultConfigOptions: agentDefaultConfigOptions,
            configOptionsByModel: configOptionsByModel
        ) {
            return configOption(matchingCategory: "thought_level", in: options)
        }
        return configOption(matchingCategory: "thought_level", in: referenceConfigOptions)
    }

    var draftConfigOptions: [ACPConfigOption] {
        resolvedDraftConfigOptions(
            cachedConfigOptions,
            configOptionsByModel: configOptionsByModel,
            defaultModel: defaultModel,
            defaultThoughtLevel: defaultThoughtLevel,
            pendingOverrides: pendingConfigOverrides
        )
    }

    var supportsImagePrompt: Bool {
        if case .ready(_, _, let promptCapabilities, _) = connectionState {
            return promptCapabilities.image
        }
        return false
    }

    var supportsCloseSession: Bool {
        if case .ready(_, _, _, let sessionCapabilities) = connectionState {
            return sessionCapabilities.close
        }
        return false
    }

    var supportsForkSession: Bool {
        if case .ready(_, _, _, let sessionCapabilities) = connectionState {
            return sessionCapabilities.fork
        }
        return false
    }

    var hasRunningTurn: Bool {
        !activePromptTasks.isEmpty
    }

    func workspaceDisplayName(for cwd: String) -> String {
        HypergravityKit.workspaceDisplayName(for: cwd, resolvedRoots: resolvedWorkspaceRoots)
    }

    func repositoryName(for cwd: String) -> String? {
        let name = workspaceDisplayName(for: cwd)
        return name.isEmpty ? nil : name
    }

    func pullRequest(forCwd cwd: String) -> GitHubPullRequest? {
        let normalized = normalizeWorkspacePath(cwd)
        guard !normalized.isEmpty else { return nil }
        return pullRequestsByCwd[normalized]
    }

    func allowedPullRequestRefs(for session: SessionState) -> [GitHubPullRequestRef] {
        let normalized = normalizeWorkspacePath(session.cwd)
        let allowed = normalized.isEmpty ? [] : (repositoriesByCwd[normalized] ?? [])
        return filterPullRequestRefs(cachedPullRequestRefs(for: session), allowedRepositories: allowed)
    }

    func pullRequests(for session: SessionState) -> [GitHubPullRequest] {
        resolvedPullRequests(
            for: session,
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            timelineRefs: allowedPullRequestRefs(for: session)
        )
    }

    var unarchivedActiveSession: SessionState? {
        activeSession.flatMap { archivedSessionIds.contains($0.sessionId) ? nil : $0 }
    }

    var pullRequestQueryTargets: [PullRequestQueryTarget] {
        var targets: [PullRequestQueryTarget] = activeSessions.compactMap { summary in
            let normalized = normalizeWorkspacePath(summary.cwd)
            guard !normalized.isEmpty else { return nil }
            let branch = loadedSessions[summary.sessionId]?.gitBranch
            return PullRequestQueryTarget(cwd: normalized, fallbackBranch: branch)
        }
        if let active = unarchivedActiveSession {
            let normalized = normalizeWorkspacePath(active.cwd)
            if !normalized.isEmpty {
                targets.append(PullRequestQueryTarget(cwd: normalized, fallbackBranch: active.gitBranch))
            }
        }
        return targets
    }

    @ObservationIgnored
    private var cachedPullRequestRefsBySessionId: [String: (timeline: [TimelineItem], refs: [GitHubPullRequestRef])] = [:]

    func cachedPullRequestRefs(for session: SessionState) -> [GitHubPullRequestRef] {
        if let cached = cachedPullRequestRefsBySessionId[session.sessionId] {
            let sameBackingStorage = cached.timeline.count == session.timeline.count
                && cached.timeline.withUnsafeBufferPointer(\.baseAddress) == session.timeline.withUnsafeBufferPointer(\.baseAddress)
            if sameBackingStorage || cached.timeline == session.timeline {
                return cached.refs
            }
        }
        let refs = extractGitHubPullRequestRefs(from: session.timeline)
        cachedPullRequestRefsBySessionId[session.sessionId] = (timeline: session.timeline, refs: refs)
        return refs
    }

    private func pullRequestRefTargets(using reposByCwd: [String: Set<GitHubRepositoryRef>]) -> [GitHubPullRequestRef] {
        var refs: [GitHubPullRequestRef] = []
        var seen = Set<GitHubPullRequestRef>()
        for (sessionId, session) in loadedSessions where !archivedSessionIds.contains(sessionId) {
            let normalized = normalizeWorkspacePath(session.cwd)
            let allowed = normalized.isEmpty ? [] : (reposByCwd[normalized] ?? [])
            for ref in filterPullRequestRefs(cachedPullRequestRefs(for: session), allowedRepositories: allowed)
            where seen.insert(ref).inserted {
                refs.append(ref)
            }
        }
        return refs
    }

    var pullRequestRefTargets: [GitHubPullRequestRef] {
        pullRequestRefTargets(using: repositoriesByCwd)
    }

    private var validPullRequestRefs: Set<GitHubPullRequestRef> {
        var refs = Set<GitHubPullRequestRef>()
        for session in loadedSessions.values {
            refs.formUnion(allowedPullRequestRefs(for: session))
        }
        return refs
    }

    private func prunePullRequestCaches(validSessions: [ACPSessionSummary]) {
        let pruned = prunedPullRequestsByCwd(
            pullRequestsByCwd,
            validSessions: validSessions,
            activeSessionCwd: activeSession?.cwd
        )
        if pullRequestsByCwd != pruned {
            pullRequestsByCwd = pruned
        }
        let prunedRepos = prunedRepositoriesByCwd(
            repositoriesByCwd,
            validSessions: validSessions,
            activeSessionCwd: activeSession?.cwd
        )
        if repositoriesByCwd != prunedRepos {
            repositoriesByCwd = prunedRepos
        }
        let prunedByRef = prunedPullRequestsByRef(
            pullRequestsByRef,
            validRefs: validPullRequestRefs
        )
        if pullRequestsByRef != prunedByRef {
            pullRequestsByRef = prunedByRef
        }
    }

    private func latestPullRequest(matching target: GitHubPullRequest, cwd: String) -> GitHubPullRequest {
        if let ref = target.ref, let byRef = pullRequestsByRef[ref] {
            return byRef
        }
        if let byCwd = pullRequestsByCwd[cwd], byCwd.url == target.url {
            return byCwd
        }
        return target
    }

    func refreshPullRequests() async {
        pullRequestRefreshGeneration &+= 1
        let generation = pullRequestRefreshGeneration

        let targets = pullRequestQueryTargets
        guard !targets.isEmpty else {
            prunePullRequestCaches(validSessions: sessions)
            return
        }

        let hasGitHubCLI = findGitHubCLIPath() != nil
        let inspection = await inspectPullRequestWorkspaces(
            for: targets,
            inspectBranches: hasGitHubCLI
        )
        guard generation == pullRequestRefreshGeneration, !Task.isCancelled else { return }

        let mergedRepos = mergeRepositoriesByCwd(
            existing: repositoriesByCwd,
            fetched: inspection.repositoriesByCwd,
            validSessions: sessions,
            activeSessionCwd: activeSession?.cwd
        )
        let refTargets = pullRequestRefTargets(using: mergedRepos)

        async let fetchedByCwdTask = fetchGitHubPullRequests(
            for: inspection.targets,
            missingCwds: inspection.missingCwds
        )
        async let fetchedByRefTask = fetchGitHubPullRequests(for: refTargets)
        let (fetchedByCwd, fetchedByRef) = await (fetchedByCwdTask, fetchedByRefTask)
        guard generation == pullRequestRefreshGeneration, !Task.isCancelled else { return }

        if repositoriesByCwd != mergedRepos {
            repositoriesByCwd = mergedRepos
        }
        let merged = mergePullRequestsByCwd(
            existing: pullRequestsByCwd,
            fetchedByCwd: fetchedByCwd,
            validSessions: sessions,
            activeSessionCwd: activeSession?.cwd
        )
        if pullRequestsByCwd != merged {
            pullRequestsByCwd = merged
        }
        let mergedByRef = mergePullRequestsByRef(
            existing: pullRequestsByRef,
            fetchedByRef: fetchedByRef,
            validRefs: validPullRequestRefs
        )
        if pullRequestsByRef != mergedByRef {
            pullRequestsByRef = mergedByRef
        }
        triggerPullRequestAutoFixesIfNeeded()
    }

    func refreshPullRequest(
        forCwd cwd: String,
        fallbackBranch: String? = nil,
        timeline: [TimelineItem] = []
    ) async {
        let normalized = normalizeWorkspacePath(cwd)
        guard !normalized.isEmpty else { return }
        let refs = extractGitHubPullRequestRefs(from: timeline)

        async let remoteInfoTask = inspectGitHubRemoteInfo(at: normalized)
        async let inspectionTask = inspectGitWorkspace(at: normalized)
        let (remoteInfo, inspection) = await (remoteInfoTask, inspectionTask)
        guard !Task.isCancelled else { return }

        let allowedRefs = filterPullRequestRefs(refs, allowedRepositories: remoteInfo.repositories)
        let resolvedBranch = inspection.currentBranch ?? fallbackBranch

        async let cwdResultTask = fetchGitHubPullRequest(
            at: normalized,
            fallbackBranch: fallbackBranch,
            resolvedBranch: resolvedBranch,
            primaryRemote: remoteInfo.primaryRemote
        )
        async let fetchedByRefTask = fetchGitHubPullRequests(for: allowedRefs)
        let (cwdResult, fetchedByRef) = await (cwdResultTask, fetchedByRefTask)
        guard !Task.isCancelled else { return }

        if repositoriesByCwd[normalized] != remoteInfo.repositories {
            repositoriesByCwd[normalized] = remoteInfo.repositories
        }
        switch cwdResult {
        case .found(let pr):
            if pullRequestsByCwd[normalized] != pr {
                pullRequestsByCwd[normalized] = pr
            }
        case .notFound:
            if pullRequestsByCwd[normalized] != nil {
                pullRequestsByCwd.removeValue(forKey: normalized)
            }
        case .failed:
            break
        }
        if !fetchedByRef.isEmpty {
            let validRefs = validPullRequestRefs.union(allowedRefs)
            let mergedByRef = mergePullRequestsByRef(
                existing: pullRequestsByRef,
                fetchedByRef: fetchedByRef,
                validRefs: validRefs
            )
            if pullRequestsByRef != mergedByRef {
                pullRequestsByRef = mergedByRef
            }
        }
        triggerPullRequestAutoFixesIfNeeded()
    }

    func refreshQuotaUsage() async {
        quotaRefreshGeneration &+= 1
        let generation = quotaRefreshGeneration
        guard let agyPath = try? resolveDefaultAgyExecutablePath() else { return }
        let fetched = await fetchAgyQuotaUsage(executablePath: agyPath)
        guard generation == quotaRefreshGeneration, !Task.isCancelled, let fetched else { return }
        if quotaUsage != fetched {
            quotaUsage = fetched
        }
    }

    func connect() async {
        // 再接続後も開いていたセッションを開き直す
        let previousSessionId = activeSessionId
        disconnect()
        connectionState = .connecting

        guard let agyPath = try? resolveDefaultAgyExecutablePath() else {
            connectionState = .failed(ACPClientError.executableNotFound.localizedDescription)
            return
        }

        let newClient = ACPProcessClient(
            executablePath: agyPath,
            arguments: agyACPArguments(skipPermissions: skipPermissionPrompts)
        )
        self.client = newClient

        do {
            try await newClient.start()
            startEventLoop(for: newClient)
            let initResult = try await newClient.initialize()
            connectionState = .ready(
                serverName: initResult.serverName,
                serverVersion: initResult.serverVersion,
                promptCapabilities: initResult.promptCapabilities,
                sessionCapabilities: initResult.sessionCapabilities
            )
            startNetworkPathMonitoring()
            Task { await refreshQuotaUsage() }
            await refreshSessions()
            if case .failed = connectionState {
                return
            }
            if activeSession == nil,
               let previousSessionId,
               let target = sessions.first(where: { $0.sessionId == previousSessionId }) {
                await selectSession(target)
            }
            if !pendingURLActions.isEmpty {
                let queued = pendingURLActions
                pendingURLActions.removeAll()
                for action in queued {
                    await performURLAction(action)
                }
            }
        } catch {
            connectionState = .failed(error.localizedDescription)
        }
    }

    private func updateSleepPreventionActivity() {
        if preventSleepWhileRunning {
            guard sleepPreventionActivity == nil else { return }
            sleepPreventionActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled,
                reason: Self.sleepPreventionReason
            )
        } else {
            endSleepPreventionActivity()
        }
    }

    private func endSleepPreventionActivity() {
        guard let activity = sleepPreventionActivity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        sleepPreventionActivity = nil
    }

    func disconnect() {
        for task in activePromptTasks.values {
            task.cancel()
        }
        activePromptTasks.removeAll()
        activePromptTokens.removeAll()
        inFlightPromptTokens.removeAll()
        stopNetworkPathMonitoring()
        lastLiveUpdateSequence.removeAll()
        queuedPromptsBySession.removeAll()
        eventLoopTask?.cancel()
        eventLoopTask = nil
        eventFlushTask?.cancel()
        eventFlushTask = nil
        pendingEventBuffer.withLock { $0.removeAll() }
        modelConfigOptionsTask?.cancel()
        modelConfigOptionsTask = nil
        sessionsRefreshTask?.cancel()
        sessionsRefreshTask = nil
        loadedSessions.removeAll()
        cachedPullRequestRefsBySessionId.removeAll()
        clearAllLoadingSessions()
        activeSessionId = nil
        if !unreadSessionIds.isEmpty {
            unreadSessionIds.removeAll()
        }
        transientErrorMessage = nil
        isCreatingSession = false
        minConfigEventSequence.removeAll()
        deletedSessionIds.removeAll()
        pendingSessionListIds.removeAll()
        sessionsRefreshGeneration &+= 1
        pullRequestRefreshGeneration &+= 1
        quotaRefreshGeneration &+= 1
        for task in autoFixTasks.values {
            task.cancel()
        }
        autoFixTasks.removeAll()
        pullRequestAutoFixRecordsByURL.removeAll()
        pullRequestsByCwd.removeAll()
        pullRequestsByRef.removeAll()
        repositoriesByCwd.removeAll()
        quotaUsage = nil
        agentDefaultConfigOptions.removeAll()
        configOptionsByModel.removeAll()
        if let existing = client {
            Task { await existing.stop() }
        }
        client = nil
    }

    func refreshSessions() async {
        guard let client else { return }
        sessionsRefreshGeneration &+= 1
        let generation = sessionsRefreshGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let listed = try await client.listSessions()
                guard generation == self.sessionsRefreshGeneration, !Task.isCancelled else { return }
                let reconciled = reconcileSessionSummaries(
                    listed: listed,
                    pendingIds: self.pendingSessionListIds,
                    loadedSessions: self.loadedSessions,
                    deletedIds: self.deletedSessionIds
                )
                self.sessions = reconciled.sessions
                self.pendingSessionListIds = reconciled.remainingPendingIds
                self.archivedSessionIds = prunedArchivedSessionIds(self.archivedSessionIds, validSessions: reconciled.sessions)
                let prunedUnread = prunedUnreadSessionIds(
                    self.unreadSessionIds,
                    validSessions: reconciled.sessions,
                    archivedIds: self.archivedSessionIds
                )
                if self.unreadSessionIds != prunedUnread {
                    self.unreadSessionIds = prunedUnread
                }
                self.prunePullRequestCaches(validSessions: reconciled.sessions)
                await self.resolveSessionWorkspaceRoots(for: self.sessions)
            } catch where isAuthenticationRequiredError(error) {
                guard generation == self.sessionsRefreshGeneration else { return }
                self.connectionState = .failed(error.localizedDescription)
            } catch {
                // Keep existing sessions if refresh transiently fails
            }
        }
        sessionsRefreshTask = task
        var awaitedTask = task
        await awaitedTask.value
        while let latest = sessionsRefreshTask, latest != awaitedTask {
            awaitedTask = latest
            await awaitedTask.value
        }
        if sessionsRefreshTask == awaitedTask {
            sessionsRefreshTask = nil
        }
    }

    func startNewSessionDraft(inheritActiveSessionWorkspace: Bool = true) {
        let activeSessionCwd: String? = if inheritActiveSessionWorkspace {
            activeSession?.cwd ?? activeSessionId.flatMap { id in
                sessions.first(where: { $0.sessionId == id })?.cwd
            }
        } else {
            nil
        }
        let hasActiveSessionWorkspace = activeSessionCwd.map { !normalizeWorkspacePath($0).isEmpty } ?? false

        activeSessionId = nil
        transientErrorMessage = nil
        pendingConfigOverrides = [:]

        let hasSavedWorkspacePath = userDefaults.string(forKey: "Hypergravity.selectedWorkspacePath") != nil
        let fallbackLatestCwd: String? = if !hasActiveSessionWorkspace && !hasSavedWorkspacePath {
            sessions.first(where: { !archivedSessionIds.contains($0.sessionId) })?.cwd ?? sessions.first?.cwd
        } else {
            nil
        }

        if let workspacePath = preferredNewSessionWorkspacePath(
            activeSessionCwd: activeSessionCwd,
            fallbackLatestCwd: fallbackLatestCwd,
            hasSavedWorkspacePath: hasSavedWorkspacePath,
            resolvedRoots: resolvedWorkspaceRoots
        ) {
            applySelectedWorkspacePath(workspacePath, persist: hasActiveSessionWorkspace)
        }

        refreshSelectedWorkspaceGitInfo()
        Task { await refreshSessions() }
    }

    func selectWorkspaceDirectory(_ path: String) {
        let normalized = normalizeWorkspacePath(path)
        guard !normalized.isEmpty else { return }
        transientErrorMessage = nil
        applySelectedWorkspacePath(normalized, persist: true)
        refreshSelectedWorkspaceGitInfo()
    }

    private func applySelectedWorkspacePath(_ normalized: String, persist: Bool) {
        let didChangeWorkspace = normalized != selectedWorkspacePath
        selectedWorkspacePath = normalized
        if didChangeWorkspace {
            selectedWorktreeBaseRef = nil
            remotePrefetchTask?.cancel()
        }
        if persist, didChangeWorkspace || userDefaults.string(forKey: "Hypergravity.selectedWorkspacePath") != normalized {
            userDefaults.set(normalized, forKey: "Hypergravity.selectedWorkspacePath")
        }
    }

    func addFavoriteWorkspace(_ path: String) {
        favoriteWorkspaces = HypergravityKit.addFavoriteWorkspace(path, to: favoriteWorkspaces)
    }

    func removeFavoriteWorkspace(_ path: String) {
        favoriteWorkspaces = HypergravityKit.removeFavoriteWorkspace(path, from: favoriteWorkspaces)
    }

    func toggleFavoriteWorkspace(_ path: String) {
        favoriteWorkspaces = HypergravityKit.toggleFavoriteWorkspace(path, in: favoriteWorkspaces)
    }

    func handleIncomingURL(_ url: URL) {
        guard let action = parseHypergravityURL(url) else { return }
        if client != nil, case .ready = connectionState {
            Task { [weak self] in
                await self?.performURLAction(action)
            }
        } else {
            pendingURLActions.append(action)
        }
    }

    func performURLAction(_ action: HypergravityURLAction) async {
        switch action {
        case .newSession(let request):
            await launchSession(from: request)
        case .archiveSession(let request):
            await archiveSession(from: request)
        }
    }

    func archiveSession(from request: ArchiveSessionRequest) async {
        guard let targetId = request.sessionId ?? activeSessionId else { return }
        await archiveSession(sessionId: targetId)
    }

    @discardableResult
    func launchSession(from request: NewSessionLaunchRequest) async -> String? {
        guard let sessionId = await createNewSession(
            cwd: request.workspace,
            useWorktree: request.useWorktree,
            baseBranch: request.baseBranch,
            activate: request.focus
        ) else {
            return nil
        }
        if let prompt = request.prompt, !prompt.isEmpty {
            enqueueOrDispatchPrompt(sessionId: sessionId, text: prompt)
        }
        return sessionId
    }

    @discardableResult
    func createNewSession(
        cwd: String? = nil,
        useWorktree useWorktreeOverride: Bool? = nil,
        baseBranch baseBranchOverride: String? = nil,
        activate: Bool = true
    ) async -> String? {
        guard let client else { return nil }
        let baseCwd = cwd ?? selectedWorkspacePath
        let initialDesiredConfigOptions = activate ? draftConfigOptions : []
        let pendingOverridesSnapshot = activate ? pendingConfigOverrides : [:]
        let selectedWorktreeBaseRefSnapshot = selectedWorktreeBaseRef
        let fetchRemoteForWorktreeSnapshot = fetchRemoteForWorktree
        transientErrorMessage = nil
        if activate {
            isCreatingSession = true
        }
        defer {
            if activate {
                isCreatingSession = false
            }
        }

        do {
            let targetCwd: String
            let gitBranch: String?
            let isWorktree: Bool

            let normalizedBaseCwd = normalizeWorkspacePath(baseCwd)
            if cwd == nil && normalizedBaseCwd == selectedWorkspacePath && selectedWorkspaceGitSnapshot?.path != normalizedBaseCwd {
                await workspaceInspectionTask?.value
            }
            let cachedSnapshot = (cwd == nil && selectedWorkspaceGitSnapshot?.path == normalizedBaseCwd)
                ? selectedWorkspaceGitSnapshot
                : nil
            let baseInspection: GitWorkspaceInspection
            if let cachedSnapshot {
                baseInspection = cachedSnapshot.info
            } else {
                baseInspection = await inspectGitWorkspace(at: baseCwd)
            }

            let shouldCreateWorktree: Bool
            if let useWorktreeOverride {
                shouldCreateWorktree = useWorktreeOverride && baseInspection.isGitRepository
            } else {
                shouldCreateWorktree = cwd == nil && useWorktreeForNewSession && baseInspection.isGitRepository
            }

            if shouldCreateWorktree {
                let effectiveBaseRef: String?
                if let baseBranchOverride {
                    effectiveBaseRef = baseBranchOverride
                } else if cwd == nil {
                    effectiveBaseRef = selectedWorktreeBaseRefSnapshot
                        ?? cachedSnapshot?.branches.defaultBranch?.refName
                } else {
                    effectiveBaseRef = nil
                }
                let worktree = try await createGitWorktree(
                    for: baseCwd,
                    baseRef: effectiveBaseRef,
                    fetchRemote: fetchRemoteForWorktreeSnapshot,
                    inspection: baseInspection,
                    remotePrefetcher: remotePrefetcher
                )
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
            if agentDefaultConfigOptions.isEmpty && !created.configOptions.isEmpty {
                agentDefaultConfigOptions = created.configOptions
            }
            recordConfigOptions(created.configOptions)
            let desiredConfigOptions = initialDesiredConfigOptions.isEmpty
                ? resolvedDraftConfigOptions(
                    created.configOptions,
                    configOptionsByModel: configOptionsByModel,
                    defaultModel: defaultModel,
                    defaultThoughtLevel: defaultThoughtLevel,
                    pendingOverrides: pendingOverridesSnapshot
                )
                : initialDesiredConfigOptions
            let configOptions = await applyConfigOptions(
                configValues(of: desiredConfigOptions),
                to: created.configOptions,
                sessionId: created.sessionId,
                client: client
            )
            saveSessionConfigValues(configOptions, for: created.sessionId)

            if activate {
                pendingConfigOverrides = [:]
            }
            if !configOptions.isEmpty {
                cachedConfigOptions = configOptions
                recordConfigOptions(configOptions)
            }
            minConfigEventSequence[created.sessionId] = await client.currentEventSequence()

            loadedSessions[created.sessionId] = SessionState(
                sessionId: created.sessionId,
                cwd: targetCwd,
                title: String(localized: "New Conversation"),
                configOptions: configOptions,
                availableCommands: cachedSlashCommands,
                gitBranch: gitBranch,
                isWorktree: isWorktree
            )
            if activate {
                activeSessionId = created.sessionId
            }
            pendingSessionListIds.insert(created.sessionId, at: 0)
            sessions = reconcileSessionSummaries(
                listed: sessions,
                pendingIds: pendingSessionListIds,
                loadedSessions: loadedSessions,
                deletedIds: deletedSessionIds
            ).sessions
            Task { await refreshSessions() }
            return created.sessionId
        } catch {
            transientErrorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func forkSession(_ summary: ACPSessionSummary) async -> String? {
        guard supportsForkSession, let client, !isCreatingSession else { return nil }
        transientErrorMessage = nil
        isCreatingSession = true
        defer { isCreatingSession = false }

        let targetCwd = summary.cwd.isEmpty ? selectedWorkspacePath : summary.cwd
        let sourceConfigOptions = loadedSessions[summary.sessionId]?.configOptions ?? []
        let inheritedOverrides = sourceConfigOptions.isEmpty
            ? savedSessionConfigValues(for: summary.sessionId)
            : configValues(of: sourceConfigOptions)
        do {
            let forked = try await client.forkSession(sessionId: summary.sessionId, cwd: targetCwd)
            saveSessionConfigValues(inheritedOverrides, for: forked.sessionId)

            let forkedSummary = ACPSessionSummary(
                sessionId: forked.sessionId,
                cwd: targetCwd,
                title: summary.title,
                updatedAt: Date.now.ISO8601Format(),
                additionalDirectories: summary.additionalDirectories
            )
            activeSessionId = forked.sessionId
            pendingSessionListIds.insert(forked.sessionId, at: 0)
            _ = await ensureSessionLoaded(forkedSummary)
            sessions = reconcileSessionSummaries(
                listed: sessions,
                pendingIds: pendingSessionListIds,
                loadedSessions: loadedSessions,
                deletedIds: deletedSessionIds
            ).sessions
            Task { await refreshSessions() }
            return forked.sessionId
        } catch {
            transientErrorMessage = error.localizedDescription
            return nil
        }
    }

    /// 同期的に選択中セッションを切り替えたうえで、必要であればバックグラウンドで `session/load` を開始する。
    func beginSelectingSession(_ summary: ACPSessionSummary) {
        transientErrorMessage = nil
        guard client != nil else { return }
        activeSessionId = summary.sessionId
        Task { _ = await ensureSessionLoaded(summary) }
    }

    func selectSession(_ summary: ACPSessionSummary) async {
        transientErrorMessage = nil
        guard client != nil else { return }
        activeSessionId = summary.sessionId
        _ = await ensureSessionLoaded(summary)
    }

    func selectSession(id sessionId: String) async {
        transientErrorMessage = nil
        guard client != nil else { return }
        var summary = sessions.first(where: { $0.sessionId == sessionId })
        if summary == nil {
            await refreshSessions()
            summary = sessions.first(where: { $0.sessionId == sessionId })
        }
        guard let summary else {
            transientErrorMessage = String(localized: "Session not found: \(sessionId)")
            return
        }
        await selectSession(summary)
    }

    /// アクティブセッションを切り替えずに、必要であれば `session/load` を実行してセッションを読み込む。
    private func ensureSessionLoaded(_ summary: ACPSessionSummary) async -> String? {
        guard let client else { return nil }

        guard shouldLoadSession(
            sessionId: summary.sessionId,
            loadedSessions: loadedSessions,
            loadingSessionIds: loadingSessionIds
        ) else {
            return loadedSessions[summary.sessionId] != nil ? summary.sessionId : nil
        }

        let targetCwd = summary.cwd.isEmpty ? selectedWorkspacePath : summary.cwd
        beginSessionLoadState(for: summary, targetCwd: targetCwd)
        defer { clearLoadingSession(summary.sessionId) }

        async let gitInspectionTask = inspectGitWorkspace(at: targetCwd)

        do {
            let (resolvedSessionId, configOptions) = try await loadAndConfigureSession(
                sessionId: summary.sessionId,
                cwd: targetCwd,
                client: client
            )
            let gitInfo = await gitInspectionTask
            flushPendingEvents()
            commitLoadedSession(
                summarySessionId: summary.sessionId,
                resolvedSessionId: resolvedSessionId,
                configOptions: configOptions,
                gitInfo: gitInfo
            )
            return resolvedSessionId
        } catch {
            setSessionError(error.localizedDescription, for: summary.sessionId)
            return nil
        }
    }

    private func loadAndConfigureSession(
        sessionId: String,
        cwd: String,
        client: ACPProcessClient
    ) async throws -> (resolvedSessionId: String, configOptions: [ACPConfigOption]) {
        let loaded = try await client.loadSession(sessionId: sessionId, cwd: cwd)
        recordConfigOptions(loaded.configOptions)
        // Workaround: agy が session/load で設定値を復元しないため、保存済みの値を送り直す
        // https://github.com/google-antigravity/antigravity-cli/issues/1460
        let configOptions = await applyConfigOptions(
            savedSessionConfigValues(for: sessionId),
            to: loaded.configOptions,
            sessionId: loaded.sessionId,
            client: client
        )
        minConfigEventSequence[loaded.sessionId] = await client.currentEventSequence()
        if !configOptions.isEmpty {
            cachedConfigOptions = configOptions
            recordConfigOptions(configOptions)
        }
        return (loaded.sessionId, configOptions)
    }

    func beginSessionLoadState(for summary: ACPSessionSummary, targetCwd: String) {
        loadingSessionIds.insert(summary.sessionId)
        let initialState = SessionState(
            sessionId: summary.sessionId,
            cwd: targetCwd,
            additionalDirectories: summary.additionalDirectories,
            title: summary.displayTitle,
            updatedAt: summary.updatedAt,
            availableCommands: cachedSlashCommands
        )
        loadedSessions[summary.sessionId] = initialState
        loadingSessionStates[summary.sessionId] = initialState
    }

    func commitLoadedSession(
        summarySessionId: String,
        resolvedSessionId: String,
        configOptions: [ACPConfigOption] = [],
        gitInfo: GitWorkspaceInspection = .notGit
    ) {
        defer { clearLoadingSession(summarySessionId) }
        guard let current = loadingSessionStates.removeValue(forKey: summarySessionId) ?? loadedSessions[summarySessionId] else {
            return
        }
        let updated = current.updating(
            configOptions: configOptions.isEmpty ? current.configOptions : configOptions,
            errorMessage: .some(nil),
            gitBranch: .some(gitInfo.currentBranch),
            isWorktree: gitInfo.isLinkedWorktree
        )
        if resolvedSessionId != summarySessionId {
            loadedSessions.removeValue(forKey: summarySessionId)
            cachedPullRequestRefsBySessionId.removeValue(forKey: summarySessionId)
            loadedSessions[resolvedSessionId] = updated.updating(sessionId: resolvedSessionId)
            if activeSessionId == summarySessionId {
                activeSessionId = resolvedSessionId
            }
            if unreadSessionIds.remove(summarySessionId) != nil,
               displayedSessionId != resolvedSessionId {
                unreadSessionIds.insert(resolvedSessionId)
            }
            if let migratedDraft = composerDrafts.removeValue(forKey: .session(summarySessionId)),
               composerDrafts[.session(resolvedSessionId)] == nil {
                composerDrafts[.session(resolvedSessionId)] = migratedDraft
            }
        } else {
            loadedSessions[summarySessionId] = updated
        }

        if let committed = loadedSessions[resolvedSessionId],
           sessionNeedsAskQuestionTranscriptAnswers(committed) {
            hydrateAskQuestionAnswersFromTranscript(for: resolvedSessionId)
        }
    }

    private func hydrateAskQuestionAnswersFromTranscript(for sessionId: String) {
        Task { [weak self] in
            let records = await Task.detached(priority: .utility) {
                loadAskQuestionTranscriptRecords(sessionId: sessionId)
            }.value
            guard let self, !records.isEmpty else { return }
            if let current = self.loadedSessions[sessionId] {
                let hydrated = applyingAskQuestionTranscriptRecords(records, to: current)
                if hydrated != current {
                    self.loadedSessions[sessionId] = hydrated
                }
            }
        }
    }

    private func clearLoadingSession(_ sessionId: String) {
        if loadingSessionIds.contains(sessionId) {
            loadingSessionIds.remove(sessionId)
        }
        loadingSessionStates.removeValue(forKey: sessionId)
    }

    private func clearAllLoadingSessions() {
        if !loadingSessionIds.isEmpty {
            loadingSessionIds.removeAll()
        }
        loadingSessionStates.removeAll()
    }

    private func triggerPullRequestAutoFixesIfNeeded() {
        guard client != nil else { return }

        let resolution = resolvePullRequestAutoFixTargets(
            pullRequestsByCwd: pullRequestsByCwd,
            pullRequestsByRef: pullRequestsByRef,
            repositoriesByCwd: repositoriesByCwd,
            sessions: sessions,
            archivedSessionIds: archivedSessionIds,
            activeSessionId: activeSessionId,
            loadedSessions: loadedSessions,
            loadingSessionIds: loadingSessionIds,
            inFlightAutoFixSessionIds: Set(autoFixTasks.keys),
            recordsByPullRequestURL: pullRequestAutoFixRecordsByURL
        )
        for (url, baseline) in resolution.baselineUpdatesByURL {
            pullRequestAutoFixRecordsByURL[url] = baseline
        }
        guard !resolution.triggers.isEmpty else { return }

        for trigger in resolution.triggers {
            let task = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.autoFixTasks.removeValue(forKey: trigger.sessionId)
                }

                let resolvedSessionId: String
                if self.loadedSessions[trigger.sessionId] != nil {
                    resolvedSessionId = trigger.sessionId
                } else if let summary = self.sessions.first(where: { $0.sessionId == trigger.sessionId }) {
                    guard let loadedId = await self.ensureSessionLoaded(summary) else {
                        return
                    }
                    resolvedSessionId = loadedId
                } else {
                    return
                }

                guard !Task.isCancelled,
                      self.client != nil,
                      !self.archivedSessionIds.contains(resolvedSessionId),
                      !self.deletedSessionIds.contains(resolvedSessionId),
                      let session = self.loadedSessions[resolvedSessionId],
                      session.errorMessage == nil else {
                    return
                }

                let pullRequest = self.latestPullRequest(matching: trigger.pullRequest, cwd: trigger.cwd)
                let currentRecord = self.pullRequestAutoFixRecordsByURL[pullRequest.url] ?? PullRequestAutoFixRecord()
                guard let confirmedTrigger = evaluatePullRequestAutoFix(
                    sessionId: resolvedSessionId,
                    cwd: trigger.cwd,
                    pullRequest: pullRequest,
                    record: currentRecord
                ) else {
                    let updatedBaseline = recordingPullRequestBaseline(currentRecord, pullRequest: pullRequest)
                    if updatedBaseline != currentRecord {
                        self.pullRequestAutoFixRecordsByURL[pullRequest.url] = updatedBaseline
                    }
                    return
                }

                self.pullRequestAutoFixRecordsByURL[pullRequest.url] = recordingPullRequestAutoFix(
                    currentRecord,
                    trigger: confirmedTrigger
                )
                let promptText = buildPullRequestAutoFixPrompt(for: confirmedTrigger)
                if session.hasPendingInteraction {
                    // 権限確認・質問の応答待ち中は agy がステア送信を -32603 で拒否するためキューへ積む
                    self.enqueueOrDispatchPrompt(
                        sessionId: resolvedSessionId,
                        text: promptText
                    )
                } else {
                    self.dispatchPrompt(
                        sessionId: resolvedSessionId,
                        text: promptText,
                        images: []
                    )
                }
            }
            autoFixTasks[trigger.sessionId] = task
        }
    }

    func archiveSession(_ summary: ACPSessionSummary) async {
        await archiveSession(sessionId: summary.sessionId)
    }

    func archiveSession(sessionId: String) async {
        archivedSessionIds.insert(sessionId)
        markSessionRead(sessionId)
        if supportsCloseSession, let client {
            try? await client.closeSession(sessionId: sessionId)
        }
        activePromptTasks.removeValue(forKey: sessionId)?.cancel()
        activePromptTokens.removeValue(forKey: sessionId)
        networkRecoveryTasks.removeValue(forKey: sessionId)?.cancel()
        autoFixTasks.removeValue(forKey: sessionId)?.cancel()
        queuedPromptsBySession.removeValue(forKey: sessionId)
        composerDrafts.removeValue(forKey: .session(sessionId))
        loadedSessions.removeValue(forKey: sessionId)
        cachedPullRequestRefsBySessionId.removeValue(forKey: sessionId)
        clearLoadingSession(sessionId)
        if activeSessionId == sessionId {
            startNewSessionDraft(inheritActiveSessionWorkspace: false)
        }
    }

    func unarchiveSession(_ summary: ACPSessionSummary) {
        archivedSessionIds.remove(summary.sessionId)
    }

    func deleteSession(_ summary: ACPSessionSummary) async {
        guard let client else { return }
        do {
            if supportsCloseSession {
                try? await client.closeSession(sessionId: summary.sessionId)
            }
            try await client.deleteConversation(sessionId: summary.sessionId)
            removeLocalSessionState(for: summary.sessionId)
            if !summary.cwd.isEmpty {
                Task { await removeGitWorktreeIfClean(at: summary.cwd) }
            }
        } catch {
            setSessionError(error.localizedDescription, for: summary.sessionId)
        }
    }

    /// `agy conversations clean / compact` 実行後に、削除された会話をローカル状態から取り除きサイドバー一覧を再同期する。
    func syncAfterConversationStorageChange(deletedIds: Set<String>) async {
        if !deletedIds.isEmpty {
            if supportsCloseSession, let client {
                let idsToClose = deletedIds.filter { loadedSessions[$0] != nil || activeSessionId == $0 }
                await withTaskGroup(of: Void.self) { group in
                    for sessionId in idsToClose {
                        group.addTask {
                            try? await client.closeSession(sessionId: sessionId)
                        }
                    }
                }
            }
            removeLocalSessionStates(for: deletedIds)
        }
        if client != nil {
            await refreshSessions()
        }
    }

    private func removeLocalSessionState(for sessionId: String) {
        removeLocalSessionStates(for: [sessionId])
    }

    private func removeLocalSessionStates(for sessionIds: Set<String>) {
        for sessionId in sessionIds {
            deletedSessionIds.insert(sessionId)
            archivedSessionIds.remove(sessionId)
            markSessionRead(sessionId)
            activePromptTasks.removeValue(forKey: sessionId)?.cancel()
            activePromptTokens.removeValue(forKey: sessionId)
            networkRecoveryTasks.removeValue(forKey: sessionId)?.cancel()
            lastLiveUpdateSequence.removeValue(forKey: sessionId)
            autoFixTasks.removeValue(forKey: sessionId)?.cancel()
            queuedPromptsBySession.removeValue(forKey: sessionId)
            composerDrafts.removeValue(forKey: .session(sessionId))
            loadedSessions.removeValue(forKey: sessionId)
            cachedPullRequestRefsBySessionId.removeValue(forKey: sessionId)
            clearLoadingSession(sessionId)
            minConfigEventSequence.removeValue(forKey: sessionId)
            removeSessionConfigValues(for: sessionId)
        }
        pendingSessionListIds.removeAll { sessionIds.contains($0) }
        sessions.removeAll { sessionIds.contains($0.sessionId) }
        if let activeSessionId, sessionIds.contains(activeSessionId) {
            startNewSessionDraft(inheritActiveSessionWorkspace: false)
        }
    }

    func sendCurrentPrompt() {
        let initialSessionId = activeSessionId
        let draftKey = ComposerDraftKey(sessionId: initialSessionId)
        let draft = composerDrafts[draftKey] ?? ComposerDraft()
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagesToSend = supportsImagePrompt ? draft.images : []
        guard (!trimmed.isEmpty || !imagesToSend.isEmpty), client != nil else { return }
        transientErrorMessage = nil
        composerDrafts.removeValue(forKey: draftKey)

        if let sessionId = initialSessionId, loadedSessions[sessionId]?.isRunning == true {
            enqueueOrDispatchPrompt(sessionId: sessionId, text: trimmed, images: imagesToSend)
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let sessionId: String?
            if let initialSessionId {
                sessionId = initialSessionId
            } else {
                sessionId = await self.createNewSession()
            }

            guard let sessionId,
                  self.loadedSessions[sessionId] != nil else {
                self.updateComposerDraft(for: draftKey) { draft in
                    if draft.text.isEmpty {
                        draft.text = trimmed
                    }
                    if draft.images.isEmpty {
                        draft.images = imagesToSend
                    }
                }
                return
            }

            self.enqueueOrDispatchPrompt(sessionId: sessionId, text: trimmed, images: imagesToSend)
        }
        _ = task
    }

    func sendPrompt(_ text: String, to sessionId: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              client != nil,
              loadedSessions[sessionId] != nil else { return }
        transientErrorMessage = nil
        enqueueOrDispatchPrompt(sessionId: sessionId, text: trimmed)
    }

    func enqueueOrDispatchPrompt(
        sessionId: String,
        text: String,
        images: [ACPImageContent] = []
    ) {
        guard let session = loadedSessions[sessionId] else { return }
        if session.isActivelyRunning || session.hasPendingInteraction {
            queuedPromptsBySession[sessionId, default: []].append(
                QueuedPrompt(text: text, images: images)
            )
            return
        }
        dispatchPrompt(sessionId: sessionId, text: text, images: images)
    }

    func removeQueuedPrompt(id: UUID) {
        guard let sessionId = activeSessionId else { return }
        _ = takeQueuedPrompt(id: id, from: sessionId)
    }

    func recallQueuedPrompt(id: UUID) {
        guard let sessionId = activeSessionId,
              let item = takeQueuedPrompt(id: id, from: sessionId) else { return }
        updateComposerDraft(for: .session(sessionId)) { draft in
            let merged = mergeRecalledQueuedPrompt(
                item,
                intoText: draft.text,
                images: draft.images
            )
            draft.text = merged.text
            draft.images = merged.images
        }
    }

    func steerNextQueuedPrompt() {
        guard let first = activeQueuedPrompts.first else { return }
        steerQueuedPrompt(id: first.id)
    }

    func steerQueuedPrompt(id: UUID) {
        guard client != nil,
              let sessionId = activeSessionId,
              loadedSessions[sessionId]?.hasPendingInteraction != true,
              let item = takeQueuedPrompt(id: id, from: sessionId) else { return }
        dispatchPrompt(sessionId: sessionId, text: item.text, images: item.images)
    }

    private func takeQueuedPrompt(id: UUID, from sessionId: String) -> QueuedPrompt? {
        guard var queue = queuedPromptsBySession[sessionId],
              let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        return removeQueuedPrompt(at: index, in: &queue, for: sessionId)
    }

    private func dequeueNextPrompt(for sessionId: String) -> QueuedPrompt? {
        guard var queue = queuedPromptsBySession[sessionId], !queue.isEmpty else { return nil }
        return removeQueuedPrompt(at: 0, in: &queue, for: sessionId)
    }

    private func removeQueuedPrompt(
        at index: Int,
        in queue: inout [QueuedPrompt],
        for sessionId: String
    ) -> QueuedPrompt {
        let item = queue.remove(at: index)
        if queue.isEmpty {
            queuedPromptsBySession.removeValue(forKey: sessionId)
        } else {
            queuedPromptsBySession[sessionId] = queue
        }
        return item
    }

    private func dispatchPrompt(sessionId: String, text: String, images: [ACPImageContent]) {
        guard let client, let session = loadedSessions[sessionId] else { return }

        let token = UUID()
        let previousToken = activePromptTokens[sessionId]
        let previousTask = activePromptTasks[sessionId]
        activePromptTokens[sessionId] = token
        inFlightPromptTokens.insert(token)
        markSessionRead(sessionId)

        let sentAt = Date()
        let userItem = TimelineItem.userMessage(
            id: "user-\(UUID().uuidString)",
            text: text,
            images: images,
            timestamp: sentAt
        )
        loadedSessions[sessionId] = beginPromptMetrics(
            in: session.updating(
                timeline: session.timeline + [userItem],
                isRunning: true,
                isWaitingForBackgroundTasks: false,
                errorMessage: .some(nil)
            ),
            sentAt: sentAt
        )

        let promptTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.inFlightPromptTokens.remove(token)
            }

            var didCompleteResponse = false
            do {
                let response = try await client.sendPrompt(
                    sessionId: sessionId,
                    text: text,
                    images: images
                )
                guard self.activePromptTokens[sessionId] == token else { return }
                flushPendingEvents()
                if let current = self.loadedSessions[sessionId] {
                    self.loadedSessions[sessionId] = finishPromptMetrics(
                        in: current,
                        completedAt: Date(),
                        usage: response.usage
                    )
                }
                didCompleteResponse = response.stopReason != "cancelled"
            } catch {
                guard self.activePromptTokens[sessionId] == token else { return }
                flushPendingEvents()
                self.appendError(error.localizedDescription, for: sessionId)
                // ステア送信が拒否されても直前の実行中ターンがまだ生きていれば、
                // 元のトークンを復元して pendingPermissions / pendingElicitations / isRunning を維持する。
                if let previousToken,
                   self.inFlightPromptTokens.contains(previousToken) {
                    self.activePromptTokens[sessionId] = previousToken
                    self.activePromptTasks[sessionId] = previousTask
                    return
                }
                if let current = self.loadedSessions[sessionId] {
                    self.loadedSessions[sessionId] = cancelPromptMetrics(in: current)
                }
            }

            guard self.activePromptTokens[sessionId] == token else { return }
            self.activePromptTokens.removeValue(forKey: sessionId)
            self.activePromptTasks.removeValue(forKey: sessionId)

            if let current = self.loadedSessions[sessionId] {
                self.loadedSessions[sessionId] = current.updating(
                    pendingPermissions: [],
                    pendingElicitations: [],
                    isRunning: false
                )
            }

            if didCompleteResponse, let next = self.dequeueNextPrompt(for: sessionId) {
                self.dispatchPrompt(sessionId: sessionId, text: next.text, images: next.images)
                return
            }

            self.recordPromptCompletion(for: sessionId, didCompleteResponse: didCompleteResponse)

            await self.refreshSessions()
            if let finishedSession = self.loadedSessions[sessionId] {
                let cwd = finishedSession.cwd
                let branch = finishedSession.gitBranch
                let timeline = finishedSession.timeline
                if !cwd.isEmpty {
                    Task {
                        await self.refreshPullRequest(
                            forCwd: cwd,
                            fallbackBranch: branch,
                            timeline: timeline
                        )
                    }
                }
            }
            Task { await self.refreshQuotaUsage() }
        }
        activePromptTasks[sessionId] = promptTask
    }

    func cancelActiveTurn() {
        guard let client, let sessionId = activeSessionId else { return }
        networkRecoveryTasks.removeValue(forKey: sessionId)?.cancel()
        queuedPromptsBySession.removeValue(forKey: sessionId)
        for request in loadedSessions[sessionId]?.pendingElicitations ?? [] {
            respondToElicitation(request, response: .cancel)
        }
        Task {
            try? await client.cancelSession(sessionId: sessionId)
        }
    }

    func setConfigOption(configId: String, value: String) {
        guard let sessionId = activeSessionId else {
            pendingConfigOverrides[configId] = value
            if let modelOption = configOption(matchingCategory: "model", in: referenceConfigOptions),
               modelOption.id == configId {
                if let modelOptions = configOptionsByModel[value] {
                    pendingConfigOverrides = pruneIncompatibleOverrides(pendingConfigOverrides, for: modelOptions)
                } else if client != nil {
                    Task { await loadModelConfigOptionsIfNeeded() }
                }
            }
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
                    recordConfigOptions(updated)
                    saveSessionConfigValues(updated, for: sessionId)
                }
                if !updated.isEmpty, let current = loadedSessions[sessionId] {
                    loadedSessions[sessionId] = applySessionUpdate(.configOptionUpdate(updated), to: current)
                }
            } catch {
                setSessionError(error.localizedDescription, for: sessionId)
            }
        }
    }

    private var hasLoadedAllModelConfigOptions: Bool {
        guard let modelOption = configOption(matchingCategory: "model", in: agentDefaultConfigOptions),
              !modelOption.options.isEmpty else {
            return false
        }
        return modelOption.options.allSatisfy { configOptionsByModel[$0.value] != nil }
    }

    /// モデルごとに異なる configOptions（例: thought_level の選択肢）を ACP の一時セッション経由で取得する。
    /// ACP にはセッション外でモデル別の選択肢を照会するメソッドがないため、接続ごとに 1 度だけ照会する。
    func loadModelConfigOptionsIfNeeded() async {
        guard !hasLoadedAllModelConfigOptions, let client else { return }
        if let existingTask = modelConfigOptionsTask {
            await existingTask.value
            return
        }

        let probeClient = client
        let shouldClose = supportsCloseSession
        let probeCwd = FileManager.default.temporaryDirectory.path

        let task = Task { [weak self] in
            do {
                let created = try await probeClient.newSession(cwd: probeCwd)
                let probeSessionId = created.sessionId
                let cleanupProbeSession: @Sendable () async -> Void = {
                    if shouldClose {
                        try? await probeClient.closeSession(sessionId: probeSessionId)
                    }
                    try? await probeClient.deleteConversation(sessionId: probeSessionId)
                }
                var cleanedUp = false
                defer {
                    if !cleanedUp {
                        Task { await cleanupProbeSession() }
                    }
                }

                let defaultOptions = created.configOptions
                var discovered: [String: [ACPConfigOption]] = [:]
                if let modelOption = configOption(matchingCategory: "model", in: defaultOptions) {
                    if !modelOption.currentValue.isEmpty {
                        discovered[modelOption.currentValue] = defaultOptions
                    }
                    for choice in modelOption.options where discovered[choice.value] == nil {
                        try Task.checkCancellation()
                        if let updated = try? await probeClient.setConfigOption(
                            sessionId: probeSessionId,
                            configId: modelOption.id,
                            value: choice.value
                        ), !updated.isEmpty {
                            discovered[choice.value] = updated
                        }
                    }
                }

                if !Task.isCancelled, let self, self.client === probeClient {
                    if !defaultOptions.isEmpty {
                        self.agentDefaultConfigOptions = defaultOptions
                        if self.cachedConfigOptions.isEmpty {
                            self.cachedConfigOptions = defaultOptions
                        }
                    }
                    for (modelId, options) in discovered {
                        self.configOptionsByModel[modelId] = options
                    }
                }

                cleanedUp = true
                await cleanupProbeSession()
            } catch {
                // 次回の設定表示や新規ドラフト時に再試行できるよう未取得のままにする
            }
        }

        modelConfigOptionsTask = task
        await task.value
        if modelConfigOptionsTask == task {
            modelConfigOptionsTask = nil
        }
    }

    func respondToPermission(_ request: ACPPermissionRequest, optionId: String) {
        guard let client else { return }
        if let current = loadedSessions[request.sessionId] {
            loadedSessions[request.sessionId] = removePermissionRequest(id: request.id, from: current)
        }
        Task {
            do {
                try await client.respondToPermission(requestID: request.requestID, optionId: optionId)
            } catch {
                setSessionError(error.localizedDescription, for: request.sessionId)
            }
        }
    }

    func respondToElicitation(_ request: ACPElicitationRequest, response: ElicitationResponse) {
        guard let client else { return }
        if let current = loadedSessions[request.sessionId] {
            var next = removeElicitationRequest(id: request.id, from: current)
            if let answerOutput = formatElicitationResponseAsAskQuestionOutput(request: request, response: response) {
                next = recordAskQuestionAnswer(answerOutput, in: next)
            }
            loadedSessions[request.sessionId] = next
        }
        Task {
            do {
                try await client.respondToElicitation(requestID: request.requestID, response: response)
            } catch {
                setSessionError(error.localizedDescription, for: request.sessionId)
            }
        }
    }

    func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Select Workspace")
        panel.directoryURL = URL(fileURLWithPath: selectedWorkspacePath)

        if panel.runModal() == .OK, let url = panel.url {
            selectWorkspaceDirectory(url.path)
            if activeSession != nil {
                startNewSessionDraft(inheritActiveSessionWorkspace: false)
            }
        }
    }

    func applySlashCommand(_ command: ACPSlashCommand) {
        composerText = "/\(command.name) "
    }

    func addComposerImages(_ images: [ACPImageContent]) {
        appendComposerImages(images, for: activeComposerDraftKey)
    }

    private func appendComposerImages(_ images: [ACPImageContent], for key: ComposerDraftKey) {
        guard supportsImagePrompt, !images.isEmpty else { return }
        updateComposerDraft(for: key) { $0.images.append(contentsOf: images) }
    }

    func removeComposerImage(id: String) {
        updateComposerDraft(for: activeComposerDraftKey) { $0.images.removeAll { $0.id == id } }
    }

    func replaceComposerImage(_ updated: ACPImageContent) {
        updateComposerDraft(for: activeComposerDraftKey) { draft in
            guard let index = draft.images.firstIndex(where: { $0.id == updated.id }) else { return }
            draft.images[index] = updated
        }
    }

    func chooseImages() {
        guard supportsImagePrompt else { return }
        let targetKey = activeComposerDraftKey
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = String(localized: "Attach")

        if panel.runModal() == .OK {
            let loaded = panel.urls.compactMap { loadImageAttachment(fromFileURL: $0) }
            appendComposerImages(loaded, for: targetKey)
        }
    }

    func canPasteImagesFromPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        guard supportsImagePrompt else { return false }
        return pasteboardMayContainImage(pasteboard)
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

        let targetKey = activeComposerDraftKey
        Task { [weak self] in
            let loaded = await loadImagesFromItemProviders(providers)
            guard let self, !loaded.isEmpty else { return }
            self.appendComposerImages(loaded, for: targetKey)
        }
        return true
    }

    // MARK: - Event Handling

    private func recordConfigOptions(_ options: [ACPConfigOption]) {
        guard !options.isEmpty,
              let modelOption = configOption(matchingCategory: "model", in: options),
              !modelOption.currentValue.isEmpty else {
            return
        }
        configOptionsByModel[modelOption.currentValue] = options
    }

    /// desired の値と異なるものだけ session/set_config_option で送り、Agent が返した最終的な設定を返す
    private func applyConfigOptions(
        _ desired: [String: String],
        to current: [ACPConfigOption],
        sessionId: String,
        client: ACPProcessClient
    ) async -> [ACPConfigOption] {
        var configOptions = current
        var remaining = desired
        while let update = nextConfigUpdate(desired: remaining, current: configOptions) {
            remaining.removeValue(forKey: update.configId)
            if let updated = try? await client.setConfigOption(
                sessionId: sessionId,
                configId: update.configId,
                value: update.value
            ), !updated.isEmpty {
                configOptions = updated
            }
        }
        return configOptions
    }

    // MARK: - Session config persistence (UserDefaults 副作用)

    private static func sessionConfigValuesKey(_ sessionId: String) -> String {
        "Hypergravity.sessionConfigValues.\(sessionId)"
    }

    private func savedSessionConfigValues(for sessionId: String) -> [String: String] {
        userDefaults.dictionary(forKey: Self.sessionConfigValuesKey(sessionId)) as? [String: String] ?? [:]
    }

    private func saveSessionConfigValues(_ options: [ACPConfigOption], for sessionId: String) {
        saveSessionConfigValues(configValues(of: options), for: sessionId)
    }

    private func saveSessionConfigValues(_ values: [String: String], for sessionId: String) {
        guard !values.isEmpty else { return }
        userDefaults.set(values, forKey: Self.sessionConfigValuesKey(sessionId))
    }

    private func removeSessionConfigValues(for sessionId: String) {
        userDefaults.removeObject(forKey: Self.sessionConfigValuesKey(sessionId))
    }

    private static let worktreeBaseBranchByProjectKey = "Hypergravity.worktreeBaseBranchByProject"
    private static let worktreeFetchRemoteByDirectoryKey = "Hypergravity.worktreeFetchRemoteByDirectory"

    private func savedWorktreeBaseRef(for repositoryRoot: String) -> String? {
        let map = userDefaults.dictionary(forKey: Self.worktreeBaseBranchByProjectKey) as? [String: String]
        let saved = map?[normalizeWorkspacePath(repositoryRoot)]
        return (saved?.isEmpty == false) ? saved : nil
    }

    private func saveWorktreeBaseRef(_ refName: String, for repositoryRoot: String) {
        let key = normalizeWorkspacePath(repositoryRoot)
        var map = userDefaults.dictionary(forKey: Self.worktreeBaseBranchByProjectKey) as? [String: String] ?? [:]
        guard map[key] != refName else { return }
        map[key] = refName
        userDefaults.set(map, forKey: Self.worktreeBaseBranchByProjectKey)
    }

    private func startEventLoop(for client: ACPProcessClient) {
        eventLoopTask?.cancel()
        eventFlushTask?.cancel()
        eventFlushTask = nil
        pendingEventBuffer.withLock { $0.removeAll() }

        let buffer = pendingEventBuffer
        eventLoopTask = Task.detached { [weak self] in
            for await envelope in client.events {
                let needsSchedule = buffer.withLock { pending -> Bool in
                    let wasEmpty = pending.isEmpty
                    pending.append(envelope)
                    return wasEmpty
                }
                if needsSchedule {
                    await self?.scheduleEventFlush()
                }
            }
        }
    }

    private func scheduleEventFlush() {
        guard eventFlushTask == nil else { return }
        eventFlushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.eventFlushInterval)
            guard !Task.isCancelled, let self else { return }
            self.eventFlushTask = nil
            self.flushPendingEvents()
            if !self.pendingEventBuffer.withLock({ $0.isEmpty }) {
                self.scheduleEventFlush()
            }
        }
    }

    private func flushPendingEvents() {
        let batch = pendingEventBuffer.withLock { pending -> [ACPEventEnvelope] in
            guard !pending.isEmpty else { return [] }
            let drained = pending
            pending.removeAll(keepingCapacity: true)
            return drained
        }
        guard !batch.isEmpty else { return }
        handleEvents(batch)
    }

    func handleEvents(_ batch: [ACPEventEnvelope]) {
        var updatedLoadedSessions = loadedSessions
        var didChangeLoadedSessions = false
        var updatedSessions = sessions
        var didChangeSessions = false
        var hasLiveThoughtChunk = false

        @discardableResult
        func updateSession(_ sessionId: String, _ transform: (SessionState) -> SessionState?) -> Bool {
            if let current = loadingSessionStates[sessionId] {
                if let nextState = transform(current) {
                    loadingSessionStates[sessionId] = nextState
                }
                return true
            }
            if let current = updatedLoadedSessions[sessionId] {
                if let nextState = transform(current) {
                    updatedLoadedSessions[sessionId] = nextState
                    didChangeLoadedSessions = true
                }
                return true
            }
            return false
        }

        for envelope in batch {
            switch envelope.event {
            case .sessionUpdate(let sessionId, let update, let receivedAt):
                if receivedAt != nil {
                    lastLiveUpdateSequence[sessionId] = envelope.sequence
                }
                if case .availableCommandsUpdate(let commands) = update, !commands.isEmpty {
                    cachedSlashCommands = commands
                }
                var shouldSkipSessionInfoUpdate = false
                updateSession(sessionId) { current in
                    if receivedAt != nil, case .agentThoughtChunk(let chunk) = update, !chunk.isEmpty {
                        hasLiveThoughtChunk = true
                    }
                    if let minSeq = minConfigEventSequence[sessionId], envelope.sequence <= minSeq {
                        switch update {
                        case .configOptionUpdate, .currentModeUpdate:
                            shouldSkipSessionInfoUpdate = true
                            return nil
                        default:
                            break
                        }
                    }
                    if case .configOptionUpdate(let options) = update, !options.isEmpty {
                        cachedConfigOptions = options
                        recordConfigOptions(options)
                    }
                    return applySessionUpdate(update, to: current, receivedAt: receivedAt)
                }
                if shouldSkipSessionInfoUpdate {
                    continue
                }

                if case .sessionInfoUpdate(let newTitle, let newUpdatedAt) = update {
                    updatedSessions = applySessionInfoUpdateToSummaries(
                        sessionId: sessionId,
                        title: newTitle,
                        updatedAt: newUpdatedAt,
                        to: updatedSessions,
                        loadedSession: loadingSessionStates[sessionId] ?? updatedLoadedSessions[sessionId],
                        deletedIds: deletedSessionIds
                    )
                    didChangeSessions = true
                }

            case .permissionRequest(let request):
                updateSession(request.sessionId) { appendPermissionRequest(request, to: $0) }

            case .elicitationRequest(let request):
                // 表示先のセッションがない（request スコープなど）場合は、ユーザーが応答できないので cancel を返す
                if !updateSession(request.sessionId, { appendElicitationRequest(request, to: $0) }) {
                    respondToElicitation(request, response: .cancel)
                }

            case .terminated(let code, let stderr):
                let message = ACPClientError.processTerminated(code: code, stderr: stderr).localizedDescription
                connectionState = .failed(message)
                clearAllLoadingSessions()
                for (sessionId, current) in updatedLoadedSessions {
                    updatedLoadedSessions[sessionId] = cancelPromptMetrics(in: current).updating(
                        pendingPermissions: [],
                        pendingElicitations: [],
                        isRunning: false,
                        errorMessage: .some(message)
                    )
                    didChangeLoadedSessions = true
                }
            }
        }

        if didChangeLoadedSessions {
            loadedSessions = updatedLoadedSessions
        }
        if didChangeSessions {
            sessions = updatedSessions
        }

        if hasLiveThoughtChunk {
            let pretranslationTargets = liveThoughtPretranslationTargets(
                from: batch,
                loadedSessionIds: Set(updatedLoadedSessions.keys),
                activeSessionId: activeSessionId
            )
            for target in pretranslationTargets {
                thoughtTranslation.prefetchIfInstalled(
                    text: target.text,
                    strategy: thoughtTranslationStrategy,
                    prioritize: target.prioritize
                )
            }
        }
    }

    private func refreshSelectedWorkspaceGitInfo() {
        let targetPath = selectedWorkspacePath
        workspaceInspectionTask?.cancel()
        workspaceInspectionTask = Task { [weak self] in
            let info = await inspectGitWorkspace(at: targetPath)
            let branches: GitWorktreeBaseBranches
            let repoRoot = info.canonicalRepositoryRoot
            if let repoRoot {
                branches = await listGitWorktreeBaseBranches(in: repoRoot)
            } else {
                branches = .empty
            }
            guard !Task.isCancelled, let self, self.selectedWorkspacePath == targetPath else { return }
            self.selectedWorkspaceGitSnapshot = SelectedWorkspaceGitSnapshot(
                path: targetPath,
                info: info,
                branches: branches
            )
            let savedRef = repoRoot.flatMap { self.savedWorktreeBaseRef(for: $0) }
            self.selectedWorktreeBaseRef = resolveSelectedWorktreeBaseRef(
                saved: savedRef,
                availableBranches: branches
            )
            self.prefetchSelectedWorktreeRemote()
        }
    }

    private func prefetchSelectedWorktreeRemote() {
        remotePrefetchTask?.cancel()
        remotePrefetchTask = nil
        guard useWorktreeForNewSession,
              fetchRemoteForWorktree,
              let repoRoot = selectedWorkspaceGitInfo.canonicalRepositoryRoot,
              let baseRef = selectedWorktreeBaseRef ?? selectedWorkspaceBranches.defaultBranch?.refName,
              let remoteName = remoteNameForRef(baseRef) else {
            return
        }
        let targetPath = selectedWorkspacePath
        remotePrefetchTask = Task { [weak self] in
            guard let self else { return }
            let didFetch = await self.remotePrefetcher.prefetch(
                repositoryRoot: repoRoot,
                remoteName: remoteName
            )
            guard didFetch, !Task.isCancelled, self.selectedWorkspacePath == targetPath else { return }
            let updatedBranches = await listGitWorktreeBaseBranches(in: repoRoot)
            guard !Task.isCancelled,
                  var snapshot = self.selectedWorkspaceGitSnapshot,
                  snapshot.path == targetPath,
                  snapshot.branches != updatedBranches else { return }
            snapshot.branches = updatedBranches
            self.selectedWorkspaceGitSnapshot = snapshot
        }
    }

    private func resolveSessionWorkspaceRoots(for sessions: [ACPSessionSummary]) async {
        let unresolvedPaths = Array(Set(
            sessions
                .map { $0.cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && resolvedWorkspaceRoots[$0] == nil }
        ))
        guard !unresolvedPaths.isEmpty else { return }

        let resolved = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: unresolvedPaths.map { path in
                (path, resolveLinkedWorktreeMainRepositoryRoot(at: path) ?? path)
            })
        }.value

        for (path, root) in resolved {
            resolvedWorkspaceRoots[path] = root
        }
    }

    private func appendError(_ message: String, for sessionId: String) {
        guard let current = loadedSessions[sessionId] else { return }
        let errorItem = TimelineItem.error(id: "err-\(UUID().uuidString)", text: message, timestamp: Date())
        loadedSessions[sessionId] = current.updating(
            timeline: current.timeline + [errorItem],
            isRunning: false,
            errorMessage: .some(message)
        )
    }

    func setSessionError(_ message: String, for sessionId: String) {
        if let current = loadedSessions[sessionId] {
            loadedSessions[sessionId] = current.updating(errorMessage: .some(message))
        } else {
            transientErrorMessage = message
        }
    }

    // MARK: - Network Recovery (half-open SSE stream workaround)

    private func startNetworkPathMonitoring() {
        stopNetworkPathMonitoring()
        let stream = makeNetworkPathStream()
        networkMonitorTask = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleNetworkPathChange(snapshot)
            }
        }
    }

    private func stopNetworkPathMonitoring() {
        networkMonitorTask?.cancel()
        networkMonitorTask = nil
        lastNetworkPathSnapshot = nil
        for task in networkRecoveryTasks.values {
            task.cancel()
        }
        networkRecoveryTasks.removeAll()
    }

    /// ネットワーク経路の復旧・切替を検知したとき、LLM 応答待ちのまま無応答（half-open）で
    /// 固まっているセッションを猶予時間後に `session/close` → `session/load` でワーカー再起動して再開する。
    private func handleNetworkPathChange(_ snapshot: NetworkPathSnapshot) {
        let previous = lastNetworkPathSnapshot
        lastNetworkPathSnapshot = snapshot

        guard shouldTriggerNetworkRecovery(previous: previous, current: snapshot),
              client != nil,
              supportsCloseSession else {
            return
        }

        for (sessionId, session) in loadedSessions where isSessionEligibleForNetworkRecovery(session) {
            let baselineSequence = lastLiveUpdateSequence[sessionId] ?? 0
            let baselineToken = activePromptTokens[sessionId]
            networkRecoveryTasks[sessionId]?.cancel()
            networkRecoveryTasks[sessionId] = Task { [weak self] in
                defer {
                    self?.networkRecoveryTasks.removeValue(forKey: sessionId)
                }
                try? await Task.sleep(for: Self.networkRecoveryGracePeriod)
                guard !Task.isCancelled, let self, self.client != nil else { return }
                guard self.activePromptTokens[sessionId] == baselineToken,
                      (self.lastLiveUpdateSequence[sessionId] ?? 0) <= baselineSequence,
                      let current = self.loadedSessions[sessionId],
                      isSessionEligibleForNetworkRecovery(current) else {
                    return
                }
                await self.recoverStalledSession(sessionId: sessionId)
            }
        }
    }

    private func recoverStalledSession(sessionId: String) async {
        guard let client,
              let currentSession = loadedSessions[sessionId],
              supportsCloseSession else {
            return
        }

        // 旧プロンプトの終了エラーがタイムラインへ追記されないよう、トークンを先に差し替える
        let recoveryToken = UUID()
        activePromptTokens[sessionId] = recoveryToken
        activePromptTasks.removeValue(forKey: sessionId)?.cancel()

        try? await client.closeSession(sessionId: sessionId)
        guard !Task.isCancelled,
              self.client === client,
              activePromptTokens[sessionId] == recoveryToken else {
            return
        }

        let targetCwd = currentSession.cwd.isEmpty ? selectedWorkspacePath : currentSession.cwd
        let summary = sessions.first(where: { $0.sessionId == sessionId })

        // 旧 worker からの残りイベントを掃き出してからリプレイ先を用意する
        flushPendingEvents()
        // 画面のチラつきを避けるため、loadingSessionStates 側で履歴リプレイを受けてから差し替える
        loadingSessionStates[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: targetCwd,
            additionalDirectories: summary?.additionalDirectories ?? currentSession.additionalDirectories,
            title: summary?.displayTitle ?? currentSession.title,
            updatedAt: summary?.updatedAt ?? currentSession.updatedAt,
            availableCommands: cachedSlashCommands
        )
        defer { loadingSessionStates.removeValue(forKey: sessionId) }

        do {
            let (resolvedSessionId, configOptions) = try await loadAndConfigureSession(
                sessionId: sessionId,
                cwd: targetCwd,
                client: client
            )
            flushPendingEvents()

            guard !Task.isCancelled,
                  self.client === client,
                  activePromptTokens[sessionId] == recoveryToken else {
                return
            }

            commitLoadedSession(
                summarySessionId: sessionId,
                resolvedSessionId: resolvedSessionId,
                configOptions: configOptions,
                gitInfo: GitWorkspaceInspection(
                    isGitRepository: currentSession.gitBranch != nil,
                    repositoryRoot: nil,
                    mainRepositoryRoot: nil,
                    currentBranch: currentSession.gitBranch,
                    isLinkedWorktree: currentSession.isWorktree
                )
            )
            dispatchPrompt(
                sessionId: resolvedSessionId,
                text: networkRecoveryContinuationPrompt,
                images: []
            )
        } catch {
            guard activePromptTokens[sessionId] == recoveryToken else { return }
            activePromptTokens.removeValue(forKey: sessionId)
            if let current = loadedSessions[sessionId] {
                loadedSessions[sessionId] = cancelPromptMetrics(in: current).updating(
                    pendingPermissions: [],
                    pendingElicitations: [],
                    isRunning: false,
                    errorMessage: .some(error.localizedDescription)
                )
            }
        }
    }
}
