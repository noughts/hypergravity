import Foundation

nonisolated struct GitHubRepositoryRef: Equatable, Hashable, Sendable {
    let host: String
    let owner: String
    let name: String
}

nonisolated struct PullRequestQueryTarget: Equatable, Sendable {
    let cwd: String
    let fallbackBranch: String?
}

nonisolated enum PullRequestStatus: Equatable, Sendable {
    case draft
    case open
    case inMergeQueue(position: Int?)
    case merged
    case closed
}

nonisolated enum PullRequestFetchResult: Equatable, Sendable {
    case found(GitHubPullRequest)
    case notFound
    case failed
}

nonisolated struct PullRequestChecksSummary: Equatable, Sendable {
    let passed: Int
    let failed: Int
    let pending: Int
    let skipped: Int

    var total: Int { passed + failed + pending + skipped }
    var completed: Int { passed + failed + skipped }
    var isPending: Bool { pending > 0 }
}

nonisolated enum PullRequestReviewState: String, Equatable, Sendable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case commented = "COMMENTED"
    case dismissed = "DISMISSED"
}

nonisolated struct PullRequestReviewSummary: Equatable, Sendable {
    let id: String
    let state: PullRequestReviewState
    let authorLogin: String
}

nonisolated enum PullRequestMergeableState: Equatable, Sendable {
    case mergeable
    case conflicting
    case unknown
}

nonisolated struct GitHubPullRequest: Equatable, Sendable {
    let number: Int
    let title: String
    let url: URL
    let status: PullRequestStatus
    let mergeableState: PullRequestMergeableState
    let headRefName: String
    let headRefOid: String?
    let checks: PullRequestChecksSummary?
    let reviews: [PullRequestReviewSummary]
    let unresolvedReviewCommentIds: [String]
    let unaddressedIssueCommentIds: [String]

    init(
        number: Int,
        title: String,
        url: URL,
        status: PullRequestStatus,
        mergeableState: PullRequestMergeableState = .unknown,
        headRefName: String,
        headRefOid: String? = nil,
        checks: PullRequestChecksSummary? = nil,
        reviews: [PullRequestReviewSummary] = [],
        unresolvedReviewCommentIds: [String] = [],
        unaddressedIssueCommentIds: [String] = []
    ) {
        self.number = number
        self.title = title
        self.url = url
        self.status = status
        self.mergeableState = mergeableState
        self.headRefName = headRefName
        self.headRefOid = headRefOid
        self.checks = checks
        self.reviews = reviews
        self.unresolvedReviewCommentIds = unresolvedReviewCommentIds
        self.unaddressedIssueCommentIds = unaddressedIssueCommentIds
    }

    var hasMergeConflict: Bool {
        mergeableState == .conflicting
    }

    var hasPendingChecks: Bool {
        isOpenPullRequestStatus(status) && (checks?.isPending == true)
    }
}

nonisolated func pullRequestPollIntervalSeconds(for pullRequests: [String: GitHubPullRequest]) -> Int {
    let hasPendingChecks = pullRequests.values.contains { $0.hasPendingChecks }
    return hasPendingChecks ? 5 : 15
}

// MARK: - Pure Parsing & Resolution

/// Git リモート URL（HTTPS / SSH / SCP 形式）から GitHub のホスト・オーナー・リポジトリ名を抽出する。
nonisolated func parseGitHubRepositoryRef(fromRemoteURL rawURL: String) -> GitHubRepositoryRef? {
    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let host: String
    let path: String

    if trimmed.contains("://") {
        guard let components = URLComponents(string: trimmed),
              let parsedHost = components.host,
              !parsedHost.isEmpty else {
            return nil
        }
        host = parsedHost
        path = components.path
    } else if let colonIndex = trimmed.firstIndex(of: ":") {
        let hostPart = String(trimmed[..<colonIndex])
        let resolvedHost = hostPart.split(separator: "@").last.map(String.init) ?? hostPart
        guard !resolvedHost.isEmpty, !resolvedHost.contains("/") else { return nil }
        host = resolvedHost
        path = String(trimmed[trimmed.index(after: colonIndex)...])
    } else {
        return nil
    }

    let segments = path
        .split(separator: "/", omittingEmptySubsequences: true)
        .map(String.init)
    guard segments.count >= 2 else { return nil }

    let owner = segments[0]
    var repoName = segments[1]
    if repoName.hasSuffix(".git") {
        repoName.removeLast(4)
    }
    guard !owner.isEmpty, !repoName.isEmpty else { return nil }

    return GitHubRepositoryRef(host: host, owner: owner, name: repoName)
}

nonisolated func resolvePullRequestStatus(
    state: String,
    isDraft: Bool,
    hasMergeQueueEntry: Bool,
    mergeQueuePosition: Int?
) -> PullRequestStatus {
    switch state.uppercased() {
    case "MERGED":
        return .merged
    case "CLOSED":
        return .closed
    default:
        if hasMergeQueueEntry {
            return .inMergeQueue(position: mergeQueuePosition)
        }
        if isDraft {
            return .draft
        }
        return .open
    }
}

nonisolated func resolvePullRequestMergeableState(
    status: PullRequestStatus,
    mergeable: String?
) -> PullRequestMergeableState {
    guard isOpenPullRequestStatus(status) else {
        return .unknown
    }
    switch mergeable?.uppercased() {
    case "MERGEABLE":
        return .mergeable
    case "CONFLICTING":
        return .conflicting
    default:
        return .unknown
    }
}

private nonisolated struct GraphQLPullRequestResponse: Decodable {
    let data: DataNode?

    struct DataNode: Decodable {
        let viewer: ActorNode?
        let repository: RepositoryNode?
    }

    struct ActorNode: Decodable {
        let login: String
    }

    struct RepositoryNode: Decodable {
        let pullRequests: PullRequestConnection?
    }

    struct PullRequestConnection: Decodable {
        let nodes: [PullRequestNode]?
    }

    struct PullRequestNode: Decodable {
        let number: Int
        let title: String
        let url: String
        let state: String
        let isDraft: Bool
        let mergeable: String?
        let headRefName: String
        let headRefOid: String?
        let mergeQueueEntry: MergeQueueEntryNode?
        let commits: CommitConnection?
        let reviews: ReviewConnection?
        let reviewThreads: ReviewThreadConnection?
        let comments: CommentConnection?
    }

    struct ReviewConnection: Decodable {
        let nodes: [ReviewNode]?
    }

    struct ReviewNode: Decodable {
        let id: String
        let state: String
        let author: ActorNode?
    }

    struct ReviewThreadConnection: Decodable {
        let nodes: [ReviewThreadNode]?
    }

    struct ReviewThreadNode: Decodable {
        let isResolved: Bool
        let comments: CommentConnection?
    }

    struct CommentConnection: Decodable {
        let nodes: [CommentNode]?
    }

    struct CommentNode: Decodable {
        let id: String
        let author: ActorNode?
    }

    struct MergeQueueEntryNode: Decodable {
        let state: String?
        let position: Int?
    }

    struct CommitConnection: Decodable {
        let nodes: [PullRequestCommitNode]?
    }

    struct PullRequestCommitNode: Decodable {
        let commit: CommitNode?
    }

    struct CommitNode: Decodable {
        let statusCheckRollup: StatusCheckRollupNode?
    }

    struct StatusCheckRollupNode: Decodable {
        let contexts: StatusCheckContextsNode?
    }

    struct StatusCheckContextsNode: Decodable {
        let checkRunCountsByState: [StateCountNode]?
        let statusContextCountsByState: [StateCountNode]?
    }

    struct StateCountNode: Decodable {
        let state: String
        let count: Int
    }
}

private nonisolated struct BatchGraphQLPullRequestResponse: Decodable {
    let data: DataNode?

    struct DataNode: Decodable {
        let viewer: GraphQLPullRequestResponse.ActorNode?
        let repository: [String: GraphQLPullRequestResponse.PullRequestConnection?]?
    }
}

private nonisolated func parseChecksSummary(
    from commits: GraphQLPullRequestResponse.CommitConnection?
) -> PullRequestChecksSummary? {
    guard let contexts = commits?.nodes?.last?.commit?.statusCheckRollup?.contexts else {
        return nil
    }

    var passed = 0
    var failed = 0
    var pending = 0
    var skipped = 0

    for item in contexts.checkRunCountsByState ?? [] where item.count > 0 {
        switch item.state.uppercased() {
        case "SUCCESS", "NEUTRAL", "COMPLETED":
            passed += item.count
        case "FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "CANCELLED":
            failed += item.count
        case "IN_PROGRESS", "QUEUED", "PENDING", "WAITING":
            pending += item.count
        case "SKIPPED", "STALE":
            skipped += item.count
        default:
            pending += item.count
        }
    }

    for item in contexts.statusContextCountsByState ?? [] where item.count > 0 {
        switch item.state.uppercased() {
        case "SUCCESS":
            passed += item.count
        case "FAILURE", "ERROR":
            failed += item.count
        case "PENDING", "EXPECTED":
            pending += item.count
        default:
            pending += item.count
        }
    }

    let summary = PullRequestChecksSummary(
        passed: passed,
        failed: failed,
        pending: pending,
        skipped: skipped
    )
    return summary.total > 0 ? summary : nil
}

private nonisolated func isSameGitHubActor(_ lhs: String?, _ rhs: String) -> Bool {
    guard let lhs, !lhs.isEmpty else { return false }
    return lhs.caseInsensitiveCompare(rhs) == .orderedSame
}

/// 他者（viewer 以外）による確定済みレビュー（APPROVED / CHANGES_REQUESTED / COMMENTED / DISMISSED）を抽出する。
private nonisolated func parsePullRequestReviews(
    from reviews: GraphQLPullRequestResponse.ReviewConnection?,
    viewerLogin: String?
) -> [PullRequestReviewSummary] {
    guard let viewerLogin, !viewerLogin.isEmpty,
          let nodes = reviews?.nodes else {
        return []
    }

    var summaries: [PullRequestReviewSummary] = []
    var seen = Set<String>()
    for node in nodes {
        guard !node.id.isEmpty,
              let authorLogin = node.author?.login,
              !authorLogin.isEmpty,
              !isSameGitHubActor(authorLogin, viewerLogin),
              let state = PullRequestReviewState(rawValue: node.state.uppercased()),
              seen.insert(node.id).inserted else {
            continue
        }
        summaries.append(
            PullRequestReviewSummary(
                id: node.id,
                state: state,
                authorLogin: authorLogin
            )
        )
    }
    return summaries
}

/// 未解決のレビュースレッドのうち、最新コメントが自分（viewer）以外であるものの最新コメント ID を抽出する。
private nonisolated func parseUnresolvedReviewCommentIds(
    from reviewThreads: GraphQLPullRequestResponse.ReviewThreadConnection?,
    viewerLogin: String?
) -> [String] {
    guard let viewerLogin, !viewerLogin.isEmpty,
          let threads = reviewThreads?.nodes else {
        return []
    }

    var ids: [String] = []
    var seen = Set<String>()
    for thread in threads where !thread.isResolved {
        guard let lastComment = thread.comments?.nodes?.last,
              !lastComment.id.isEmpty,
              !isSameGitHubActor(lastComment.author?.login, viewerLogin),
              seen.insert(lastComment.id).inserted else {
            continue
        }
        ids.append(lastComment.id)
    }
    return ids
}

/// 通常の PR コメントのうち、自分（viewer）の最新コメントより後に投稿された他者コメントの ID を抽出する。
private nonisolated func parseUnaddressedIssueCommentIds(
    from comments: GraphQLPullRequestResponse.CommentConnection?,
    viewerLogin: String?
) -> [String] {
    guard let viewerLogin, !viewerLogin.isEmpty,
          let nodes = comments?.nodes, !nodes.isEmpty else {
        return []
    }

    var trailingOtherIds: [String] = []
    var seen = Set<String>()
    for comment in nodes.reversed() {
        if isSameGitHubActor(comment.author?.login, viewerLogin) {
            break
        }
        guard !comment.id.isEmpty, seen.insert(comment.id).inserted else { continue }
        trailingOtherIds.append(comment.id)
    }
    return trailingOtherIds.reversed()
}

private nonisolated func selectRepresentativePullRequest(
    from nodes: [GraphQLPullRequestResponse.PullRequestNode],
    viewerLogin: String? = nil
) -> GitHubPullRequest? {
    let candidates: [(node: GraphQLPullRequestResponse.PullRequestNode, url: URL, status: PullRequestStatus)] = nodes.compactMap { node in
        guard let url = URL(string: node.url) else { return nil }
        let status = resolvePullRequestStatus(
            state: node.state,
            isDraft: node.isDraft,
            hasMergeQueueEntry: node.mergeQueueEntry != nil,
            mergeQueuePosition: node.mergeQueueEntry?.position
        )
        return (node, url, status)
    }

    guard let selected = candidates.first(where: { isOpenPullRequestStatus($0.status) })
        ?? candidates.first(where: { $0.status == .merged })
        ?? candidates.first else {
        return nil
    }

    return GitHubPullRequest(
        number: selected.node.number,
        title: selected.node.title,
        url: selected.url,
        status: selected.status,
        mergeableState: resolvePullRequestMergeableState(
            status: selected.status,
            mergeable: selected.node.mergeable
        ),
        headRefName: selected.node.headRefName,
        headRefOid: selected.node.headRefOid,
        checks: parseChecksSummary(from: selected.node.commits),
        reviews: parsePullRequestReviews(
            from: selected.node.reviews,
            viewerLogin: viewerLogin
        ),
        unresolvedReviewCommentIds: parseUnresolvedReviewCommentIds(
            from: selected.node.reviewThreads,
            viewerLogin: viewerLogin
        ),
        unaddressedIssueCommentIds: parseUnaddressedIssueCommentIds(
            from: selected.node.comments,
            viewerLogin: viewerLogin
        )
    )
}

/// GraphQL の `pullRequests` 応答を解析し、PR あり・PR なし・取得失敗を区別して返す。
/// 優先順: OPEN（ドラフト・マージキュー含む） > MERGED > CLOSED（同区分内は updatedAt 降順で先頭）。
nonisolated func parsePullRequestGraphQLResponse(_ data: Data) -> PullRequestFetchResult {
    guard let decoded = try? JSONDecoder().decode(GraphQLPullRequestResponse.self, from: data),
          let nodes = decoded.data?.repository?.pullRequests?.nodes else {
        return .failed
    }
    if let pr = selectRepresentativePullRequest(from: nodes, viewerLogin: decoded.data?.viewer?.login) {
        return .found(pr)
    }
    return .notFound
}

nonisolated struct BatchPullRequestGraphQLQuery: Equatable, Sendable {
    let query: String
    let variables: [(name: String, value: String)]
    let branchByAlias: [String: String]

    static func == (lhs: BatchPullRequestGraphQLQuery, rhs: BatchPullRequestGraphQLQuery) -> Bool {
        lhs.query == rhs.query
            && lhs.branchByAlias == rhs.branchByAlias
            && lhs.variables.count == rhs.variables.count
            && zip(lhs.variables, rhs.variables).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }
}

private nonisolated let pullRequestNodeGraphQLFields = """
number
title
url
state
isDraft
mergeable
headRefName
headRefOid
mergeQueueEntry {
  state
  position
}
commits(last: 1) {
  nodes {
    commit {
      statusCheckRollup {
        contexts {
          checkRunCountsByState {
            state
            count
          }
          statusContextCountsByState {
            state
            count
          }
        }
      }
    }
  }
}
reviews(last: 20) {
  nodes {
    id
    state
    author {
      login
    }
  }
}
reviewThreads(first: 20) {
  nodes {
    isResolved
    comments(last: 1) {
      nodes {
        id
        author {
          login
        }
      }
    }
  }
}
comments(last: 10) {
  nodes {
    id
    author {
      login
    }
  }
}
"""

/// 複数ブランチの PR を 1 回の GraphQL リクエストで取得するクエリと変数マップを生成する。
nonisolated func buildBatchPullRequestGraphQLQuery(branches: [String]) -> BatchPullRequestGraphQLQuery? {
    var uniqueBranches: [String] = []
    var seen = Set<String>()
    for branch in branches where !branch.isEmpty && seen.insert(branch).inserted {
        uniqueBranches.append(branch)
    }
    guard !uniqueBranches.isEmpty else { return nil }

    var variableDecls: [String] = ["$owner: String!", "$repo: String!"]
    var fields: [String] = []
    var variables: [(name: String, value: String)] = []
    var branchByAlias: [String: String] = [:]

    for (index, branch) in uniqueBranches.enumerated() {
        let alias = "b\(index)"
        variableDecls.append("$\(alias): String!")
        variables.append((name: alias, value: branch))
        branchByAlias[alias] = branch
        fields.append("""
            \(alias): pullRequests(headRefName: $\(alias), first: 3, orderBy: {field: UPDATED_AT, direction: DESC}) {
              nodes {
                \(pullRequestNodeGraphQLFields)
              }
            }
        """)
    }

    let query = """
    query(\(variableDecls.joined(separator: ", "))) {
      viewer {
        login
      }
      repository(owner: $owner, name: $repo) {
    \(fields.joined(separator: "\n"))
      }
    }
    """

    return BatchPullRequestGraphQLQuery(
        query: query,
        variables: variables,
        branchByAlias: branchByAlias
    )
}

/// バッチ GraphQL 応答を解析し、取得に成功したブランチごとの結果を返す。
/// 応答自体のデコードや `data.repository` の取得に失敗した場合は `nil` を返す。
nonisolated func parseBatchPullRequestGraphQLResponse(
    _ data: Data,
    branchByAlias: [String: String]
) -> [String: PullRequestFetchResult]? {
    guard let decoded = try? JSONDecoder().decode(BatchGraphQLPullRequestResponse.self, from: data),
          let repository = decoded.data?.repository else {
        return nil
    }

    var results: [String: PullRequestFetchResult] = [:]
    let viewerLogin = decoded.data?.viewer?.login
    for (alias, connection) in repository {
        guard let branch = branchByAlias[alias],
              let nodes = connection?.nodes else {
            continue
        }
        if let pr = selectRepresentativePullRequest(from: nodes, viewerLogin: viewerLogin) {
            results[branch] = .found(pr)
        } else {
            results[branch] = .notFound
        }
    }
    return results
}

nonisolated func isOpenPullRequestStatus(_ status: PullRequestStatus) -> Bool {
    switch status {
    case .draft, .open, .inMergeQueue:
        return true
    case .merged, .closed:
        return false
    }
}

nonisolated func findGitHubCLIPath(
    pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"],
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
) -> String? {
    var candidates: [String] = []
    if let pathEnvironment {
        for dir in pathEnvironment.split(separator: ":").map(String.init) where !dir.isEmpty {
            candidates.append(URL(fileURLWithPath: dir).appendingPathComponent("gh").path)
        }
    }
    candidates.append(contentsOf: [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/opt/local/bin/gh",
        "/usr/bin/gh"
    ])

    var seen = Set<String>()
    for path in candidates where seen.insert(path).inserted {
        if isExecutable(path) {
            return path
        }
    }
    return nil
}

private nonisolated func validPullRequestCwds(
    validSessions: [ACPSessionSummary],
    activeSessionCwd: String?
) -> Set<String> {
    var validCwds = Set(
        validSessions
            .map { normalizeWorkspacePath($0.cwd) }
            .filter { !$0.isEmpty }
    )
    if let activeSessionCwd {
        let normalized = normalizeWorkspacePath(activeSessionCwd)
        if !normalized.isEmpty {
            validCwds.insert(normalized)
        }
    }
    return validCwds
}

/// 現在のセッション一覧とアクティブセッションに存在しなくなった cwd の PR 情報だけを取り除く。
nonisolated func prunedPullRequestsByCwd(
    _ pullRequests: [String: GitHubPullRequest],
    validSessions: [ACPSessionSummary],
    activeSessionCwd: String?
) -> [String: GitHubPullRequest] {
    guard !pullRequests.isEmpty else { return pullRequests }
    return mergePullRequestsByCwd(
        existing: pullRequests,
        fetchedByCwd: [:],
        validSessions: validSessions,
        activeSessionCwd: activeSessionCwd
    )
}

/// 既存の PR マップに対し、今回取得に成功した `fetchedByCwd` だけを反映する。
/// `fetchedByCwd` にキーがない、または `.failed` の cwd は既存の PR 情報を維持し、
/// 現在のセッション一覧・アクティブセッションに存在しなくなった古い cwd のみ削除する。
nonisolated func mergePullRequestsByCwd(
    existing: [String: GitHubPullRequest],
    fetchedByCwd: [String: PullRequestFetchResult],
    validSessions: [ACPSessionSummary],
    activeSessionCwd: String?
) -> [String: GitHubPullRequest] {
    let validCwds = validPullRequestCwds(
        validSessions: validSessions,
        activeSessionCwd: activeSessionCwd
    )
    var next = existing.filter { validCwds.contains($0.key) }
    for (cwd, result) in fetchedByCwd where validCwds.contains(cwd) {
        switch result {
        case .found(let pullRequest):
            next[cwd] = pullRequest
        case .notFound:
            next.removeValue(forKey: cwd)
        case .failed:
            break
        }
    }
    return next
}

// MARK: - Side-Effecting GitHub Queries

private nonisolated let pullRequestGraphQLQuery = """
query($owner: String!, $repo: String!, $branch: String!) {
  viewer {
    login
  }
  repository(owner: $owner, name: $repo) {
    pullRequests(headRefName: $branch, first: 3, orderBy: {field: UPDATED_AT, direction: DESC}) {
      nodes {
        \(pullRequestNodeGraphQLFields)
      }
    }
  }
}
"""

/// 副作用: `git remote` から origin（なければ先頭のリモート）の URL を取得する。
nonisolated func inspectGitRemoteURL(at path: String) async -> String? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }

    if let origin = try? await runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["remote", "get-url", "origin"],
        workingDirectory: path
    ), origin.status == 0 {
        let trimmed = origin.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
    }

    guard let remotes = try? await runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["remote"],
        workingDirectory: path
    ), remotes.status == 0,
          let firstRemote = remotes.stdout
            .split(whereSeparator: \.isNewline)
            .map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }),
          let remoteURL = try? await runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["remote", "get-url", firstRemote],
            workingDirectory: path
          ), remoteURL.status == 0 else {
        return nil
    }

    let trimmed = remoteURL.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// 副作用: ローカルの現在ブランチとリモート URL を参照し、GitHub 上の最新 PR 情報を `gh api graphql` で取得する。
nonisolated func fetchGitHubPullRequest(
    at cwd: String,
    fallbackBranch: String? = nil
) async -> PullRequestFetchResult {
    guard FileManager.default.fileExists(atPath: cwd) else {
        return .notFound
    }
    guard let ghPath = findGitHubCLIPath() else {
        return .failed
    }

    let inspection = await inspectGitWorkspace(at: cwd)
    guard let branch = inspection.currentBranch ?? fallbackBranch,
          !branch.isEmpty else {
        return .failed
    }

    guard let remoteURL = await inspectGitRemoteURL(at: cwd),
          let repoRef = parseGitHubRepositoryRef(fromRemoteURL: remoteURL) else {
        return .failed
    }

    guard let output = try? await runProcess(
        executablePath: ghPath,
        arguments: [
            "api", "graphql",
            "--hostname", repoRef.host,
            "-f", "query=\(pullRequestGraphQLQuery)",
            "-f", "owner=\(repoRef.owner)",
            "-f", "repo=\(repoRef.name)",
            "-f", "branch=\(branch)"
        ],
        workingDirectory: cwd
    ), output.status == 0,
          let data = output.stdout.data(using: .utf8) else {
        return .failed
    }

    return parsePullRequestGraphQLResponse(data)
}

private nonisolated let batchPullRequestChunkSize = 10

/// 副作用: 複数ワークスペースの現在ブランチとリモート URL を参照し、
/// 同一リポジトリのブランチをまとめて `gh api graphql` で PR 状態を一括取得する。
/// 戻り値のキーは `normalizeWorkspacePath(cwd)`。取得に成功した cwd のみ `.found` / `.notFound` を含める。
nonisolated func fetchGitHubPullRequests(
    for targets: [PullRequestQueryTarget]
) async -> [String: PullRequestFetchResult] {
    guard let ghPath = findGitHubCLIPath(), !targets.isEmpty else {
        return [:]
    }

    var fallbackByCwd: [String: String?] = [:]
    var uniqueCwds: [String] = []
    for target in targets {
        let normalized = normalizeWorkspacePath(target.cwd)
        guard !normalized.isEmpty else { continue }
        if fallbackByCwd[normalized] == nil {
            uniqueCwds.append(normalized)
            fallbackByCwd[normalized] = target.fallbackBranch
        } else if fallbackByCwd[normalized] == .some(nil), let fallback = target.fallbackBranch, !fallback.isEmpty {
            fallbackByCwd[normalized] = fallback
        }
    }
    guard !uniqueCwds.isEmpty else { return [:] }

    struct ResolvedTarget: Sendable {
        let cwd: String
        let repo: GitHubRepositoryRef
        let branch: String
    }

    enum TargetInspectionOutcome: Sendable {
        case resolved(ResolvedTarget)
        case missingDirectory(String)
        case skipped
    }

    let outcomes: [TargetInspectionOutcome] = await withTaskGroup(of: TargetInspectionOutcome.self) { group in
        for cwd in uniqueCwds {
            let fallbackBranch = fallbackByCwd[cwd] ?? nil
            group.addTask {
                guard FileManager.default.fileExists(atPath: cwd) else {
                    return .missingDirectory(cwd)
                }
                let inspection = await inspectGitWorkspace(at: cwd)
                guard let branch = inspection.currentBranch ?? fallbackBranch,
                      !branch.isEmpty,
                      let remoteURL = await inspectGitRemoteURL(at: cwd),
                      let repoRef = parseGitHubRepositoryRef(fromRemoteURL: remoteURL) else {
                    return .skipped
                }
                return .resolved(ResolvedTarget(cwd: cwd, repo: repoRef, branch: branch))
            }
        }
        var items: [TargetInspectionOutcome] = []
        for await item in group {
            items.append(item)
        }
        return items
    }

    var results: [String: PullRequestFetchResult] = [:]
    var resolvedTargets: [ResolvedTarget] = []
    for outcome in outcomes {
        switch outcome {
        case .resolved(let target):
            resolvedTargets.append(target)
        case .missingDirectory(let cwd):
            results[cwd] = .notFound
        case .skipped:
            break
        }
    }
    guard !resolvedTargets.isEmpty else { return results }

    var targetsByRepo: [GitHubRepositoryRef: [ResolvedTarget]] = [:]
    for target in resolvedTargets {
        targetsByRepo[target.repo, default: []].append(target)
    }

    var prByRepoAndBranch: [GitHubRepositoryRef: [String: PullRequestFetchResult]] = [:]
    await withTaskGroup(of: (GitHubRepositoryRef, [String: PullRequestFetchResult]?).self) { group in
        for (repo, repoTargets) in targetsByRepo {
            let workingDirectory = repoTargets[0].cwd
            var uniqueBranches: [String] = []
            var seenBranches = Set<String>()
            for target in repoTargets where seenBranches.insert(target.branch).inserted {
                uniqueBranches.append(target.branch)
            }

            for start in stride(from: 0, to: uniqueBranches.count, by: batchPullRequestChunkSize) {
                let end = min(start + batchPullRequestChunkSize, uniqueBranches.count)
                let chunk = Array(uniqueBranches[start..<end])
                group.addTask {
                    guard let batch = buildBatchPullRequestGraphQLQuery(branches: chunk) else {
                        return (repo, nil)
                    }
                    var arguments = [
                        "api", "graphql",
                        "--hostname", repo.host,
                        "-f", "query=\(batch.query)",
                        "-f", "owner=\(repo.owner)",
                        "-f", "repo=\(repo.name)"
                    ]
                    for variable in batch.variables {
                        arguments.append(contentsOf: ["-f", "\(variable.name)=\(variable.value)"])
                    }
                    guard let output = try? await runProcess(
                        executablePath: ghPath,
                        arguments: arguments,
                        workingDirectory: workingDirectory
                    ), output.status == 0,
                          let data = output.stdout.data(using: .utf8) else {
                        return (repo, nil)
                    }
                    let parsed = parseBatchPullRequestGraphQLResponse(data, branchByAlias: batch.branchByAlias)
                    return (repo, parsed)
                }
            }
        }

        for await (repo, chunkResults) in group {
            guard let chunkResults else { continue }
            var existing = prByRepoAndBranch[repo] ?? [:]
            for (branch, result) in chunkResults {
                existing[branch] = result
            }
            prByRepoAndBranch[repo] = existing
        }
    }

    for target in resolvedTargets {
        if let result = prByRepoAndBranch[target.repo]?[target.branch] {
            results[target.cwd] = result
        }
    }
    return results
}
