import Foundation

/// `hypergravity://new-session?...` で受け取る新規セッション起動リクエスト。
nonisolated struct NewSessionLaunchRequest: Equatable, Sendable {
    let workspace: String?
    let useWorktree: Bool
    let baseBranch: String?
    let prompt: String?
    let focus: Bool

    init(
        workspace: String? = nil,
        useWorktree: Bool = true,
        baseBranch: String? = nil,
        prompt: String? = nil,
        focus: Bool = false
    ) {
        self.workspace = workspace
        self.useWorktree = useWorktree
        self.baseBranch = baseBranch
        self.prompt = prompt
        self.focus = focus
    }
}

/// `hypergravity://archive-session?...` で受け取るセッションアーカイブリクエスト。
nonisolated struct ArchiveSessionRequest: Equatable, Sendable {
    /// 省略（nil）時は現在アクティブなセッションを対象にする。
    let sessionId: String?

    init(sessionId: String? = nil) {
        self.sessionId = sessionId
    }
}

/// `hypergravity://` URL スキームで受け取る操作。
nonisolated enum HypergravityURLAction: Equatable, Sendable {
    case newSession(NewSessionLaunchRequest)
    case archiveSession(ArchiveSessionRequest)
}

/// `hypergravity://` URL をパースする純粋関数。対象外 URL は nil を返す。
nonisolated func parseHypergravityURL(_ url: URL) -> HypergravityURLAction? {
    guard let scheme = url.scheme, scheme.caseInsensitiveCompare("hypergravity") == .orderedSame else {
        return nil
    }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return nil
    }
    let action = (components.host ?? "").lowercased()

    var queryValues: [String: String] = [:]
    for item in components.queryItems ?? [] {
        if let value = item.value {
            queryValues[item.name.lowercased()] = value
        }
    }

    switch action {
    case "new-session":
        let workspace = nonEmptyTrimmed(queryValues["workspace"]).map { raw in
            normalizeWorkspacePath((raw as NSString).expandingTildeInPath)
        }
        let useWorktree = parseBoolQueryValue(queryValues["worktree"], defaultValue: true)
        let baseBranch = nonEmptyTrimmed(queryValues["basebranch"])
            ?? nonEmptyTrimmed(queryValues["base_branch"])
        let prompt = nonEmptyTrimmed(queryValues["prompt"])
        let focus = parseBoolQueryValue(queryValues["focus"], defaultValue: false)
        return .newSession(
            NewSessionLaunchRequest(
                workspace: workspace,
                useWorktree: useWorktree,
                baseBranch: baseBranch,
                prompt: prompt,
                focus: focus
            )
        )

    case "archive-session":
        let sessionId = nonEmptyTrimmed(queryValues["sessionid"])
            ?? nonEmptyTrimmed(queryValues["session_id"])
        return .archiveSession(ArchiveSessionRequest(sessionId: sessionId))

    default:
        return nil
    }
}

private nonisolated func nonEmptyTrimmed(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private nonisolated func parseBoolQueryValue(_ raw: String?, defaultValue: Bool) -> Bool {
    guard let normalized = nonEmptyTrimmed(raw)?.lowercased() else {
        return defaultValue
    }
    switch normalized {
    case "1", "true", "yes":
        return true
    case "0", "false", "no":
        return false
    default:
        return defaultValue
    }
}
