import Foundation
import OSLog

private nonisolated let worktreeLogger = Logger(subsystem: "HypergravityKit", category: "GitWorktree")
private nonisolated let worktreeIncludeFileName = ".worktreeinclude"

nonisolated enum GitWorktreeError: LocalizedError, Equatable, Sendable {
    case notAGitRepository(String)
    case noCommitsInRepository
    case gitCommandFailed(arguments: [String], status: Int32, stderr: String)

    var errorDescription: String? {
        switch self {
        case .notAGitRepository(let path):
            return String(localized: "The selected folder is not a Git repository: \(path)")
        case .noCommitsInRepository:
            return String(localized: "The repository must have at least one commit to create a worktree.")
        case .gitCommandFailed(let arguments, let status, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = (["git"] + arguments).joined(separator: " ")
            if detail.isEmpty {
                return String(localized: "`\(command)` failed (exit code: \(status)).")
            }
            return String(localized: "`\(command)` failed: \(detail)")
        }
    }
}

nonisolated struct GitWorktreeInfo: Equatable, Sendable {
    let worktreePath: String
    let branchName: String
    let repositoryRoot: String
}

nonisolated struct GitBranchOption: Equatable, Hashable, Sendable, Identifiable {
    enum Kind: Equatable, Hashable, Sendable {
        case local
        case remote
    }

    let refName: String
    let displayName: String
    let kind: Kind

    var id: String { refName }
}

nonisolated struct GitWorktreeBaseBranches: Equatable, Sendable {
    let defaultBranch: GitBranchOption?
    let localBranches: [GitBranchOption]
    let remoteBranches: [GitBranchOption]

    static let empty = GitWorktreeBaseBranches(
        defaultBranch: nil,
        localBranches: [],
        remoteBranches: []
    )

    var isEmpty: Bool {
        localBranches.isEmpty && remoteBranches.isEmpty
    }

    func option(for refName: String) -> GitBranchOption? {
        remoteBranches.first(where: { $0.refName == refName })
            ?? localBranches.first(where: { $0.refName == refName })
    }

    func contains(refName: String) -> Bool {
        option(for: refName) != nil
    }
}

nonisolated struct GitWorkspaceInspection: Equatable, Sendable {
    let isGitRepository: Bool
    let repositoryRoot: String?
    let mainRepositoryRoot: String?
    let currentBranch: String?
    let isLinkedWorktree: Bool

    static let notGit = GitWorkspaceInspection(
        isGitRepository: false,
        repositoryRoot: nil,
        mainRepositoryRoot: nil,
        currentBranch: nil,
        isLinkedWorktree: false
    )

    var canonicalRepositoryRoot: String? {
        guard isGitRepository else { return nil }
        return (mainRepositoryRoot ?? repositoryRoot).map(normalizeWorkspacePath)
    }
}

// MARK: - Pure Helpers

private nonisolated let worktreeAdjectives = [
    "amber", "brisk", "calm", "clear", "crisp", "fern", "gold", "keen",
    "lively", "misty", "north", "pine", "quick", "quiet", "silver", "swift"
]

private nonisolated let worktreeNouns = [
    "brook", "cedar", "crest", "falcon", "fjord", "grove", "harbor", "meadow",
    "otter", "pebble", "ridge", "river", "sparrow", "summit", "trail", "valley"
]

nonisolated func makeWorktreeName(seed: UInt64) -> String {
    let adjective = worktreeAdjectives[Int(seed & 0xF)]
    let noun = worktreeNouns[Int((seed >> 4) & 0xF)]
    let suffix = String(format: "%04x", UInt16((seed >> 8) & 0xFFFF))
    return "\(adjective)-\(noun)-\(suffix)"
}

nonisolated func makeWorktreeBranchName(worktreeName: String) -> String {
    "hypergravity/\(worktreeName)"
}

nonisolated func sanitizeWorktreeSlug(_ raw: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let mapped = raw.unicodeScalars.map { scalar -> Character in
        allowed.contains(scalar) ? Character(scalar) : "-"
    }
    let collapsed = String(mapped)
        .split(separator: "-", omittingEmptySubsequences: true)
        .joined(separator: "-")
    return collapsed.isEmpty ? "repo" : collapsed
}

nonisolated func makeWorktreeDirectoryPath(
    baseDirectory: String,
    repositoryRoot: String,
    worktreeName: String
) -> String {
    let repoName = URL(fileURLWithPath: repositoryRoot).lastPathComponent
    let repoSlug = sanitizeWorktreeSlug(repoName)
    return URL(fileURLWithPath: baseDirectory)
        .appendingPathComponent(repoSlug, isDirectory: true)
        .appendingPathComponent(worktreeName, isDirectory: true)
        .standardizedFileURL
        .path
}

nonisolated func isManagedWorktreePath(_ path: String, baseDirectory: String) -> Bool {
    isPathWithinDirectory(path, directory: baseDirectory)
}

nonisolated func managedWorktreeRepositorySlug(for path: String, baseDirectory: String) -> String? {
    let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
    let normalizedBase = URL(fileURLWithPath: baseDirectory).standardizedFileURL.path
    let prefix = normalizedBase.hasSuffix("/") ? normalizedBase : normalizedBase + "/"
    guard normalizedPath.hasPrefix(prefix) else { return nil }
    let relative = normalizedPath.dropFirst(prefix.count)
    let components = relative.split(separator: "/", omittingEmptySubsequences: true)
    guard components.count >= 2 else { return nil }
    return String(components[0])
}

nonisolated func parseGitWorkspaceInspection(
    toplevel: String,
    gitDir: String,
    gitCommonDir: String,
    branch: String?
) -> GitWorkspaceInspection {
    let normalizedToplevel = URL(fileURLWithPath: toplevel).standardizedFileURL.path
    let normalizedGitDir = URL(fileURLWithPath: gitDir).standardizedFileURL.path
    let normalizedCommonDir = URL(fileURLWithPath: gitCommonDir).standardizedFileURL.path
    let isLinked = normalizedGitDir != normalizedCommonDir

    let mainRepoRoot: String
    if URL(fileURLWithPath: normalizedCommonDir).lastPathComponent == ".git" {
        mainRepoRoot = URL(fileURLWithPath: normalizedCommonDir)
            .deletingLastPathComponent()
            .standardizedFileURL
            .path
    } else {
        mainRepoRoot = normalizedToplevel
    }

    let trimmedBranch = branch?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedBranch: String? = if let trimmedBranch, !trimmedBranch.isEmpty, trimmedBranch != "HEAD" {
        trimmedBranch
    } else {
        nil
    }

    return GitWorkspaceInspection(
        isGitRepository: true,
        repositoryRoot: normalizedToplevel,
        mainRepositoryRoot: mainRepoRoot,
        currentBranch: resolvedBranch,
        isLinkedWorktree: isLinked
    )
}

nonisolated func parseGitDirPointer(_ content: String, relativeTo directoryPath: String) -> String? {
    guard let firstLine = content
        .split(whereSeparator: \.isNewline)
        .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        .first(where: { !$0.isEmpty }) else {
        return nil
    }
    let prefix = "gitdir:"
    guard firstLine.hasPrefix(prefix) else { return nil }
    let rawPath = firstLine.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !rawPath.isEmpty else { return nil }

    if rawPath.hasPrefix("/") {
        return URL(fileURLWithPath: rawPath).standardizedFileURL.path
    }
    let baseURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
    return URL(fileURLWithPath: rawPath, relativeTo: baseURL).standardizedFileURL.path
}

nonisolated func resolveMainRepositoryRoot(gitDir: String, commonDirContent: String) -> String? {
    let rawCommonDir = commonDirContent.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !rawCommonDir.isEmpty else { return nil }

    let normalizedGitDir = URL(fileURLWithPath: gitDir).standardizedFileURL.path
    let normalizedCommonDir: String
    if rawCommonDir.hasPrefix("/") {
        normalizedCommonDir = URL(fileURLWithPath: rawCommonDir).standardizedFileURL.path
    } else {
        let gitDirURL = URL(fileURLWithPath: normalizedGitDir, isDirectory: true)
        normalizedCommonDir = URL(fileURLWithPath: rawCommonDir, relativeTo: gitDirURL).standardizedFileURL.path
    }

    guard normalizedCommonDir != normalizedGitDir else { return nil }
    let commonDirURL = URL(fileURLWithPath: normalizedCommonDir)
    guard commonDirURL.lastPathComponent == ".git" else { return nil }
    return commonDirURL.deletingLastPathComponent().standardizedFileURL.path
}

nonisolated func defaultWorktreesBaseDirectory(
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> String {
    URL(fileURLWithPath: homeDirectory)
        .appendingPathComponent(".hypergravity", isDirectory: true)
        .appendingPathComponent("worktrees", isDirectory: true)
        .standardizedFileURL
        .path
}

nonisolated func resolveWorktreeBaseRef(
    remoteHeadRef: String?,
    existingRefs: Set<String>
) -> String {
    var candidates: [String] = []
    if let remoteHeadRef {
        let trimmed = remoteHeadRef.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("refs/remotes/origin/") {
            candidates.append(trimmed)
        }
    }
    candidates.append(contentsOf: [
        "refs/remotes/origin/main",
        "refs/remotes/origin/master",
        "refs/heads/main",
        "refs/heads/master"
    ])
    return candidates.first(where: { existingRefs.contains($0) }) ?? "HEAD"
}

nonisolated func resolveSelectedWorktreeBaseRef(
    saved: String?,
    availableBranches: GitWorktreeBaseBranches
) -> String? {
    guard let saved, availableBranches.contains(refName: saved) else {
        return nil
    }
    return saved
}

nonisolated func remoteNameForRef(_ refName: String) -> String? {
    let prefix = "refs/remotes/"
    guard refName.hasPrefix(prefix) else { return nil }
    let remainder = refName.dropFirst(prefix.count)
    guard let slashIndex = remainder.firstIndex(of: "/"), slashIndex > remainder.startIndex else {
        return nil
    }
    return String(remainder[..<slashIndex])
}

nonisolated func displayNameForGitRef(_ refName: String) -> String {
    if refName.hasPrefix("refs/heads/") {
        return String(refName.dropFirst("refs/heads/".count))
    }
    if refName.hasPrefix("refs/remotes/") {
        return String(refName.dropFirst("refs/remotes/".count))
    }
    return refName
}

nonisolated func parseGitWorktreeBaseBranches(_ output: String) -> GitWorktreeBaseBranches {
    var remoteHeadRef: String?
    var localBranches: [GitBranchOption] = []
    var remoteBranches: [GitBranchOption] = []
    var seenRefs: Set<String> = []

    for rawLine in output.split(whereSeparator: \.isNewline) {
        let fields = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 2 else { continue }
        let refName = String(fields[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let shortName = String(fields[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        let symref = fields.count >= 3
            ? String(fields[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        guard !refName.isEmpty else { continue }

        if refName == "refs/remotes/origin/HEAD", !symref.isEmpty {
            remoteHeadRef = symref
            continue
        }

        if !symref.isEmpty || refName.hasSuffix("/HEAD") {
            continue
        }

        guard seenRefs.insert(refName).inserted else { continue }

        let displayName = shortName.isEmpty ? displayNameForGitRef(refName) : shortName
        if refName.hasPrefix("refs/heads/") {
            localBranches.append(GitBranchOption(refName: refName, displayName: displayName, kind: .local))
        } else if refName.hasPrefix("refs/remotes/") {
            remoteBranches.append(GitBranchOption(refName: refName, displayName: displayName, kind: .remote))
        }
    }

    let resolvedDefaultRef = resolveWorktreeBaseRef(remoteHeadRef: remoteHeadRef, existingRefs: seenRefs)
    let defaultBranch = remoteBranches.first(where: { $0.refName == resolvedDefaultRef })
        ?? localBranches.first(where: { $0.refName == resolvedDefaultRef })

    return GitWorktreeBaseBranches(
        defaultBranch: defaultBranch,
        localBranches: localBranches,
        remoteBranches: remoteBranches
    )
}

nonisolated func parseWorktreeIncludePatterns(_ content: String) -> [String] {
    content
        .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .map(String.init)
        .filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty
                && !line.hasPrefix("#")
                && !worktreeIncludePatternContainsParentTraversal(line)
        }
}

private nonisolated func worktreeIncludePatternContainsParentTraversal(_ pattern: String) -> Bool {
    let body = pattern.hasPrefix("!") ? pattern.dropFirst() : pattern[...]
    return body.split(separator: "/").contains {
        $0.replacingOccurrences(of: "\\", with: "") == ".."
    }
}

private nonisolated let worktreeCheckoutWorkers = 4
private nonisolated let worktreeIncludePathspecChunkSize = 500

nonisolated func shouldExpandIgnoredDirectory(_ directoryPath: String, for patterns: [String]) -> Bool {
    let dirSegments = directoryPath.split(separator: "/")
    guard !dirSegments.isEmpty else { return false }

    return patterns.contains { pattern in
        guard !pattern.hasPrefix("!") else { return false }
        let hadTrailingSlash = pattern.hasSuffix("/")
        let patternSegments = pattern.split(separator: "/")
        guard !patternSegments.isEmpty else { return false }

        if patternSegments.count == 1 {
            let single = patternSegments[0]
            guard !containsGlobMetaCharacters(single) else { return false }
            return dirSegments.contains(single)
        }

        if patternSegments[0] == "**" {
            let directoryCandidates = hadTrailingSlash
                ? patternSegments.dropFirst()
                : patternSegments.dropFirst().dropLast()
            return directoryCandidates.contains { segment in
                !containsGlobMetaCharacters(segment) && dirSegments.contains(segment)
            }
        }

        let sharedCount = min(patternSegments.count, dirSegments.count)
        for index in 0..<sharedCount {
            let patternSegment = patternSegments[index]
            if patternSegment == "**" {
                return true
            }
            if containsGlobMetaCharacters(patternSegment) {
                return index > 0
            }
            if patternSegment != dirSegments[index] {
                return false
            }
        }
        return true
    }
}

private nonisolated func containsGlobMetaCharacters(_ segment: Substring) -> Bool {
    segment.contains("*") || segment.contains("?") || segment.contains("[")
}

nonisolated func collectWorktreeIncludeCandidatePathspecs(
    ignoredEntries: [String],
    patterns: [String]
) -> [String] {
    var pathspecs: [String] = []
    for entry in ignoredEntries {
        if entry.hasSuffix("/") {
            let directory = String(entry.dropLast())
            if isSafeWorktreeIncludeRelativePath(directory),
               shouldExpandIgnoredDirectory(directory, for: patterns) {
                pathspecs.append(":(literal)\(directory)")
            }
        } else if isSafeWorktreeIncludeRelativePath(entry) {
            pathspecs.append(":(literal)\(entry)")
        }
    }
    return pathspecs
}

nonisolated func isSafeWorktreeIncludeRelativePath(_ relativePath: String) -> Bool {
    guard !relativePath.isEmpty,
          !relativePath.hasPrefix("/"),
          !relativePath.contains("\0") else {
        return false
    }
    let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false)
    guard let first = segments.first, first != ".git" else {
        return false
    }
    return !segments.contains { $0.isEmpty || $0 == "." || $0 == ".." }
}

nonisolated func isPathWithinDirectory(_ candidatePath: String, directory: String) -> Bool {
    let normalizedCandidate = URL(fileURLWithPath: candidatePath).standardizedFileURL.path
    let normalizedDirectory = URL(fileURLWithPath: directory).standardizedFileURL.path
    let prefix = normalizedDirectory == "/" ? "/" : normalizedDirectory + "/"
    return normalizedCandidate != normalizedDirectory && normalizedCandidate.hasPrefix(prefix)
}

private nonisolated func canonicalFilePath(for url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
}

nonisolated func isGitRemoteFetchFresh(
    lastSucceededAt: ContinuousClock.Instant?,
    now: ContinuousClock.Instant,
    freshDuration: Duration
) -> Bool {
    guard let lastSucceededAt else { return false }
    return (now - lastSucceededAt) < freshDuration
}

private nonisolated struct GitRemoteFetchKey: Hashable, Sendable {
    let repositoryRoot: String
    let remoteName: String
}

/// 副作用: `(repositoryRoot, remoteName)` ごとの `git fetch` を重複抑止・鮮度管理付きで行う。
actor GitRemotePrefetcher {
    static let defaultFreshDuration: Duration = .seconds(30)

    private var inFlight: [GitRemoteFetchKey: Task<Void, Error>] = [:]
    private var lastSucceededAt: [GitRemoteFetchKey: ContinuousClock.Instant] = [:]
    private let clock = ContinuousClock()

    /// キャッシュが新鮮ならスキップして `false` を返し、そうでなければ（進行中タスクへ合流しつつ）`git fetch` を実行して `true` を返す。
    @discardableResult
    func fetchIfStale(
        repositoryRoot: String,
        remoteName: String,
        freshDuration: Duration = defaultFreshDuration
    ) async throws -> Bool {
        let key = GitRemoteFetchKey(
            repositoryRoot: normalizeWorkspacePath(repositoryRoot),
            remoteName: remoteName
        )
        if let existing = inFlight[key] {
            try await existing.value
            return true
        }
        if isGitRemoteFetchFresh(
            lastSucceededAt: lastSucceededAt[key],
            now: clock.now,
            freshDuration: freshDuration
        ) {
            return false
        }

        let task = Task<Void, Error> {
            try await fetchGitRemote(remoteName, in: key.repositoryRoot)
        }
        inFlight[key] = task
        do {
            try await task.value
            inFlight.removeValue(forKey: key)
            lastSucceededAt[key] = clock.now
            return true
        } catch {
            inFlight.removeValue(forKey: key)
            throw error
        }
    }

    /// バックグラウンドプリフェッチ用の非 throwing ラッパー。実際に `git fetch` が成功したときのみ `true` を返す。
    @discardableResult
    func prefetch(
        repositoryRoot: String,
        remoteName: String,
        freshDuration: Duration = defaultFreshDuration
    ) async -> Bool {
        (try? await fetchIfStale(
            repositoryRoot: repositoryRoot,
            remoteName: remoteName,
            freshDuration: freshDuration
        )) ?? false
    }
}

private nonisolated func fetchGitRemote(_ remoteName: String, in repositoryRoot: String) async throws {
    let fetchArgs = ["fetch", remoteName]
    let fetchOutput = try await runGitCommand(arguments: fetchArgs, workingDirectory: repositoryRoot)
    guard fetchOutput.status == 0 else {
        throw GitWorktreeError.gitCommandFailed(
            arguments: fetchArgs,
            status: fetchOutput.status,
            stderr: fetchOutput.stderr
        )
    }
}

// MARK: - Side-Effecting Git Operations

private nonisolated func runGitCommand(
    arguments: [String],
    workingDirectory: String,
    standardInput: Data? = nil
) async throws -> ProcessOutput {
    try await runProcess(
        executablePath: "/usr/bin/git",
        arguments: arguments,
        workingDirectory: workingDirectory,
        standardInput: standardInput
    )
}

/// 副作用: `git` プロセスを起動せず、`.git` ファイルと `commondir` を直接読み取って
/// linked worktree の親リポジトリルートを解決する。メインリポジトリや非 Git ディレクトリでは `nil` を返す。
nonisolated func resolveLinkedWorktreeMainRepositoryRoot(at path: String) -> String? {
    let fileManager = FileManager.default
    var isDir: ObjCBool = false
    guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else {
        return nil
    }

    var current = URL(fileURLWithPath: path).standardizedFileURL
    if !isDir.boolValue {
        current = current.deletingLastPathComponent()
    }

    while true {
        let dotGitURL = current.appendingPathComponent(".git")
        var dotGitIsDir: ObjCBool = false
        if fileManager.fileExists(atPath: dotGitURL.path, isDirectory: &dotGitIsDir) {
            if dotGitIsDir.boolValue {
                return nil
            }
            guard let dotGitContent = try? String(contentsOf: dotGitURL, encoding: .utf8),
                  let gitDir = parseGitDirPointer(dotGitContent, relativeTo: current.path) else {
                return nil
            }
            let commonDirURL = URL(fileURLWithPath: gitDir, isDirectory: true).appendingPathComponent("commondir")
            guard let commonDirContent = try? String(contentsOf: commonDirURL, encoding: .utf8) else {
                return nil
            }
            return resolveMainRepositoryRoot(gitDir: gitDir, commonDirContent: commonDirContent)
        }

        let parent = current.deletingLastPathComponent()
        if parent.path == current.path {
            return nil
        }
        current = parent
    }
}

nonisolated func inspectGitWorkspace(at path: String) async -> GitWorkspaceInspection {
    guard FileManager.default.fileExists(atPath: path) else {
        return .notGit
    }

    async let revParseTask = try? runGitCommand(
        arguments: ["rev-parse", "--show-toplevel", "--path-format=absolute", "--git-dir", "--git-common-dir"],
        workingDirectory: path
    )
    async let branchTask = try? runGitCommand(
        arguments: ["rev-parse", "--abbrev-ref", "HEAD"],
        workingDirectory: path
    )

    guard let revParse = await revParseTask, revParse.status == 0 else {
        return .notGit
    }

    let lines = revParse.stdout
        .split(whereSeparator: \.isNewline)
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    guard lines.count >= 3 else {
        return .notGit
    }

    let branchOutput = await branchTask
    let branch = (branchOutput?.status == 0) ? branchOutput?.stdout : nil

    return parseGitWorkspaceInspection(
        toplevel: lines[0],
        gitDir: lines[1],
        gitCommonDir: lines[2],
        branch: branch
    )
}

nonisolated func listGitWorktreeBaseBranches(in repositoryRoot: String) async -> GitWorktreeBaseBranches {
    guard FileManager.default.fileExists(atPath: repositoryRoot) else {
        return .empty
    }
    guard let output = try? await runGitCommand(
        arguments: [
            "for-each-ref",
            "--sort=-committerdate",
            "--format=%(refname)\t%(refname:short)\t%(symref)",
            "refs/heads",
            "refs/remotes"
        ],
        workingDirectory: repositoryRoot
    ), output.status == 0 else {
        return .empty
    }
    return parseGitWorktreeBaseBranches(output.stdout)
}

nonisolated func createGitWorktree(
    for workspacePath: String,
    baseRef explicitBaseRef: String? = nil,
    fetchRemote: Bool = true,
    baseDirectory: String = defaultWorktreesBaseDirectory(),
    inspection: GitWorkspaceInspection? = nil,
    remotePrefetcher: GitRemotePrefetcher? = nil
) async throws -> GitWorktreeInfo {
    let resolvedInspection: GitWorkspaceInspection
    if let inspection {
        resolvedInspection = inspection
    } else {
        resolvedInspection = await inspectGitWorkspace(at: workspacePath)
    }
    guard resolvedInspection.isGitRepository,
          let repoRoot = resolvedInspection.mainRepositoryRoot ?? resolvedInspection.repositoryRoot else {
        throw GitWorktreeError.notAGitRepository(workspacePath)
    }

    let normalizedExplicitBaseRef = explicitBaseRef
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .flatMap { $0.isEmpty ? nil : $0 }
    let baseRef: String
    if let normalizedExplicitBaseRef {
        baseRef = normalizedExplicitBaseRef
    } else {
        baseRef = await listGitWorktreeBaseBranches(in: repoRoot).defaultBranch?.refName ?? "HEAD"
    }

    if fetchRemote, let remoteName = remoteNameForRef(baseRef) {
        if let remotePrefetcher {
            try await remotePrefetcher.fetchIfStale(repositoryRoot: repoRoot, remoteName: remoteName)
        } else {
            try await fetchGitRemote(remoteName, in: repoRoot)
        }
    }

    let worktreeName = makeWorktreeName(seed: UInt64.random(in: 0...UInt64.max))
    let branchName = makeWorktreeBranchName(worktreeName: worktreeName)
    let worktreePath = makeWorktreeDirectoryPath(
        baseDirectory: baseDirectory,
        repositoryRoot: repoRoot,
        worktreeName: worktreeName
    )

    let parentDir = URL(fileURLWithPath: worktreePath).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

    let canonicalRepoRoot = canonicalFilePath(for: URL(fileURLWithPath: repoRoot))
    async let includedRelativePathsTask = resolveWorktreeIncludeFiles(
        in: repoRoot,
        canonicalRepositoryRoot: canonicalRepoRoot
    )

    let addArgs = [
        "-c", "checkout.workers=\(worktreeCheckoutWorkers)",
        "worktree", "add", "--quiet", "--no-track", "-b", branchName, worktreePath, baseRef
    ]
    let addOutput = try await runGitCommand(arguments: addArgs, workingDirectory: repoRoot)
    guard addOutput.status == 0 else {
        let baseCheckArgs = ["rev-parse", "--verify", baseRef]
        if let baseCheck = try? await runGitCommand(arguments: baseCheckArgs, workingDirectory: repoRoot),
           baseCheck.status != 0 {
            if normalizedExplicitBaseRef != nil {
                throw GitWorktreeError.gitCommandFailed(
                    arguments: baseCheckArgs,
                    status: baseCheck.status,
                    stderr: baseCheck.stderr
                )
            }
            throw GitWorktreeError.noCommitsInRepository
        }
        throw GitWorktreeError.gitCommandFailed(
            arguments: addArgs,
            status: addOutput.status,
            stderr: addOutput.stderr
        )
    }

    let includedRelativePaths = await includedRelativePathsTask
    copyResolvedWorktreeIncludedFiles(
        includedRelativePaths,
        from: repoRoot,
        canonicalRepositoryRoot: canonicalRepoRoot,
        to: worktreePath
    )

    return GitWorktreeInfo(
        worktreePath: worktreePath,
        branchName: branchName,
        repositoryRoot: repoRoot
    )
}

/// 副作用: リポジトリルートの `.worktreeinclude` を解釈し、実在かつ `.gitignore` されている未追跡ファイルの相対パス一覧を返す。
nonisolated func resolveWorktreeIncludeFiles(
    in repositoryRoot: String,
    canonicalRepositoryRoot: String? = nil
) async -> [String] {
    let fileManager = FileManager.default
    let repoURL = URL(fileURLWithPath: repositoryRoot)
    let includeURL = repoURL.appendingPathComponent(worktreeIncludeFileName)
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: includeURL.path, isDirectory: &isDirectory),
          !isDirectory.boolValue else {
        return []
    }

    let canonicalRepoRoot = canonicalRepositoryRoot ?? canonicalFilePath(for: repoURL)
    guard isPathWithinDirectory(canonicalFilePath(for: includeURL), directory: canonicalRepoRoot) else {
        worktreeLogger.warning("Skipping .worktreeinclude outside repository root: \(includeURL.path, privacy: .public)")
        return []
    }

    let content: String
    do {
        content = try String(contentsOf: includeURL, encoding: .utf8)
    } catch {
        worktreeLogger.warning("Failed to read .worktreeinclude at \(includeURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return []
    }

    let patterns = parseWorktreeIncludePatterns(content)
    guard !patterns.isEmpty else {
        return []
    }

    let ignoredOutput: ProcessOutput
    do {
        ignoredOutput = try await runGitCommand(
            arguments: ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"],
            workingDirectory: repositoryRoot
        )
    } catch {
        worktreeLogger.warning("Failed to list ignored files for .worktreeinclude: \(error.localizedDescription, privacy: .public)")
        return []
    }
    guard ignoredOutput.status == 0 else {
        worktreeLogger.warning("git ls-files --directory for .worktreeinclude failed (exit \(ignoredOutput.status)): \(ignoredOutput.stderr, privacy: .public)")
        return []
    }

    let candidatePathspecs = collectWorktreeIncludeCandidatePathspecs(
        ignoredEntries: parseGitLsFilesZ(ignoredOutput.stdout),
        patterns: patterns
    )
    guard !candidatePathspecs.isEmpty else {
        return []
    }

    let excludeArgs = ["ls-files", "--others", "--ignored", "-z"] + patterns.map { "--exclude=\($0)" } + ["--"]
    var matchedPaths: [String] = []
    for startIndex in stride(from: 0, to: candidatePathspecs.count, by: worktreeIncludePathspecChunkSize) {
        let endIndex = min(startIndex + worktreeIncludePathspecChunkSize, candidatePathspecs.count)
        let lsOutput: ProcessOutput
        do {
            lsOutput = try await runGitCommand(
                arguments: excludeArgs + candidatePathspecs[startIndex..<endIndex],
                workingDirectory: repositoryRoot
            )
        } catch {
            worktreeLogger.warning("Failed to evaluate .worktreeinclude patterns: \(error.localizedDescription, privacy: .public)")
            return []
        }
        guard lsOutput.status == 0 else {
            worktreeLogger.warning("git ls-files for .worktreeinclude failed (exit \(lsOutput.status)): \(lsOutput.stderr, privacy: .public)")
            return []
        }
        matchedPaths.append(contentsOf: parseGitLsFilesZ(lsOutput.stdout).filter(isSafeWorktreeIncludeRelativePath))
    }

    return matchedPaths
}

/// 副作用: `.worktreeinclude` に一致する ignored ファイルを安全に新規 worktree へコピーする。
nonisolated func copyWorktreeIncludedFiles(from repositoryRoot: String, to worktreePath: String) async {
    let repoURL = URL(fileURLWithPath: repositoryRoot)
    let canonicalRepoRoot = canonicalFilePath(for: repoURL)
    let relativePaths = await resolveWorktreeIncludeFiles(
        in: repositoryRoot,
        canonicalRepositoryRoot: canonicalRepoRoot
    )
    copyResolvedWorktreeIncludedFiles(
        relativePaths,
        from: repositoryRoot,
        canonicalRepositoryRoot: canonicalRepoRoot,
        to: worktreePath
    )
}

private nonisolated func copyResolvedWorktreeIncludedFiles(
    _ relativePaths: [String],
    from repositoryRoot: String,
    canonicalRepositoryRoot: String,
    to worktreePath: String
) {
    guard !relativePaths.isEmpty else {
        return
    }

    let repoURL = URL(fileURLWithPath: repositoryRoot)
    let fileManager = FileManager.default
    let worktreeURL = URL(fileURLWithPath: worktreePath)
    let canonicalWorktreeRoot = canonicalFilePath(for: worktreeURL)

    for relativePath in relativePaths {
        let sourceURL = repoURL.appendingPathComponent(relativePath)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            continue
        }

        guard isPathWithinDirectory(canonicalFilePath(for: sourceURL), directory: canonicalRepositoryRoot) else {
            worktreeLogger.warning("Skipping .worktreeinclude entry resolving outside repository: \(relativePath, privacy: .public)")
            continue
        }

        let destinationURL = worktreeURL.appendingPathComponent(relativePath)
        if fileManager.fileExists(atPath: destinationURL.path)
            || (try? fileManager.attributesOfItem(atPath: destinationURL.path)) != nil {
            continue
        }

        do {
            let parentDir = destinationURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

            let resolvedParentPath = canonicalFilePath(for: parentDir)
            guard resolvedParentPath == canonicalWorktreeRoot
                    || isPathWithinDirectory(resolvedParentPath, directory: canonicalWorktreeRoot) else {
                worktreeLogger.warning("Skipping .worktreeinclude copy outside worktree destination: \(relativePath, privacy: .public)")
                continue
            }

            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            worktreeLogger.warning("Failed to copy .worktreeinclude file \(relativePath, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

nonisolated func removeGitWorktreeIfClean(
    at worktreePath: String,
    baseDirectory: String = defaultWorktreesBaseDirectory()
) async {
    guard isManagedWorktreePath(worktreePath, baseDirectory: baseDirectory),
          FileManager.default.fileExists(atPath: worktreePath) else {
        return
    }

    let inspection = await inspectGitWorkspace(at: worktreePath)
    guard inspection.isLinkedWorktree, let mainRepoRoot = inspection.mainRepositoryRoot else {
        return
    }

    _ = await removeLinkedWorktree(
        at: worktreePath,
        mainRepositoryRoot: mainRepoRoot,
        branchName: inspection.currentBranch,
        force: false
    )
}

private nonisolated func removeLinkedWorktree(
    at worktreePath: String,
    mainRepositoryRoot: String,
    branchName: String?,
    force: Bool
) async -> Bool {
    let primaryArgs = force
        ? ["worktree", "remove", "--force", worktreePath]
        : ["worktree", "remove", worktreePath]
    var removeResult = try? await runGitCommand(arguments: primaryArgs, workingDirectory: mainRepositoryRoot)
    if removeResult?.status != 0 && force {
        removeResult = try? await runGitCommand(
            arguments: ["worktree", "remove", "--force", "--force", worktreePath],
            workingDirectory: mainRepositoryRoot
        )
    }
    guard removeResult?.status == 0 else {
        return false
    }

    if let branchName, branchName.hasPrefix("hypergravity/") {
        _ = try? await runGitCommand(
            arguments: ["branch", force ? "-D" : "-d", branchName],
            workingDirectory: mainRepositoryRoot
        )
    }
    return true
}

// MARK: - Unused Worktree Cleanup

nonisolated enum UnusedWorktreeReason: Equatable, Sendable {
    case archivedSession
    case orphaned
}

nonisolated enum ManagedWorktreeStatus: Equatable, Sendable {
    case clean
    case dirty
    case invalid

    var requiresForceRemoval: Bool {
        self != .clean
    }
}

nonisolated struct ManagedWorktreeCandidate: Identifiable, Equatable, Sendable {
    let path: String
    let repositorySlug: String
    let worktreeName: String
    let branchName: String?
    let mainRepositoryRoot: String?
    let status: ManagedWorktreeStatus
    let reason: UnusedWorktreeReason
    let sizeBytes: Int64

    var id: String { path }
}

nonisolated struct WorktreeRemovalSummary: Equatable, Sendable {
    let removedCount: Int
    let removedBytes: Int64
    let skippedDirtyCount: Int
    let failedCount: Int
}

nonisolated func isGitWorktreeStatusOutputDirty(_ statusPorcelainOutput: String) -> Bool {
    !statusPorcelainOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

/// `du -sk <path>` の標準出力からバイト数（1024 バイト単位 × ブロック数）を抽出する純粋関数。
nonisolated func parseDuKilobytesOutput(_ stdout: String) -> Int64? {
    let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first,
          let kilobytes = Int64(firstToken),
          kilobytes >= 0 else {
        return nil
    }
    let (bytes, overflow) = kilobytes.multipliedReportingOverflow(by: 1024)
    return overflow ? Int64.max : bytes
}

/// バイト数を UI 表示用のファイルサイズ表記（例: `24.3 GB`）に整形する純粋関数。
nonisolated func formatStorageByteCount(_ bytes: Int64) -> String {
    guard bytes > 0 else { return "0 B" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// 副作用: `/usr/bin/du -sk` でディレクトリのディスク使用量（バイト）を計測する。
nonisolated func measureDirectoryDiskUsageBytes(at path: String) async -> Int64 {
    guard FileManager.default.fileExists(atPath: path) else { return 0 }
    guard let output = try? await runProcess(
        executablePath: "/usr/bin/du",
        arguments: ["-sk", path]
    ), output.status == 0 else {
        return 0
    }
    return parseDuKilobytesOutput(output.stdout) ?? 0
}

/// 管理対象ワークツリーパスのうち、アクティブなセッションから参照されていないものを抽出し理由を付与する。
nonisolated func filterUnusedManagedWorktreePaths(
    managedPaths: [String],
    activeSessionCwds: [String],
    archivedSessionCwds: [String],
    baseDirectory: String
) -> [(path: String, reason: UnusedWorktreeReason)] {
    func canonicalizeCwds(_ cwds: [String]) -> [String] {
        cwds.filter { !$0.isEmpty }
            .map { canonicalFilePath(for: URL(fileURLWithPath: $0)) }
    }

    let canonicalBase = canonicalFilePath(for: URL(fileURLWithPath: baseDirectory))
    let normalizedActiveCwds = canonicalizeCwds(activeSessionCwds)
    let normalizedArchivedCwds = canonicalizeCwds(archivedSessionCwds)

    var results: [(path: String, reason: UnusedWorktreeReason)] = []
    var seen: Set<String> = []

    for rawPath in managedPaths {
        let path = canonicalFilePath(for: URL(fileURLWithPath: rawPath))
        guard seen.insert(path).inserted,
              isManagedWorktreePath(path, baseDirectory: canonicalBase) else {
            continue
        }
        let pathPrefix = path == "/" ? "/" : path + "/"
        let matchesPath: (String) -> Bool = { cwd in
            cwd == path || cwd.hasPrefix(pathPrefix)
        }
        if normalizedActiveCwds.contains(where: matchesPath) {
            continue
        }
        let reason: UnusedWorktreeReason = normalizedArchivedCwds.contains(where: matchesPath)
            ? .archivedSession
            : .orphaned
        results.append((path: path, reason: reason))
    }

    return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
}

private nonisolated func nonSymlinkSubdirectories(in directoryURL: URL) -> [URL] {
    guard let entries = try? FileManager.default.contentsOfDirectory(
        at: directoryURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
    ) else {
        return []
    }
    return entries.filter { url in
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

/// 副作用: `~/.hypergravity/worktrees/<repoSlug>/<worktreeName>` 配下の実ディレクトリを列挙する。
nonisolated func listManagedWorktreePaths(
    baseDirectory: String = defaultWorktreesBaseDirectory()
) -> [String] {
    let canonicalBase = canonicalFilePath(for: URL(fileURLWithPath: baseDirectory))
    let baseURL = URL(fileURLWithPath: canonicalBase, isDirectory: true)

    var paths: [String] = []
    for repoDir in nonSymlinkSubdirectories(in: baseURL) {
        for worktreeDir in nonSymlinkSubdirectories(in: repoDir) {
            let path = canonicalFilePath(for: worktreeDir)
            if isManagedWorktreePath(path, baseDirectory: canonicalBase) {
                paths.append(path)
            }
        }
    }
    return paths.sorted()
}

private nonisolated func inspectSingleManagedWorktree(
    at path: String,
    reason: UnusedWorktreeReason,
    canonicalBaseDirectory: String
) async -> ManagedWorktreeCandidate {
    let repoSlug = managedWorktreeRepositorySlug(for: path, baseDirectory: canonicalBaseDirectory) ?? ""
    let worktreeName = URL(fileURLWithPath: path).lastPathComponent

    async let inspectionTask = inspectGitWorkspace(at: path)
    async let statusTask = try? runGitCommand(
        arguments: ["status", "--porcelain"],
        workingDirectory: path
    )
    async let sizeBytesTask = measureDirectoryDiskUsageBytes(at: path)

    let inspection = await inspectionTask
    let statusOutput = await statusTask
    let sizeBytes = await sizeBytesTask

    let status: ManagedWorktreeStatus
    if !inspection.isLinkedWorktree || inspection.mainRepositoryRoot == nil {
        status = .invalid
    } else if let statusOutput, statusOutput.status == 0 {
        status = isGitWorktreeStatusOutputDirty(statusOutput.stdout) ? .dirty : .clean
    } else {
        status = .dirty
    }

    return ManagedWorktreeCandidate(
        path: path,
        repositorySlug: repoSlug,
        worktreeName: worktreeName,
        branchName: inspection.currentBranch,
        mainRepositoryRoot: inspection.mainRepositoryRoot,
        status: status,
        reason: reason,
        sizeBytes: sizeBytes
    )
}

/// 副作用: 管理下ワークツリーをスキャンし、アクティブセッションから参照されていない候補とその dirty 状態を返す。
nonisolated func inspectUnusedManagedWorktrees(
    activeSessionCwds: [String],
    archivedSessionCwds: [String],
    baseDirectory: String = defaultWorktreesBaseDirectory()
) async -> [ManagedWorktreeCandidate] {
    let canonicalBase = canonicalFilePath(for: URL(fileURLWithPath: baseDirectory))
    let managedPaths = listManagedWorktreePaths(baseDirectory: canonicalBase)
    let unusedEntries = filterUnusedManagedWorktreePaths(
        managedPaths: managedPaths,
        activeSessionCwds: activeSessionCwds,
        archivedSessionCwds: archivedSessionCwds,
        baseDirectory: canonicalBase
    )
    guard !unusedEntries.isEmpty else { return [] }

    let maxConcurrency = 8
    var results: [ManagedWorktreeCandidate] = []
    results.reserveCapacity(unusedEntries.count)

    await withTaskGroup(of: ManagedWorktreeCandidate.self) { group in
        var inFlight = 0
        for entry in unusedEntries {
            if inFlight >= maxConcurrency, let candidate = await group.next() {
                results.append(candidate)
                inFlight -= 1
            }
            group.addTask {
                await inspectSingleManagedWorktree(
                    at: entry.path,
                    reason: entry.reason,
                    canonicalBaseDirectory: canonicalBase
                )
            }
            inFlight += 1
        }
        for await candidate in group {
            results.append(candidate)
        }
    }

    return results.sorted {
        if $0.sizeBytes != $1.sizeBytes {
            return $0.sizeBytes > $1.sizeBytes
        }
        if $0.repositorySlug != $1.repositorySlug {
            return $0.repositorySlug.localizedStandardCompare($1.repositorySlug) == .orderedAscending
        }
        return $0.worktreeName.localizedStandardCompare($1.worktreeName) == .orderedAscending
    }
}

/// 副作用: 指定された管理下ワークツリーを削除する。`includeDirty == false` のときは clean なもののみ削除する。
nonisolated func removeManagedWorktrees(
    _ candidates: [ManagedWorktreeCandidate],
    includeDirty: Bool,
    baseDirectory: String = defaultWorktreesBaseDirectory()
) async -> WorktreeRemovalSummary {
    let canonicalBase = canonicalFilePath(for: URL(fileURLWithPath: baseDirectory))
    var removedCount = 0
    var removedBytes: Int64 = 0
    var skippedDirtyCount = 0
    var failedCount = 0
    var prunedRepoRoots: Set<String> = []

    for candidate in candidates {
        let canonicalCandidatePath = canonicalFilePath(for: URL(fileURLWithPath: candidate.path))
        guard isManagedWorktreePath(canonicalCandidatePath, baseDirectory: canonicalBase) else {
            failedCount += 1
            continue
        }
        if candidate.status.requiresForceRemoval && !includeDirty {
            skippedDirtyCount += 1
            continue
        }
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            continue
        }

        if candidate.status == .invalid {
            do {
                try FileManager.default.removeItem(atPath: candidate.path)
                removedCount += 1
                removedBytes += candidate.sizeBytes
            } catch {
                worktreeLogger.warning("Failed to remove invalid worktree \(candidate.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                failedCount += 1
            }
            continue
        }

        guard let mainRepoRoot = candidate.mainRepositoryRoot else {
            failedCount += 1
            continue
        }

        let forceRemove = includeDirty && candidate.status.requiresForceRemoval
        let removed = await removeLinkedWorktree(
            at: candidate.path,
            mainRepositoryRoot: mainRepoRoot,
            branchName: candidate.branchName,
            force: forceRemove
        )
        if removed {
            removedCount += 1
            removedBytes += candidate.sizeBytes
            prunedRepoRoots.insert(mainRepoRoot)
        } else {
            failedCount += 1
        }
    }

    for repoRoot in prunedRepoRoots {
        _ = try? await runGitCommand(arguments: ["worktree", "prune"], workingDirectory: repoRoot)
    }

    return WorktreeRemovalSummary(
        removedCount: removedCount,
        removedBytes: removedBytes,
        skippedDirtyCount: skippedDirtyCount,
        failedCount: failedCount
    )
}
