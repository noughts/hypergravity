import Foundation

/// `agy conversations list --sort` の並び順。
nonisolated enum ConversationSortOrder: String, CaseIterable, Identifiable, Sendable {
    case size
    case age

    var id: String { rawValue }
}

private nonisolated func isUntitledConversationTitle(_ title: String) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed == "(untitled)"
}

/// `agy conversations list` の 1 行に対応する保存済み会話。
nonisolated struct SavedConversationItem: Identifiable, Equatable, Sendable {
    let id: String
    let sizeText: String
    let modifiedText: String
    let status: String
    let title: String

    var isUntitled: Bool {
        isUntitledConversationTitle(title)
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

/// `agy conversations` に対する変更系アクション。
nonisolated enum ConversationStorageAction: Equatable, Sendable {
    /// `agy conversations compact [id...]`（`ids` が空なら対象全体）
    case compact(ids: [String])
    /// `agy conversations compact --undo <id...>`
    case undoCompact(ids: [String])
    /// `agy conversations compact --delete-backups [id...]`（`ids` が空なら全バックアップ）
    case deleteBackups(ids: [String])
    /// `agy conversations clean [id...]`
    case clean(ids: [String])

    var isDestructive: Bool {
        switch self {
        case .clean, .deleteBackups:
            return true
        case .compact, .undoCompact:
            return false
        }
    }
}

/// 使わなくなったセッション整理のプレビュー対象となるアーカイブ済みセッション。
nonisolated struct UnusedSessionCleanupItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let sizeText: String?
    let modifiedText: String?
    let existsOnDisk: Bool

    var isUntitled: Bool {
        isUntitledConversationTitle(title)
    }
}

/// アーカイブ済みセッションと未使用ワークツリーの一括整理プラン。
nonisolated struct UnusedCleanupPlan: Identifiable, Equatable, Sendable {
    let id = UUID()
    let archivedSessions: [UnusedSessionCleanupItem]
    let worktrees: [ManagedWorktreeCandidate]

    var cleanWorktrees: [ManagedWorktreeCandidate] {
        worktrees.filter { !$0.status.requiresForceRemoval }
    }

    var dirtyWorktrees: [ManagedWorktreeCandidate] {
        worktrees.filter { $0.status.requiresForceRemoval }
    }

    var dirtyWorktreeCount: Int {
        worktrees.count(where: { $0.status.requiresForceRemoval })
    }

    var isEmpty: Bool {
        archivedSessions.isEmpty && worktrees.isEmpty
    }

    func selectedWorktreeCount(includeDirty: Bool) -> Int {
        includeDirty ? worktrees.count : worktrees.count(where: { !$0.status.requiresForceRemoval })
    }

    func hasDeletableTargets(includeDirty: Bool) -> Bool {
        !archivedSessions.isEmpty || selectedWorktreeCount(includeDirty: includeDirty) > 0
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.archivedSessions == rhs.archivedSessions && lhs.worktrees == rhs.worktrees
    }
}

/// `--dry-run` のテーブル行。
nonisolated struct ConversationActionPreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let sizeText: String
    let modifiedText: String
    let role: String?
    let title: String

    var isUntitled: Bool {
        isUntitledConversationTitle(title)
    }
}

/// `--dry-run` の実行結果プレビュー。
nonisolated struct ConversationActionPreview: Identifiable, Equatable, Sendable {
    let id = UUID()
    let action: ConversationStorageAction
    let summaryLine: String
    let matchedCount: Int
    let matchedSizeText: String?
    let items: [ConversationActionPreviewItem]
    let notes: [String]
    let rawOutput: String
    let hasMatches: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.action == rhs.action
            && lhs.summaryLine == rhs.summaryLine
            && lhs.matchedCount == rhs.matchedCount
            && lhs.matchedSizeText == rhs.matchedSizeText
            && lhs.items == rhs.items
            && lhs.notes == rhs.notes
            && lhs.rawOutput == rhs.rawOutput
            && lhs.hasMatches == rhs.hasMatches
    }
}

/// `agy conversations` 変更系コマンドの実行結果（パース済み）。
nonisolated enum ConversationActionResult: Equatable, Sendable {
    case deletedConversations(count: Int, reclaimedSizeText: String, singleTitle: String?, notes: [String])
    case deletedBackups(count: Int, freedSizeText: String, notes: [String])
    case compactedConversations(count: Int, beforeSizeText: String?, afterSizeText: String?, notes: [String])
    case restoredConversations(count: Int, notes: [String])
    case raw(String)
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
    case .clean(let ids):
        return ["conversations", "clean", modeFlag] + ids
    }
}

/// アーカイブ済みセッション一覧とストレージスナップショットから、削除確認用の項目リストを組み立てる。
nonisolated func buildUnusedSessionCleanupItems(
    archivedSessions: [ACPSessionSummary],
    snapshot: ConversationStorageSnapshot?
) -> [UnusedSessionCleanupItem] {
    var savedById: [String: SavedConversationItem] = [:]
    if let snapshot {
        for item in snapshot.conversations {
            savedById[item.id.lowercased()] = item
        }
    }

    var seen: Set<String> = []
    var items: [UnusedSessionCleanupItem] = []
    for session in archivedSessions {
        let key = session.sessionId.lowercased()
        guard seen.insert(key).inserted else { continue }
        let saved = savedById[key]
        let summaryTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = summaryTitle.isEmpty ? (saved?.title ?? "") : summaryTitle
        items.append(
            UnusedSessionCleanupItem(
                id: session.sessionId,
                title: resolvedTitle,
                sizeText: saved?.sizeText,
                modifiedText: saved?.modifiedText,
                existsOnDisk: saved != nil
            )
        )
    }
    return items
}

/// 使わなくなったセッション・ワークツリーの一括整理結果をユーザー向けメッセージに整形する。
nonisolated func formatUnusedCleanupSummary(
    deletedSessionCount: Int,
    reclaimedSizeText: String?,
    worktreeSummary: WorktreeRemovalSummary
) -> String {
    var parts: [String] = []
    if deletedSessionCount == 1 {
        if let reclaimedSizeText, !reclaimedSizeText.isEmpty {
            parts.append(String(localized: "Deleted 1 archived session (\(reclaimedSizeText) reclaimed)"))
        } else {
            parts.append(String(localized: "Deleted 1 archived session"))
        }
    } else if deletedSessionCount > 1 {
        if let reclaimedSizeText, !reclaimedSizeText.isEmpty {
            parts.append(String(localized: "Deleted \(deletedSessionCount) archived sessions (\(reclaimedSizeText) reclaimed)"))
        } else {
            parts.append(String(localized: "Deleted \(deletedSessionCount) archived sessions"))
        }
    }

    if worktreeSummary.removedCount == 1 {
        parts.append(String(localized: "Removed 1 unused worktree"))
    } else if worktreeSummary.removedCount > 1 {
        parts.append(String(localized: "Removed \(worktreeSummary.removedCount) unused worktrees"))
    }

    var notes: [String] = []
    if worktreeSummary.skippedDirtyCount == 1 {
        notes.append(String(localized: "Skipped 1 worktree with uncommitted changes."))
    } else if worktreeSummary.skippedDirtyCount > 1 {
        notes.append(String(localized: "Skipped \(worktreeSummary.skippedDirtyCount) worktrees with uncommitted changes."))
    }

    if worktreeSummary.failedCount == 1 {
        notes.append(String(localized: "Failed to remove 1 worktree."))
    } else if worktreeSummary.failedCount > 1 {
        notes.append(String(localized: "Failed to remove \(worktreeSummary.failedCount) worktrees."))
    }

    let headline: String
    if parts.isEmpty {
        headline = String(localized: "Nothing was deleted.")
    } else {
        headline = parts.joined(separator: " · ") + "."
    }

    if notes.isEmpty {
        return headline
    }
    return ([headline] + notes).joined(separator: "\n")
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
    let (items, nonTableLines) = extractPreviewTable(from: stdout, stopOnDryRunFooter: true)

    var summaryLine: String?
    var matchedCount: Int?
    var matchedSizeText: String?
    var notes: [String] = []

    for trimmed in nonTableLines {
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

/// `agy conversations clean|compact --yes` の実行結果出力をパースする。
nonisolated func parseConversationActionResult(
    from output: String,
    previewItems: [ConversationActionPreviewItem] = []
) -> ConversationActionResult {
    let trimmedOutput = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedOutput.isEmpty else {
        return .raw("")
    }

    let (outputItems, nonTableLines) = extractPreviewTable(from: trimmedOutput, stopOnDryRunFooter: false)
    var notes: [String] = []
    var outcome: ParsedActionOutcome?

    for trimmed in nonTableLines {
        if let parsed = parseActionOutcomeLine(trimmed) {
            outcome = parsed
        } else if trimmed.hasPrefix("Skipped ") || trimmed.hasPrefix("Skipping ") {
            notes.append(trimmed)
        }
    }

    switch outcome {
    case .deletedConversations(let count, let sizeText):
        let singleTitle = resolvedSingleConversationTitle(
            count: count,
            outputItems: outputItems,
            previewItems: previewItems
        )
        return .deletedConversations(
            count: count,
            reclaimedSizeText: sizeText,
            singleTitle: singleTitle,
            notes: notes
        )
    case .deletedBackups(let count, let sizeText):
        return .deletedBackups(count: count, freedSizeText: sizeText, notes: notes)
    case .compactedConversations(let count, let beforeSizeText, let afterSizeText):
        return .compactedConversations(
            count: count,
            beforeSizeText: beforeSizeText,
            afterSizeText: afterSizeText,
            notes: notes
        )
    case .restoredConversations(let count):
        return .restoredConversations(count: count, notes: notes)
    case nil:
        return .raw(trimmedOutput)
    }
}

/// パース済みの実行結果をユーザー向けの読みやすいメッセージに整形する。
nonisolated func formatConversationActionResult(_ result: ConversationActionResult) -> String {
    let headline: String
    let notes: [String]

    switch result {
    case .deletedConversations(let count, let reclaimedSizeText, let singleTitle, let resultNotes):
        notes = resultNotes
        if count == 1, let singleTitle {
            headline = String(localized: "Deleted \"\(singleTitle)\" (\(reclaimedSizeText) reclaimed).")
        } else if count == 1 {
            headline = String(localized: "Deleted 1 conversation (\(reclaimedSizeText) reclaimed).")
        } else {
            headline = String(localized: "Deleted \(count) conversations (\(reclaimedSizeText) reclaimed).")
        }

    case .deletedBackups(let count, let freedSizeText, let resultNotes):
        notes = resultNotes
        if count == 1 {
            headline = String(localized: "Deleted 1 backup (\(freedSizeText) freed).")
        } else {
            headline = String(localized: "Deleted \(count) backups (\(freedSizeText) freed).")
        }

    case .compactedConversations(let count, let beforeSizeText, let afterSizeText, let resultNotes):
        notes = resultNotes
        if let beforeSizeText, let afterSizeText {
            if count == 1 {
                headline = String(localized: "Compacted 1 conversation (\(beforeSizeText) → \(afterSizeText)). Originals are kept as backups.")
            } else {
                headline = String(localized: "Compacted \(count) conversations (\(beforeSizeText) → \(afterSizeText)). Originals are kept as backups.")
            }
        } else if count == 1 {
            headline = String(localized: "Compacted 1 conversation.")
        } else {
            headline = String(localized: "Compacted \(count) conversations.")
        }

    case .restoredConversations(let count, let resultNotes):
        notes = resultNotes
        if count == 1 {
            headline = String(localized: "Restored 1 conversation from backup.")
        } else {
            headline = String(localized: "Restored \(count) conversations from backup.")
        }

    case .raw(let text):
        return text.isEmpty ? String(localized: "Completed successfully.") : text
    }

    if notes.isEmpty {
        return headline
    }
    return ([headline] + notes).joined(separator: "\n")
}

private nonisolated let conversationUUIDRegex = try? NSRegularExpression(
    pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
)

/// テキストに含まれる UUID 形式の会話 ID をすべて抽出する。
nonisolated func extractConversationIDs(from text: String) -> Set<String> {
    guard let regex = conversationUUIDRegex else { return [] }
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
    return items.filter { item in
        item.title.localizedCaseInsensitiveContains(trimmed)
            || item.id.localizedCaseInsensitiveContains(trimmed)
            || item.status.localizedCaseInsensitiveContains(trimmed)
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

/// 副作用: `agy conversations` サブコマンドを実行し、非ゼロ終了時は `ACPClientError.processTerminated` を投げる。
private nonisolated func runAgyConversations(
    _ arguments: [String],
    executablePath: String
) async throws -> ProcessOutput {
    let output = try await runProcess(executablePath: executablePath, arguments: arguments)
    guard output.status == 0 else {
        throw ACPClientError.processTerminated(
            code: output.status,
            stderr: preferredProcessErrorMessage(output)
        )
    }
    return output
}

/// 副作用: `agy conversations list --limit 0 --sort <sort>` を実行して保存済み会話一覧を取得する。
nonisolated func fetchConversationStorage(
    executablePath: String,
    sort: ConversationSortOrder
) async throws -> ConversationStorageSnapshot {
    let output = try await runAgyConversations(
        agyConversationsListArguments(sort: sort, limit: 0),
        executablePath: executablePath
    )
    return parseConversationStorageList(from: output.stdout)
}

/// 副作用: 変更系コマンドに `--dry-run` を付けて実行し、影響対象プレビューを取得する。
nonisolated func previewConversationStorageAction(
    _ action: ConversationStorageAction,
    executablePath: String
) async throws -> ConversationActionPreview {
    let output = try await runAgyConversations(
        agyConversationsActionArguments(for: action, dryRun: true),
        executablePath: executablePath
    )
    return parseConversationActionPreview(from: output.stdout, action: action)
}

/// 副作用: 変更系コマンドに `--yes` を付けて実行し、パース済みの実行結果を返す。
nonisolated func executeConversationStorageAction(
    _ action: ConversationStorageAction,
    previewItems: [ConversationActionPreviewItem] = [],
    executablePath: String
) async throws -> ConversationActionResult {
    let output = try await runAgyConversations(
        agyConversationsActionArguments(for: action, dryRun: false),
        executablePath: executablePath
    )
    let combined = [output.stdout, output.stderr]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    return parseConversationActionResult(from: combined, previewItems: previewItems)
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
    guard line.hasPrefix("ID") else { return false }
    let columns = splitTabwriterColumns(line, maxColumns: 5)
    return columns == ["ID", "SIZE", "MODIFIED", "STATUS", "TITLE"]
}

private nonisolated func parsePreviewTableHeader(_ line: String) -> PreviewTableLayout? {
    guard line.hasPrefix("ID") else { return nil }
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
    let hasRole = layout == .idSizeModifiedRoleTitle
    let cols = splitTabwriterColumns(line, maxColumns: hasRole ? 5 : 4)
    let minColumns = hasRole ? 4 : 3
    guard cols.count >= minColumns else { return nil }
    return ConversationActionPreviewItem(
        id: cols[0],
        sizeText: cols[1],
        modifiedText: cols[2],
        role: hasRole ? cols[3] : nil,
        title: cols.count > minColumns ? cols[minColumns] : ""
    )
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

private nonisolated enum ParsedActionOutcome {
    case deletedConversations(count: Int, sizeText: String)
    case deletedBackups(count: Int, sizeText: String)
    case compactedConversations(count: Int, beforeSizeText: String?, afterSizeText: String?)
    case restoredConversations(count: Int)
}

private nonisolated func extractPreviewTable(
    from text: String,
    stopOnDryRunFooter: Bool
) -> (items: [ConversationActionPreviewItem], nonTableLines: [String]) {
    var items: [ConversationActionPreviewItem] = []
    var nonTableLines: [String] = []
    var tableColumns: PreviewTableLayout?

    for rawLine in text.components(separatedBy: .newlines) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            tableColumns = nil
            continue
        }
        if stopOnDryRunFooter && isDryRunFooter(trimmed) {
            tableColumns = nil
            continue
        }
        if let layout = parsePreviewTableHeader(trimmed) {
            tableColumns = layout
            continue
        }
        if let layout = tableColumns {
            if (rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t")),
               let item = parsePreviewTableRow(trimmed, layout: layout) {
                items.append(item)
                continue
            }
            tableColumns = nil
        }
        nonTableLines.append(trimmed)
    }

    return (items, nonTableLines)
}

private nonisolated func resolvedSingleConversationTitle(
    count: Int,
    outputItems: [ConversationActionPreviewItem],
    previewItems: [ConversationActionPreviewItem]
) -> String? {
    guard count == 1 else { return nil }
    let candidates = outputItems.isEmpty ? previewItems : outputItems
    guard candidates.count == 1, !candidates[0].isUntitled else { return nil }
    return candidates[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
}

private nonisolated func parseActionOutcomeLine(_ line: String) -> ParsedActionOutcome? {
    if line.hasPrefix("Deleted ") {
        if let match = line.firstMatch(of: #/^Deleted\s+(\d+)\s+conversation\(s\),\s+reclaimed\s+(.+?)\.?$/#),
           let count = Int(match.1) {
            return .deletedConversations(count: count, sizeText: String(match.2).trimmingCharacters(in: .whitespaces))
        }
        if let match = line.firstMatch(of: #/^Deleted\s+(\d+)\s+backup\(s\),\s+freed\s+(.+?)\.?$/#),
           let count = Int(match.1) {
            return .deletedBackups(count: count, sizeText: String(match.2).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    if line.hasPrefix("Compacted ") {
        if let match = line.firstMatch(of: #/^Compacted\s+(\d+)\s+conversation\(s\):\s+(.+?)\s*->\s*(.+?)(?:;.*|\.?)$/#),
           let count = Int(match.1) {
            return .compactedConversations(
                count: count,
                beforeSizeText: String(match.2).trimmingCharacters(in: .whitespaces),
                afterSizeText: String(match.3).trimmingCharacters(in: .whitespaces)
            )
        }
        if let match = line.firstMatch(of: #/^Compacted\s+(\d+)\s+conversation\(s\)\.?$/#),
           let count = Int(match.1) {
            return .compactedConversations(count: count, beforeSizeText: nil, afterSizeText: nil)
        }
        return nil
    }

    if line.hasPrefix("Restored "),
       let match = line.firstMatch(of: #/^Restored\s+(\d+)\s+conversation\(s\)\.?$/#),
       let count = Int(match.1) {
        return .restoredConversations(count: count)
    }

    return nil
}
