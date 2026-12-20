import Foundation

nonisolated struct GitHubRepositoryRef: Equatable, Hashable, Sendable {
    let host: String
    let owner: String
    let name: String

    init(host: String, owner: String, name: String) {
        self.host = host.lowercased()
        self.owner = owner.lowercased()
        self.name = name.lowercased()
    }
}

nonisolated struct GitHubPullRequestRef: Equatable, Hashable, Sendable {
    let repository: GitHubRepositoryRef
    let number: Int

    var identityKey: String {
        "\(repository.host)/\(repository.owner)/\(repository.name)#\(number)"
    }
}

nonisolated struct PullRequestQueryTarget: Equatable, Sendable {
    let cwd: String
    let fallbackBranch: String?
}

nonisolated struct GitHubRemoteInfo: Equatable, Sendable {
    let primaryRemote: GitHubRepositoryRef?
    let repositories: Set<GitHubRepositoryRef>
}

nonisolated struct InspectedPullRequestTarget: Equatable, Sendable {
    let cwd: String
    let repo: GitHubRepositoryRef
    let branch: String
}

nonisolated struct PullRequestWorkspaceInspection: Equatable, Sendable {
    let targets: [InspectedPullRequestTarget]
    let missingCwds: Set<String>
    let repositoriesByCwd: [String: Set<GitHubRepositoryRef>]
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
    let ref: GitHubPullRequestRef?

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
        self.ref = parseGitHubPullRequestRef(from: url)
    }

    var hasMergeConflict: Bool {
        mergeableState == .conflicting
    }

    var hasPendingChecks: Bool {
        isOpenPullRequestStatus(status) && (checks?.isPending == true)
    }
}

nonisolated func pullRequestPollIntervalSeconds(
    for pullRequests: [String: GitHubPullRequest],
    pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest] = [:]
) -> Int {
    let hasPendingChecks = pullRequests.values.contains { $0.hasPendingChecks }
        || pullRequestsByRef.values.contains { $0.hasPendingChecks }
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

private nonisolated func parseGitRemoteVerboseEntries(
    _ output: String
) -> [(name: String, url: String, isFetch: Bool)] {
    var entries: [(name: String, url: String, isFetch: Bool)] = []
    for rawLine in output.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tabIndex = line.firstIndex(of: "\t") else { continue }
        let name = String(line[..<tabIndex]).trimmingCharacters(in: .whitespaces)
        var rest = String(line[line.index(after: tabIndex)...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !rest.isEmpty else { continue }

        let isFetch: Bool
        if rest.hasSuffix(" (fetch)") {
            rest.removeLast(" (fetch)".count)
            isFetch = true
        } else if rest.hasSuffix(" (push)") {
            rest.removeLast(" (push)".count)
            isFetch = false
        } else {
            isFetch = true
        }

        let url = rest.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { continue }
        entries.append((name: name, url: url, isFetch: isFetch))
    }
    return entries
}

/// `git remote -v` の出力から、プライマリリモート（`origin` の fetch 優先、なければ先頭）と全リモートの GitHub リポジトリ参照集合を 1 パスで導出する。
nonisolated func parseGitHubRemoteInfo(fromRemoteVerboseOutput output: String) -> GitHubRemoteInfo {
    var originFetch: GitHubRepositoryRef?
    var originAny: GitHubRepositoryRef?
    var firstFetch: GitHubRepositoryRef?
    var firstAny: GitHubRepositoryRef?
    var repositories = Set<GitHubRepositoryRef>()

    for entry in parseGitRemoteVerboseEntries(output) {
        guard let repo = parseGitHubRepositoryRef(fromRemoteURL: entry.url) else { continue }
        repositories.insert(repo)
        if entry.name == "origin" {
            if entry.isFetch, originFetch == nil {
                originFetch = repo
            }
            if originAny == nil {
                originAny = repo
            }
        }
        if entry.isFetch, firstFetch == nil {
            firstFetch = repo
        }
        if firstAny == nil {
            firstAny = repo
        }
    }

    let primary = originFetch ?? originAny ?? firstFetch ?? firstAny
    return GitHubRemoteInfo(primaryRemote: primary, repositories: repositories)
}

/// 許可されたリポジトリ集合に含まれる PR 参照だけを返す（`nil` の場合はフィルタしない）。
nonisolated func filterPullRequestRefs(
    _ refs: [GitHubPullRequestRef],
    allowedRepositories: Set<GitHubRepositoryRef>?
) -> [GitHubPullRequestRef] {
    guard let allowedRepositories else { return refs }
    guard !allowedRepositories.isEmpty else { return [] }
    return refs.filter { allowedRepositories.contains($0.repository) }
}

private nonisolated let githubPullRequestURLRegex = try! NSRegularExpression(
    pattern: #"https?://([A-Za-z0-9.-]+\.[A-Za-z]{2,})/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([1-9][0-9]*)(?=$|[/#?]|[^0-9A-Za-z_-])"#
)

/// GitHub PR URL（`https://<host>/<owner>/<repo>/pull/<number>`）から PR 参照を抽出する。
nonisolated func parseGitHubPullRequestRef(from url: URL) -> GitHubPullRequestRef? {
    extractGitHubPullRequestRefs(from: url.absoluteString).first
}

/// 任意のテキストから GitHub PR 参照を出現順に重複排除して抽出する。
nonisolated func extractGitHubPullRequestRefs(from text: String) -> [GitHubPullRequestRef] {
    guard text.utf8.contains("/pull/".utf8) else { return [] }
    let nsText = text as NSString
    let range = NSRange(location: 0, length: nsText.length)
    let matches = githubPullRequestURLRegex.matches(in: text, range: range)
    guard !matches.isEmpty else { return [] }

    var refs: [GitHubPullRequestRef] = []
    var seen = Set<GitHubPullRequestRef>()
    for match in matches {
        guard match.numberOfRanges == 5 else { continue }
        let host = nsText.substring(with: match.range(at: 1))
        let owner = nsText.substring(with: match.range(at: 2))
        let repo = nsText.substring(with: match.range(at: 3))
        let numberText = nsText.substring(with: match.range(at: 4))
        guard !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              let number = Int(numberText), number > 0 else {
            continue
        }
        let ref = GitHubPullRequestRef(
            repository: GitHubRepositoryRef(host: host, owner: owner, name: repo),
            number: number
        )
        if seen.insert(ref).inserted {
            refs.append(ref)
        }
    }
    return refs
}

private nonisolated let pullRequestCreationCommandRegex = try! NSRegularExpression(
    pattern: #"(?:^|[\n;&|(`])\s*(?:[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|'[^']*'|\S*)\s+)*(?:[^\s"'`;&|()]*/)?gh\s+pr\s+create(?=$|\s|["'`;|&)])"#
)

private nonisolated func executedCommandText(from state: ToolCallState) -> String? {
    if let command = commandLine(from: state.rawInput) {
        return command
    }
    return state.title.isEmpty ? nil : state.title
}

private nonisolated func isPullRequestCreationCommand(_ command: String) -> Bool {
    guard command.utf8.contains("gh".utf8),
          command.utf8.contains("pr".utf8),
          command.utf8.contains("create".utf8) else {
        return false
    }
    let range = NSRange(location: 0, length: command.utf16.count)
    return pullRequestCreationCommandRegex.firstMatch(in: command, range: range) != nil
}

/// セッションのタイムラインから、このセッションで実際に作成された GitHub PR 参照を出現順に重複排除して抽出する。
/// 過去の PR を参照・検索・言及しただけのメッセージを誤検出しないよう、完了済みの `execute` ツールで
/// `gh pr create` を実行し、その出力（`outputText`）に返された PR URL のみを対象にする。
nonisolated func extractGitHubPullRequestRefs(from timeline: [TimelineItem]) -> [GitHubPullRequestRef] {
    var refs: [GitHubPullRequestRef] = []
    var seen = Set<GitHubPullRequestRef>()

    for item in timeline {
        guard case .toolCall(let state, _) = item,
              state.kind == "execute",
              state.status == .completed,
              let outputText = state.outputText,
              !outputText.isEmpty,
              let command = executedCommandText(from: state),
              isPullRequestCreationCommand(command) else {
            continue
        }
        for ref in extractGitHubPullRequestRefs(from: outputText) where seen.insert(ref).inserted {
            refs.append(ref)
        }
    }
    return refs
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

private nonisolated struct BatchGraphQLPullRequestByNumberResponse: Decodable {
    let data: DataNode?

    struct DataNode: Decodable {
        let viewer: GraphQLPullRequestResponse.ActorNode?
        let repository: [String: GraphQLPullRequestResponse.PullRequestNode?]?
    }
}

private nonisolated func makeGitHubPullRequest(
    from node: GraphQLPullRequestResponse.PullRequestNode,
    viewerLogin: String? = nil
) -> GitHubPullRequest? {
    guard let url = URL(string: node.url) else { return nil }
    let status = resolvePullRequestStatus(
        state: node.state,
        isDraft: node.isDraft,
        hasMergeQueueEntry: node.mergeQueueEntry != nil,
        mergeQueuePosition: node.mergeQueueEntry?.position
    )
    return GitHubPullRequest(
        number: node.number,
        title: node.title,
        url: url,
        status: status,
        mergeableState: resolvePullRequestMergeableState(
            status: status,
            mergeable: node.mergeable
        ),
        headRefName: node.headRefName,
        headRefOid: node.headRefOid,
        checks: parseChecksSummary(from: node.commits),
        reviews: parsePullRequestReviews(
            from: node.reviews,
            viewerLogin: viewerLogin
        ),
        unresolvedReviewCommentIds: parseUnresolvedReviewCommentIds(
            from: node.reviewThreads,
            viewerLogin: viewerLogin
        ),
        unaddressedIssueCommentIds: parseUnaddressedIssueCommentIds(
            from: node.comments,
            viewerLogin: viewerLogin
        )
    )
}

private nonisolated func selectRepresentativePullRequest(
    from nodes: [GraphQLPullRequestResponse.PullRequestNode],
    viewerLogin: String? = nil
) -> GitHubPullRequest? {
    let candidates = nodes.compactMap { makeGitHubPullRequest(from: $0, viewerLogin: viewerLogin) }

    return candidates.first(where: { isOpenPullRequestStatus($0.status) })
        ?? candidates.first(where: { $0.status == .merged })
        ?? candidates.first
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

nonisolated struct BatchPullRequestNumberGraphQLQuery: Equatable, Sendable {
    nonisolated struct Variable: Equatable, Sendable {
        let name: String
        let value: Int
    }

    let query: String
    let variables: [Variable]
    let numberByAlias: [String: Int]
}

/// 同一リポジトリの複数 PR 番号を 1 回の GraphQL リクエストで取得するクエリと変数マップを生成する。
nonisolated func buildBatchPullRequestNumberGraphQLQuery(numbers: [Int]) -> BatchPullRequestNumberGraphQLQuery? {
    var uniqueNumbers: [Int] = []
    var seen = Set<Int>()
    for number in numbers where number > 0 && seen.insert(number).inserted {
        uniqueNumbers.append(number)
    }
    guard !uniqueNumbers.isEmpty else { return nil }

    var variableDecls: [String] = ["$owner: String!", "$repo: String!"]
    var fields: [String] = []
    var variables: [BatchPullRequestNumberGraphQLQuery.Variable] = []
    var numberByAlias: [String: Int] = [:]

    for (index, number) in uniqueNumbers.enumerated() {
        let alias = "p\(index)"
        variableDecls.append("$\(alias): Int!")
        variables.append(.init(name: alias, value: number))
        numberByAlias[alias] = number
        fields.append("""
            \(alias): pullRequest(number: $\(alias)) {
              \(pullRequestNodeGraphQLFields)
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

    return BatchPullRequestNumberGraphQLQuery(
        query: query,
        variables: variables,
        numberByAlias: numberByAlias
    )
}

/// PR 番号バッチ GraphQL 応答を解析し、取得に成功した番号ごとの結果を返す。
/// 応答自体のデコードや `data.repository` の取得に失敗した場合は `nil` を返す。
nonisolated func parseBatchPullRequestNumberGraphQLResponse(
    _ data: Data,
    numberByAlias: [String: Int]
) -> [Int: PullRequestFetchResult]? {
    guard let decoded = try? JSONDecoder().decode(BatchGraphQLPullRequestByNumberResponse.self, from: data),
          let repository = decoded.data?.repository else {
        return nil
    }

    var results: [Int: PullRequestFetchResult] = [:]
    let viewerLogin = decoded.data?.viewer?.login
    for (alias, number) in numberByAlias {
        guard let nodeOrNil = repository[alias] else {
            continue
        }
        if let node = nodeOrNil, let pr = makeGitHubPullRequest(from: node, viewerLogin: viewerLogin) {
            results[number] = .found(pr)
        } else {
            results[number] = .notFound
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

/// 現在のロード済みセッションから参照されなくなった PR 参照のエントリだけを取り除く。
nonisolated func prunedPullRequestsByRef(
    _ pullRequests: [GitHubPullRequestRef: GitHubPullRequest],
    validRefs: Set<GitHubPullRequestRef>
) -> [GitHubPullRequestRef: GitHubPullRequest] {
    guard !pullRequests.isEmpty else { return pullRequests }
    return pullRequests.filter { validRefs.contains($0.key) }
}

/// 既存の PR 参照マップに対し、今回取得に成功した `fetchedByRef` だけを反映する。
/// `fetchedByRef` にキーがない、または `.failed` の参照は既存の PR 情報を維持する。
nonisolated func mergePullRequestsByRef(
    existing: [GitHubPullRequestRef: GitHubPullRequest],
    fetchedByRef: [GitHubPullRequestRef: PullRequestFetchResult],
    validRefs: Set<GitHubPullRequestRef>
) -> [GitHubPullRequestRef: GitHubPullRequest] {
    var next = existing.filter { validRefs.contains($0.key) }
    for (ref, result) in fetchedByRef where validRefs.contains(ref) {
        switch result {
        case .found(let pullRequest):
            next[ref] = pullRequest
        case .notFound:
            next.removeValue(forKey: ref)
        case .failed:
            break
        }
    }
    return next
}

/// 現在のセッション一覧とアクティブセッションに存在しなくなった cwd のリモート情報だけを取り除く。
nonisolated func prunedRepositoriesByCwd(
    _ repositories: [String: Set<GitHubRepositoryRef>],
    validSessions: [ACPSessionSummary],
    activeSessionCwd: String?
) -> [String: Set<GitHubRepositoryRef>] {
    guard !repositories.isEmpty else { return repositories }
    return mergeRepositoriesByCwd(
        existing: repositories,
        fetched: [:],
        validSessions: validSessions,
        activeSessionCwd: activeSessionCwd
    )
}

/// 既存のリモート情報マップに対し、今回取得した `fetched` を反映しつつ不要な cwd を削除する。
nonisolated func mergeRepositoriesByCwd(
    existing: [String: Set<GitHubRepositoryRef>],
    fetched: [String: Set<GitHubRepositoryRef>],
    validSessions: [ACPSessionSummary],
    activeSessionCwd: String?
) -> [String: Set<GitHubRepositoryRef>] {
    let validCwds = validPullRequestCwds(
        validSessions: validSessions,
        activeSessionCwd: activeSessionCwd
    )
    var next = existing.filter { validCwds.contains($0.key) }
    for (cwd, repos) in fetched where validCwds.contains(cwd) {
        next[cwd] = repos
    }
    return next
}

/// セッションに紐づく PR 一覧を、現在ブランチの PR とこのセッションで作成された PR 参照から導出する。
/// `allowedRepositories` が指定されている場合は、そのリポジトリ群に含まれるタイムライン PR のみを採用する。
/// 現在ブランチの PR を先頭に置き、残りはオープン系を優先しつつ新しく作成された順に並べる。
nonisolated func resolvedPullRequests(
    for session: SessionState,
    pullRequestsByCwd: [String: GitHubPullRequest],
    pullRequestsByRef: [GitHubPullRequestRef: GitHubPullRequest],
    timelineRefs: [GitHubPullRequestRef]? = nil,
    allowedRepositories: Set<GitHubRepositoryRef>? = nil
) -> [GitHubPullRequest] {
    var result: [GitHubPullRequest] = []
    var seenRefs = Set<GitHubPullRequestRef>()
    var seenURLs = Set<URL>()

    func markSeen(_ pr: GitHubPullRequest) -> Bool {
        if let ref = pr.ref {
            guard seenRefs.insert(ref).inserted else { return false }
            seenURLs.insert(pr.url)
            return true
        }
        return seenURLs.insert(pr.url).inserted
    }

    let normalizedCwd = normalizeWorkspacePath(session.cwd)
    if !normalizedCwd.isEmpty, let cwdPR = pullRequestsByCwd[normalizedCwd], markSeen(cwdPR) {
        result.append(cwdPR)
    }

    let resolvedRefs = filterPullRequestRefs(
        timelineRefs ?? extractGitHubPullRequestRefs(from: session.timeline),
        allowedRepositories: allowedRepositories
    )
    var openTimelinePRs: [GitHubPullRequest] = []
    var closedTimelinePRs: [GitHubPullRequest] = []
    for ref in resolvedRefs.reversed() {
        guard let pr = pullRequestsByRef[ref], markSeen(pr) else { continue }
        if isOpenPullRequestStatus(pr.status) {
            openTimelinePRs.append(pr)
        } else {
            closedTimelinePRs.append(pr)
        }
    }

    result.append(contentsOf: openTimelinePRs)
    result.append(contentsOf: closedTimelinePRs)
    return result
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

/// 副作用: `git remote -v` からプライマリリモートと全リモートの GitHub リポジトリ参照集合を取得する。
/// ディレクトリが存在しない・git リポジトリでない・リモートがない場合は空の結果を返す。
nonisolated func inspectGitHubRemoteInfo(at path: String) async -> GitHubRemoteInfo {
    guard FileManager.default.fileExists(atPath: path),
          let output = try? await runProcess(
              executablePath: "/usr/bin/git",
              arguments: ["remote", "-v"],
              workingDirectory: path
          ), output.status == 0 else {
        return GitHubRemoteInfo(primaryRemote: nil, repositories: [])
    }

    return parseGitHubRemoteInfo(fromRemoteVerboseOutput: output.stdout)
}

/// 副作用: ローカルの現在ブランチとリモート URL を参照し、GitHub 上の最新 PR 情報を `gh api graphql` で取得する。
/// `resolvedBranch` / `primaryRemote` が指定された場合は該当のローカル `git` 検査を省略する。
nonisolated func fetchGitHubPullRequest(
    at cwd: String,
    fallbackBranch: String? = nil,
    resolvedBranch: String? = nil,
    primaryRemote: GitHubRepositoryRef? = nil
) async -> PullRequestFetchResult {
    guard FileManager.default.fileExists(atPath: cwd) else {
        return .notFound
    }
    guard let ghPath = findGitHubCLIPath() else {
        return .failed
    }

    let branch: String?
    if let resolvedBranch {
        branch = resolvedBranch
    } else {
        let inspection = await inspectGitWorkspace(at: cwd)
        branch = inspection.currentBranch ?? fallbackBranch
    }
    guard let branch, !branch.isEmpty else {
        return .failed
    }

    let resolvedRemote: GitHubRepositoryRef?
    if let primaryRemote {
        resolvedRemote = primaryRemote
    } else {
        resolvedRemote = await inspectGitHubRemoteInfo(at: cwd).primaryRemote
    }
    guard let repoRef = resolvedRemote else {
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

/// 副作用: 複数ワークスペースのローカルリモート情報（および `inspectBranches` が真なら現在ブランチ）を並列取得する。
nonisolated func inspectPullRequestWorkspaces(
    for targets: [PullRequestQueryTarget],
    inspectBranches: Bool
) async -> PullRequestWorkspaceInspection {
    guard !targets.isEmpty else {
        return PullRequestWorkspaceInspection(targets: [], missingCwds: [], repositoriesByCwd: [:])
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
    guard !uniqueCwds.isEmpty else {
        return PullRequestWorkspaceInspection(targets: [], missingCwds: [], repositoriesByCwd: [:])
    }

    enum TargetInspectionOutcome: Sendable {
        case resolved(InspectedPullRequestTarget, repositories: Set<GitHubRepositoryRef>)
        case missingDirectory(String)
        case skipped(cwd: String, repositories: Set<GitHubRepositoryRef>)
    }

    let outcomes: [TargetInspectionOutcome] = await withTaskGroup(of: TargetInspectionOutcome.self) { group in
        for cwd in uniqueCwds {
            let fallbackBranch = fallbackByCwd[cwd] ?? nil
            group.addTask {
                guard FileManager.default.fileExists(atPath: cwd) else {
                    return .missingDirectory(cwd)
                }
                guard inspectBranches else {
                    let remoteInfo = await inspectGitHubRemoteInfo(at: cwd)
                    return .skipped(cwd: cwd, repositories: remoteInfo.repositories)
                }
                async let inspectionTask = inspectGitWorkspace(at: cwd)
                async let remoteInfoTask = inspectGitHubRemoteInfo(at: cwd)
                let (inspection, remoteInfo) = await (inspectionTask, remoteInfoTask)
                guard let branch = inspection.currentBranch ?? fallbackBranch,
                      !branch.isEmpty,
                      let repoRef = remoteInfo.primaryRemote else {
                    return .skipped(cwd: cwd, repositories: remoteInfo.repositories)
                }
                return .resolved(
                    InspectedPullRequestTarget(cwd: cwd, repo: repoRef, branch: branch),
                    repositories: remoteInfo.repositories
                )
            }
        }
        var items: [TargetInspectionOutcome] = []
        for await item in group {
            items.append(item)
        }
        return items
    }

    var resolvedTargets: [InspectedPullRequestTarget] = []
    var missingCwds = Set<String>()
    var repositoriesByCwd: [String: Set<GitHubRepositoryRef>] = [:]
    for outcome in outcomes {
        switch outcome {
        case .resolved(let target, let repositories):
            resolvedTargets.append(target)
            repositoriesByCwd[target.cwd] = repositories
        case .missingDirectory(let cwd):
            missingCwds.insert(cwd)
            repositoriesByCwd[cwd] = []
        case .skipped(let cwd, let repositories):
            repositoriesByCwd[cwd] = repositories
        }
    }
    return PullRequestWorkspaceInspection(
        targets: resolvedTargets,
        missingCwds: missingCwds,
        repositoriesByCwd: repositoriesByCwd
    )
}

/// 副作用: 検査済みワークスペース群に対し、同一リポジトリのブランチをまとめて `gh api graphql` で PR 状態を一括取得する。
nonisolated func fetchGitHubPullRequests(
    for inspectedTargets: [InspectedPullRequestTarget],
    missingCwds: Set<String> = []
) async -> [String: PullRequestFetchResult] {
    var results: [String: PullRequestFetchResult] = [:]
    for cwd in missingCwds {
        results[cwd] = .notFound
    }
    guard let ghPath = findGitHubCLIPath(), !inspectedTargets.isEmpty else {
        return results
    }

    var targetsByRepo: [GitHubRepositoryRef: [InspectedPullRequestTarget]] = [:]
    for target in inspectedTargets {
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

    for target in inspectedTargets {
        if let result = prByRepoAndBranch[target.repo]?[target.branch] {
            results[target.cwd] = result
        }
    }
    return results
}

/// 副作用: 指定された複数の PR 参照をリポジトリ単位でまとめ、`gh api graphql` で一括取得する。
nonisolated func fetchGitHubPullRequests(
    for refs: [GitHubPullRequestRef]
) async -> [GitHubPullRequestRef: PullRequestFetchResult] {
    guard let ghPath = findGitHubCLIPath(), !refs.isEmpty else {
        return [:]
    }

    var numbersByRepo: [GitHubRepositoryRef: [Int]] = [:]
    var seenByRepo: [GitHubRepositoryRef: Set<Int>] = [:]
    for ref in refs {
        guard ref.number > 0 else { continue }
        if seenByRepo[ref.repository, default: []].insert(ref.number).inserted {
            numbersByRepo[ref.repository, default: []].append(ref.number)
        }
    }
    guard !numbersByRepo.isEmpty else { return [:] }

    var results: [GitHubPullRequestRef: PullRequestFetchResult] = [:]
    await withTaskGroup(of: (GitHubRepositoryRef, [Int: PullRequestFetchResult]?).self) { group in
        for (repo, numbers) in numbersByRepo {
            for start in stride(from: 0, to: numbers.count, by: batchPullRequestChunkSize) {
                let end = min(start + batchPullRequestChunkSize, numbers.count)
                let chunk = Array(numbers[start..<end])
                group.addTask {
                    guard let batch = buildBatchPullRequestNumberGraphQLQuery(numbers: chunk) else {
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
                        arguments.append(contentsOf: ["-F", "\(variable.name)=\(variable.value)"])
                    }
                    guard let output = try? await runProcess(
                        executablePath: ghPath,
                        arguments: arguments
                    ), !output.stdout.isEmpty,
                          let data = output.stdout.data(using: .utf8) else {
                        return (repo, nil)
                    }
                    let parsed = parseBatchPullRequestNumberGraphQLResponse(
                        data,
                        numberByAlias: batch.numberByAlias
                    )
                    return (repo, parsed)
                }
            }
        }

        for await (repo, chunkResults) in group {
            guard let chunkResults else { continue }
            for (number, result) in chunkResults {
                results[GitHubPullRequestRef(repository: repo, number: number)] = result
            }
        }
    }
    return results
}
