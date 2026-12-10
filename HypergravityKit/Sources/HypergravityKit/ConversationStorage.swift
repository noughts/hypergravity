import Foundation

/// `agy conversations list --sort` の並び順。
nonisolated enum ConversationSortOrder: String, CaseIterable, Identifiable, Sendable {
    case size
    case age

    var id: String { rawValue }
}

/// `agy conversations list` の 1 行に対応する保存済み会話。
nonisolated struct SavedConversationItem: Identifiable, Equatable, Sendable {
    let id: String
    let sizeText: String
    let modifiedText: String
    let status: String
    let title: String

    var isUntitled: Bool {
        title.isEmpty || title == "(untitled)"
    }

    var isRunning: Bool {
        status.lowercased() == "running"
    }
}

/// `agy conversations list` のスナップショット。Source of Truth は常に `agy` 側。
nonisolated struct ConversationStorageSnapshot: Equatable, Sendable {
    let totalCount: Int
    let totalSizeText: String
    let conversations: [SavedConversationItem]
}

/// `agy conversations clean` の条件フィルタ。
nonisolated struct ConversationCleanFilter: Equatable, Sendable {
    var olderThan: String = ""
    var minSize: String = ""
    var keepRecent: Int = 0

    var trimmedOlderThan: String {
        olderThan.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedMinSize: String {
        minSize.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedKeepRecent: Int {
        max(keepRecent, 0)
    }

    var hasAnyCriteria: Bool {
        !trimmedOlderThan.isEmpty || !trimmedMinSize.isEmpty || normalizedKeepRecent > 0
    }
}

/// `agy conversations` に対する変更系アクション。
nonisolated enum ConversationStorageAction: Equatable, Sendable {
    /// `agy conversations compact [id...]`（`ids` が空なら対象全体）
    case compact(ids: [String])
    /// `agy conversations compact --undo <id...>`
    case undoCompact(ids: [String])
    /// `agy conversations compact --delete-backups [id...]`（`ids` が空なら全バックアップ）
    case deleteBackups(ids: [String])
    /// `agy conversations clean [flags] [id...]`
    case clean(filter: ConversationCleanFilter, ids: [String])

    var isDestructive: Bool {
        switch self {
        case .clean, .deleteBackups:
            return true
        case .compact, .undoCompact:
            return false
        }
    }
}

/// `--dry-run` のテーブル行。
nonisolated struct ConversationActionPreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let sizeText: String
    let modifiedText: String
    let role: String?
    let title: String
}

/// `--dry-run` の実行結果プレビュー。
nonisolated struct ConversationActionPreview: Equatable, Sendable {
    let action: ConversationStorageAction
    let summaryLine: String
    let matchedCount: Int
    let matchedSizeText: String?
    let items: [ConversationActionPreviewItem]
    let notes: [String]
    let rawOutput: String
    let hasMatches: Bool
}

/// 変更系コマンドの実行結果。
nonisolated struct ConversationActionResult: Equatable, Sendable {
    let output: String
}

nonisolated enum ConversationStorageError: LocalizedError, Equatable, Sendable {
    case executableNotFound
    case commandFailed(status: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return String(localized: "Antigravity CLI (agy) was not found.")
        case .commandFailed(_, let message):
            return message.isEmpty ? String(localized: "agy command failed.") : message
        }
    }
}

// MARK: - Pure Argument Builders

nonisolated func agyConversationsListArguments(
    sort: ConversationSortOrder,
    limit: Int = 0
) -> [String] {
    ["conversations", "list", "--limit", String(max(limit, 0)), "--sort", sort.rawValue]
}

nonisolated func agyConversationsActionArguments(
    for action: ConversationStorageAction,
    dryRun: Bool
) -> [String] {
    let modeFlag = dryRun ? "--dry-run" : "--yes"
    switch action {
    case .compact(let ids):
        return ["conversations", "compact", modeFlag] + ids
    case .undoCompact(let ids):
        return ["conversations", "compact", "--undo", modeFlag] + ids
    case .deleteBackups(let ids):
        return ["conversations", "compact", "--delete-backups", modeFlag] + ids
    case .clean(let filter, let ids):
        var args = ["conversations", "clean", modeFlag]
        if !filter.trimmedOlderThan.isEmpty {
            args += ["--older-than", filter.trimmedOlderThan]
        }
        if !filter.trimmedMinSize.isEmpty {
            args += ["--min-size", filter.trimmedMinSize]
        }
        if filter.normalizedKeepRecent > 0 {
            args += ["--keep-recent", String(filter.normalizedKeepRecent)]
        }
        args += ids
        return args
    }
}

// MARK: - Pure Parsers & Filters

/// `agy conversations list` の標準出力をパースする。
nonisolated func parseConversationStorageList(from stdout: String) -> ConversationStorageSnapshot {
    let lines = stdout.components(separatedBy: .newlines)

    var totalCount: Int?
    var totalSizeText: String?
    var conversations: [SavedConversationItem] = []
    var inTable = false

    for rawLine in lines {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            if inTable {
                inTable = false
            }
            continue
        }

        if let summary = parseSavedConversationsHeader(trimmed) {
            totalCount = summary.count
            totalSizeText = summary.sizeText
            continue
        }

        if isListTableHeader(trimmed) {
            inTable = true
            continue
        }

        if inTable {
            if trimmed.hasPrefix("Showing ") {
                inTable = false
                continue
            }
            let columns = splitTabwriterColumns(trimmed, maxColumns: 5)
            guard columns.count >= 4 else {
                inTable = false
                continue
            }
            let title = columns.count >= 5 ? columns[4] : ""
            conversations.append(
                SavedConversationItem(
                    id: columns[0],
                    sizeText: columns[1],
                    modifiedText: columns[2],
                    status: columns[3],
                    title: title
                )
            )
        }
    }

    return ConversationStorageSnapshot(
        totalCount: totalCount ?? conversations.count,
        totalSizeText: totalSizeText ?? "0 B",
        conversations: conversations
    )
}

/// `agy conversations compact|clean --dry-run` の標準出力をパースする。
nonisolated func parseConversationActionPreview(
    from stdout: String,
    action: ConversationStorageAction
) -> ConversationActionPreview {
    let rawOutput = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let lines = stdout.components(separatedBy: .newlines)

    var summaryLine: String?
    var matchedCount: Int?
    var matchedSizeText: String?
    var items: [ConversationActionPreviewItem] = []
    var notes: [String] = []
    var tableColumns: PreviewTableLayout?

    for rawLine in lines {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            tableColumns = nil
            continue
        }
        if isDryRunFooter(trimmed) {
            tableColumns = nil
            continue
        }

        if let layout = parsePreviewTableHeader(trimmed) {
            tableColumns = layout
            continue
        }

        if let layout = tableColumns {
            if rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t") {
                if let item = parsePreviewTableRow(trimmed, layout: layout) {
                    items.append(item)
                    continue
                }
            }
            tableColumns = nil
        }

        if summaryLine == nil {
            summaryLine = trimmed
            if let matched = parseMatchedSummaryLine(trimmed) {
                matchedCount = matched.count
                matchedSizeText = matched.sizeText
            }
        } else {
            notes.append(trimmed)
        }
    }

    let resolvedSummary = summaryLine ?? rawOutput
    let resolvedCount = max(matchedCount ?? 0, items.count)
    let isExplicitlyEmpty = isNoMatchOutput(rawOutput)
    let hasMatches = !isExplicitlyEmpty && (resolvedCount > 0 || !rawOutput.isEmpty)

    return ConversationActionPreview(
        action: action,
        summaryLine: resolvedSummary,
        matchedCount: resolvedCount,
        matchedSizeText: matchedSizeText,
        items: items,
        notes: notes,
        rawOutput: rawOutput,
        hasMatches: hasMatches
    )
}

/// テキストに含まれる UUID 形式の会話 ID をすべて抽出する。
nonisolated func extractConversationIDs(from text: String) -> Set<String> {
    let pattern = #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
        return []
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    var ids: Set<String> = []
    for match in regex.matches(in: text, range: range) {
        if let matchRange = Range(match.range, in: text) {
            ids.insert(String(text[matchRange]).lowercased())
        }
    }
    return ids
}

/// 検索クエリで保存済み会話一覧を絞り込む（タイトル・ID・ステータスを対象）。
nonisolated func filteredSavedConversations(
    _ items: [SavedConversationItem],
    query: String
) -> [SavedConversationItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return items }
    let lowered = trimmed.lowercased()
    return items.filter { item in
        item.title.lowercased().contains(lowered)
            || item.id.lowercased().contains(lowered)
            || item.status.lowercased().contains(lowered)
    }
}

/// 2 つ以上の連続スペースを列区切りとして最大 `maxColumns` 列に分割する。
/// 最後の列には残りの文字列をそのまま残すため、タイトル内のスペースを保持できる。
nonisolated func splitTabwriterColumns(_ line: String, maxColumns: Int) -> [String] {
    guard maxColumns > 1 else {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    var columns: [String] = []
    var currentStart = line.startIndex
    var index = line.startIndex

    while index < line.endIndex && columns.count < maxColumns - 1 {
        if line[index] == " " || line[index] == "\t" {
            let delimiterStart = index
            var spaceCount = 0
            var hasTab = false
            while index < line.endIndex && (line[index] == " " || line[index] == "\t") {
                if line[index] == "\t" { hasTab = true }
                spaceCount += 1
                index = line.index(after: index)
            }
            if hasTab || spaceCount >= 2 {
                let field = String(line[currentStart..<delimiterStart]).trimmingCharacters(in: .whitespaces)
                if !field.isEmpty {
                    columns.append(field)
                }
                currentStart = index
            }
        } else {
            index = line.index(after: index)
        }
    }

    if currentStart < line.endIndex {
        let tail = String(line[currentStart...]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            columns.append(tail)
        }
    }
    return columns
}

// MARK: - Side-Effecting CLI Wrappers

/// 副作用: `agy conversations list --limit 0 --sort <sort>` を実行して保存済み会話一覧を取得する。
nonisolated func fetchConversationStorage(
    executablePath: String,
    sort: ConversationSortOrder
) async throws -> ConversationStorageSnapshot {
    let output = try await runProcess(
        executablePath: executablePath,
        arguments: agyConversationsListArguments(sort: sort, limit: 0)
    )
    guard output.status == 0 else {
        throw ConversationStorageError.commandFailed(
            status: output.status,
            message: preferredProcessErrorMessage(output)
        )
    }
    return parseConversationStorageList(from: output.stdout)
}

/// 副作用: 変更系コマンドに `--dry-run` を付けて実行し、影響対象プレビューを取得する。
nonisolated func previewConversationStorageAction(
    _ action: ConversationStorageAction,
    executablePath: String
) async throws -> ConversationActionPreview {
    let output = try await runProcess(
        executablePath: executablePath,
        arguments: agyConversationsActionArguments(for: action, dryRun: true)
    )
    guard output.status == 0 else {
        throw ConversationStorageError.commandFailed(
            status: output.status,
            message: preferredProcessErrorMessage(output)
        )
    }
    return parseConversationActionPreview(from: output.stdout, action: action)
}

/// 副作用: 変更系コマンドに `--yes` を付けて実行する。
nonisolated func executeConversationStorageAction(
    _ action: ConversationStorageAction,
    executablePath: String
) async throws -> ConversationActionResult {
    let output = try await runProcess(
        executablePath: executablePath,
        arguments: agyConversationsActionArguments(for: action, dryRun: false)
    )
    guard output.status == 0 else {
        throw ConversationStorageError.commandFailed(
            status: output.status,
            message: preferredProcessErrorMessage(output)
        )
    }
    let combined = [output.stdout, output.stderr]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    return ConversationActionResult(output: combined)
}

/// 副作用: `agy conversations compact --delete-backups --dry-run` を実行して現在のバックアップ状況を確認する。
nonisolated func fetchPrecompactBackupInfo(executablePath: String) async -> ConversationActionPreview? {
    try? await previewConversationStorageAction(.deleteBackups(ids: []), executablePath: executablePath)
}

// MARK: - Private Parsing Helpers

private nonisolated enum PreviewTableLayout {
    case idSizeModifiedTitle
    case idSizeModifiedRoleTitle
}

private nonisolated func parseSavedConversationsHeader(_ line: String) -> (count: Int, sizeText: String)? {
    guard line.hasPrefix("Saved conversations:") else { return nil }
    let pattern = #"^Saved conversations:\s+(\d+)\s+\(total\s+([^)]+)\)"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)),
          let countRange = Range(match.range(at: 1), in: line),
          let sizeRange = Range(match.range(at: 2), in: line),
          let count = Int(line[countRange]) else {
        return nil
    }
    return (count, String(line[sizeRange]).trimmingCharacters(in: .whitespaces))
}

private nonisolated func isListTableHeader(_ line: String) -> Bool {
    let columns = splitTabwriterColumns(line, maxColumns: 5)
    return columns.count == 5
        && columns[0] == "ID"
        && columns[1] == "SIZE"
        && columns[2] == "MODIFIED"
        && columns[3] == "STATUS"
        && columns[4] == "TITLE"
}

private nonisolated func parsePreviewTableHeader(_ line: String) -> PreviewTableLayout? {
    let fiveCols = splitTabwriterColumns(line, maxColumns: 5)
    if fiveCols == ["ID", "SIZE", "MODIFIED", "ROLE", "TITLE"] {
        return .idSizeModifiedRoleTitle
    }
    let fourCols = splitTabwriterColumns(line, maxColumns: 4)
    if fourCols == ["ID", "SIZE", "MODIFIED", "TITLE"] {
        return .idSizeModifiedTitle
    }
    return nil
}

private nonisolated func parsePreviewTableRow(
    _ line: String,
    layout: PreviewTableLayout
) -> ConversationActionPreviewItem? {
    switch layout {
    case .idSizeModifiedTitle:
        let cols = splitTabwriterColumns(line, maxColumns: 4)
        guard cols.count >= 3 else { return nil }
        return ConversationActionPreviewItem(
            id: cols[0],
            sizeText: cols[1],
            modifiedText: cols[2],
            role: nil,
            title: cols.count >= 4 ? cols[3] : ""
        )
    case .idSizeModifiedRoleTitle:
        let cols = splitTabwriterColumns(line, maxColumns: 5)
        guard cols.count >= 4 else { return nil }
        return ConversationActionPreviewItem(
            id: cols[0],
            sizeText: cols[1],
            modifiedText: cols[2],
            role: cols[3],
            title: cols.count >= 5 ? cols[4] : ""
        )
    }
}

private nonisolated func parseMatchedSummaryLine(_ line: String) -> (count: Int, sizeText: String?)? {
    let pattern = #"^Matched\s+(\d+)\s+conversation\(s\)[^(]*(?:\(([^)]+)\))?"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)),
          let countRange = Range(match.range(at: 1), in: line),
          let count = Int(line[countRange]) else {
        return nil
    }
    var sizeText: String?
    if match.range(at: 2).location != NSNotFound,
       let sizeRange = Range(match.range(at: 2), in: line) {
        sizeText = String(line[sizeRange])
            .replacingOccurrences(of: " on disk", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
    return (count, sizeText)
}

private nonisolated func isDryRunFooter(_ line: String) -> Bool {
    line.lowercased().hasPrefix("dry run only")
}

private nonisolated func isNoMatchOutput(_ output: String) -> Bool {
    let lowered = output.lowercased()
    return lowered.isEmpty
        || lowered.contains("no conversations matched")
        || lowered.contains("no pre-compact backups found")
        || lowered.contains("no backups found")
        || lowered.contains("no saved conversations")
}

private nonisolated func preferredProcessErrorMessage(_ output: ProcessOutput) -> String {
    let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !stderr.isEmpty {
        return stderr
    }
    return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
