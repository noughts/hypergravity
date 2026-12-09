import Foundation

nonisolated struct GitHubRepositoryRef: Equatable, Sendable {
    let host: String
    let owner: String
    let name: String
}

nonisolated enum PullRequestStatus: Equatable, Sendable {
    case draft
    case open
    case inMergeQueue(position: Int?)
    case merged
    case closed
}

nonisolated struct GitHubPullRequest: Equatable, Sendable {
    let number: Int
    let title: String
    let url: URL
    let status: PullRequestStatus
    let headRefName: String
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

private nonisolated struct GraphQLPullRequestResponse: Decodable {
    let data: DataNode?

    struct DataNode: Decodable {
        let repository: RepositoryNode?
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
        let headRefName: String
        let mergeQueueEntry: MergeQueueEntryNode?
    }

    struct MergeQueueEntryNode: Decodable {
        let state: String?
        let position: Int?
    }
}

/// GraphQL の `pullRequests` 応答からブランチを代表する PR を 1 件選ぶ。
/// 優先順: OPEN（ドラフト・マージキュー含む） > MERGED > CLOSED（同区分内は updatedAt 降順で先頭）。
nonisolated func parsePullRequestGraphQLResponse(_ data: Data) -> GitHubPullRequest? {
    guard let decoded = try? JSONDecoder().decode(GraphQLPullRequestResponse.self, from: data),
          let nodes = decoded.data?.repository?.pullRequests?.nodes,
          !nodes.isEmpty else {
        return nil
    }

    let parsed: [GitHubPullRequest] = nodes.compactMap { node in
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
            headRefName: node.headRefName
        )
    }

    if let openPR = parsed.first(where: { isOpenPullRequestStatus($0.status) }) {
        return openPR
    }
    if let mergedPR = parsed.first(where: { $0.status == .merged }) {
        return mergedPR
    }
    return parsed.first
}

private nonisolated func isOpenPullRequestStatus(_ status: PullRequestStatus) -> Bool {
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

// MARK: - Side-Effecting GitHub Queries

private nonisolated let pullRequestGraphQLQuery = """
query($owner: String!, $repo: String!, $branch: String!) {
  repository(owner: $owner, name: $repo) {
    pullRequests(headRefName: $branch, first: 10, orderBy: {field: UPDATED_AT, direction: DESC}) {
      nodes {
        number
        title
        url
        state
        isDraft
        headRefName
        mergeQueueEntry {
          state
          position
        }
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
) async -> GitHubPullRequest? {
    guard let ghPath = findGitHubCLIPath(),
          FileManager.default.fileExists(atPath: cwd) else {
        return nil
    }

    let inspection = await inspectGitWorkspace(at: cwd)
    guard let branch = inspection.currentBranch ?? fallbackBranch,
          !branch.isEmpty else {
        return nil
    }

    guard let remoteURL = await inspectGitRemoteURL(at: cwd),
          let repoRef = parseGitHubRepositoryRef(fromRemoteURL: remoteURL) else {
        return nil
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
        return nil
    }

    return parsePullRequestGraphQLResponse(data)
}
